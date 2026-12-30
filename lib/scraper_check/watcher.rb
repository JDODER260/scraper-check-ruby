# frozen_string_literal: true

require "digest"

module ScraperCheck
  # The traffic watcher: finds addresses that behave like programs, from what they ask for, and counts.
  #
  # * Hidden files: nobody's browser asks for /.env. One request is enough.
  # * Never keeps a cookie: many page loads in a day, and hardly any of them brings back the cookie the site gave out.
  #
  # What it finds gets the check for `keep_days` after it was last seen, never a block. Nobody is watched where somebody signed in in the last
  # `keep_days`, or passed the check in the last `pass_hours` (a program can pay for that).
  class Watcher
    RULES = Data.load("rules")
    HIDDEN = Data.pattern(RULES["hidden"], Regexp::IGNORECASE)
    MANY, SPREAD, MOSTLY = RULES["watcher"].values_at("many", "spread_seconds", "mostly")
    DAY = 24 * 60 * 60
    YEAR = 366
    WINDOWS = [60, 3600].freeze
    HIDDEN_FILE = "hidden file"
    NO_COOKIE = "never keeps a cookie"

    def self.hidden?(path, but_not = []) = HIDDEN.match?(path) && !path.downcase.start_with?(*but_not.map(&:downcase))

    # Page loads without the cookie and with it, over that long: is it a program?
    def self.mostly_without?(without, kept, seconds) = without >= MANY && seconds >= SPREAD && without >= MOSTLY * (without + kept)

    def initialize(settings, store, clock)
      @store, @clock = store, clock
      @keep = settings.keep_days * DAY
      @pass = settings.pass_hours * 3600
      @limits = WINDOWS.zip([settings.pages_a_minute, settings.pages_an_hour])
    end

    # ---------------------------------------------------------- watched addresses

    def watched?(address) = !@store.get(watched(address)).nil?

    # Watch this address from now on. True if it is watched.
    def catch(address, reason, detail = "")
      return false if @store.get(person(address)) || @store.get("#{person(address)}:passed")

      remember(address, reason, detail)
      true
    end

    # A watched address came back: its time starts again (written down once an hour at most).
    def seen_again(address)
      remember(address) if @store.add("#{watched(address)}:seen", "1", 3600)
    end

    # Somebody signed in or passed the check here: not watched any more, and not again for a while.
    def person!(address, signed_in: false)
      if signed_in
        @store.set(person(address), "1", @keep)
      else # under a name of its own, so that it never shortens the other
        @store.set("#{person(address)}:passed", "1", @pass)
      end
      @store.delete(watched(address))
    end

    # ---------------------------------------------------------- counting

    # Counts this page; true once it is over either limit. Only different pages count: some pages reload themselves every few seconds, and nobody
    # copies a site by reloading. `who` is an Address, or the name of a pass.
    def too_many?(who, target)
      page = Digest::SHA256.hexdigest(target)[0, 16]
      return false unless @store.add("scraper_check:page:#{who}:#{page}", "1", 3600)

      @limits.map { |window, most| @store.incr(pages(who, window), window + 5) > most }.any?
    end

    # Counts this page load; true once the address is one that never keeps the cookie.
    def never_keeps_cookies?(address, has_cookie, route)
      base = "scraper_check:day:#{day}:#{address.name}"
      if has_cookie
        @store.incr("#{base}:kept", DAY)
        return false
      end
      now = @clock.call
      @store.add("#{base}:first", now.to_i.to_s, DAY)
      without = @store.incr("#{base}:without", DAY)
      return false if without < MANY

      kept, first = @store.get("#{base}:kept").to_i, (@store.get("#{base}:first") || now).to_i
      Watcher.mostly_without?(without, kept, now - first) && self.catch(address, NO_COOKIE, "#{without} visits#{", last to #{route}" if route}")
    end

    # One more check shown (its reason), or "passed", for the owner's daily totals.
    def tally(what) = @store.incr("scraper_check:tally:#{day}:#{what}", YEAR * DAY)

    # ---------------------------------------------------------- for the owner

    # {"2026-12-30" => {"cloud" => 12, "passed" => 1, "ok-cloud" => 1}, ...}, the newest day first.
    def totals(days = 7)
      reasons = RULES["why"].keys
      kinds = [*reasons, "passed", *reasons.map { |reason| "ok-#{reason}" }]
      Array.new(days) { |ago| day(ago) }.to_h do |date|
        [date, kinds.to_h { |what| [what, @store.get("scraper_check:tally:#{date}:#{what}").to_i] }.reject { |_, n| n.zero? }]
      end
    end

    # Everything kept about somebody, for when they ask. Not which pages were opened: that is only kept as fingerprints, for an hour.
    def kept_about(address) = names(address).to_h { |key| [key, @store.get(key)] }.compact
    def forget_about(address) = names(address).each { |key| @store.delete(key) }

    private

    def day(ago = 0) = Time.at(@clock.call - (ago * DAY)).utc.strftime("%Y-%m-%d")
    def watched(address) = "scraper_check:watched:#{address.name}"
    def person(address) = "scraper_check:person:#{address.name}"
    def pages(who, window, ago = 0) = "scraper_check:pages:#{window}:#{who}:#{(@clock.call / window).floor - ago}"

    def remember(address, reason = "", detail = "")
      now = @clock.call.to_i
      row = begin
        JSON.parse(@store.get(watched(address)) || "{}")
      rescue JSON::ParserError
        nil
      end
      row = {"reason" => reason, "detail" => detail[0, 200], "first_seen" => now} unless row.is_a?(Hash) && row.key?("last_seen")
      @store.set(watched(address), JSON.generate(row.merge("last_seen" => now)), @keep)
    end

    def names(address)
      days = [0, 1].map { |ago| "scraper_check:day:#{day(ago)}:#{address.name}" }
      [watched(address), "#{watched(address)}:seen", person(address), "#{person(address)}:passed",
       *days.product(%w[first kept without]).map { |date, what| "#{date}:#{what}" }, *WINDOWS.product([0, 1]).map { |window, ago| pages(address, window, ago) }]
    end
  end
end
