# frozen_string_literal: true

module ScraperCheck
  # Names: of scrapers, of hosting and VPN companies, and of the AI crawlers for robots.txt.
  #
  # They are in data/names.json. With `update_names` the weekly update also downloads the newest ones from django-scraper-check's page on GitHub.
  # What comes from there is treated as a stranger's: plain names only, never patterns, not too many, and none that a real browser, a search
  # engine or a link preview has.
  class Names
    URL = "https://raw.githubusercontent.com/JDODER260/django-scraper-check/main/scraper_check/data/names.json"
    KINDS = %w[scrapers hosting vpn not_hosting robots].freeze
    RECHECK = 600 # seconds between looks for newer downloaded names
    RULES = Data.load("rules")
    PLAIN = /\A(?:#{RULES["plain_name"]})\z/
    HOST_IN_IT = Data.pattern(RULES["host_in_it"], Regexp::IGNORECASE)

    # The names, or an ArgumentError saying what is wrong with them.
    def self.checked(found)
      raise ArgumentError, "not a list of names" unless found.is_a?(Hash) && KINDS.all? { |kind| found[kind].is_a?(Array) }

      KINDS.each do |kind|
        raise ArgumentError, "too many names in #{kind}" if found[kind].size > RULES["most_names"]

        odd = found[kind].find { |name| !name.is_a?(String) || !name.match?(PLAIN) }
        raise ArgumentError, "not a plain name in #{kind}: #{odd.to_s[0, 60].inspect}" if odd || found[kind].include?(nil)
      end
      innocent = RULES["innocent"].map(&:downcase)
      found["scrapers"].each do |name|
        next unless name.size < 5 || innocent.any? { |agent| agent.include?(name.downcase) }

        raise ArgumentError, "#{name.inspect} would match people's browsers or a search engine"
      end
      (found["hosting"] + found["vpn"]).each do |name|
        next unless RULES["home_companies"].any? { |home| home.include?(name.downcase) || name.downcase.include?(home) }

        raise ArgumentError, "#{name.inspect} would match people's home connections"
      end
      found.slice(*KINDS)
    end

    # A pattern that finds any of these pieces of text, or nil for no names.
    def self.any_of(names)
      pieces = names.reject(&:empty?)
      Regexp.new(pieces.map { |name| Regexp.escape(name) }.join("|"), Regexp::IGNORECASE) if pieces.any?
    end

    # `downloaded`: where newer ones are kept, beside the lists file.
    def initialize(downloaded = nil)
      @downloaded = downloaded
      @lock = Mutex.new
      use(Names.checked(Data.load("names")))
    end

    def current = now[0]
    def scraper?(agent) = now[1]&.match?(agent) || false

    # Keeps a downloaded names.json, if there is nothing wrong with it.
    def save(text)
      raise ArgumentError, "there is nowhere to keep them" unless @downloaded

      names = Names.checked(JSON.parse(text))
      part = "#{@downloaded}.#{Process.pid}.part"
      File.write(part, JSON.generate(names))
      File.rename(part, @downloaded)
      @looked = nil
    end

    # A function that says whether the owner of a network, as the routing tables name it, is a "hosting" or a "vpn" company.
    def company(kind)
      words = ->(names) { /(?<![a-z0-9])(?:#{names.map { |name| Regexp.escape(name) }.join("|")})(?![a-z0-9])/i }
      yes, no = words.call(current[kind]), words.call(current["not_hosting"])
      # It lives as long as one update: a company has many networks.
      Hash.new do |known, owner|
        plain = owner.tr("-_,", " ")
        known[owner] = (yes.match?(plain) || (kind == "hosting" && HOST_IN_IT.match?(plain))) && !no.match?(plain)
      end
    end

    private

    # One object swapped in at once: another thread sees the old names or the new ones, never a mix.
    def use(names) = @now = [names, Names.any_of(names["scrapers"])]

    def due? = @downloaded && (@looked.nil? || ScraperCheck.monotonic - @looked > RECHECK)

    def now
      @lock.synchronize { look if due? } if due?
      @now
    end

    def look
      changed = File.mtime(@downloaded)
      if changed != @changed
        use(Names.checked(JSON.parse(File.read(@downloaded, encoding: "UTF-8"))))
        @changed = changed
      end
    rescue SystemCallError, ArgumentError, JSON::JSONError
      nil # none yet, or a bad one: what we have is better
    ensure
      @looked = ScraperCheck.monotonic
    end
  end
end
