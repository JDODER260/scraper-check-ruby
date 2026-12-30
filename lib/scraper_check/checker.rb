# frozen_string_literal: true

module ScraperCheck
  # Where warnings go when no logger was given.
  module ErrorOutput
    module_function

    def info(_text) = nil
    def warn(text) = Kernel.warn(text)
    def error(text) = Kernel.warn(text)
  end

  # Who gets the "Are you human?" page, and why. One for a site, made when it starts:
  #
  #   ScraperCheck::Checker.new(site_key: "...", secret_key: "...", lists_file: "...")
  #
  # It never blocks anybody: a person always gets the check, passes it once and goes on. And a check that breaks stops nobody: whatever goes wrong
  # in here, the visitor gets the page they came for.
  class Checker
    RULES = Data.load("rules")
    WHY = RULES["why"] # {"cloud" => "Rented server", ...}
    MONITORS = Data.pattern(RULES["monitors"], Regexp::IGNORECASE)
    PROGRAMS = Data.pattern(RULES["programs"], Regexp::IGNORECASE)
    HONEST = Data.pattern(RULES["honest"], Regexp::IGNORECASE) # bots that say so: link previews, other search engines
    SENDS_FETCH_MODE = Data.pattern(RULES["sends_fetch_mode"])
    BIGGEST_FORM = 64 * 1024
    OLD = 30 # days
    CSRF_COOKIES = %w[csrftoken csrf_token xsrf-token _csrf].freeze
    HERE = ["", "localhost", "127.0.0.1", "[::1]", "example.org"].freeze

    attr_reader :settings, :lists, :names, :watcher
    # To be replaced in tests: called with an address, and with an address and a form.
    attr_writer :fetch, :ask_provider

    def initialize(clock: -> { Time.now.to_f }, **given)
      @settings = s = Settings.new(given)
      @clock = clock
      @log = s.logger || ErrorOutput
      @in_memory = s.store.nil? || s.store.is_a?(MemoryStore)
      @watcher = Watcher.new(s, Guarded.new(s.store || MemoryStore.new(clock: clock), @log), clock)
      @lists = Lists.new(s.lists_file) { if_old }
      @names = Names.new(s.update_names && !s.lists_file.empty? ? File.join(File.dirname(s.lists_file), "names.json") : nil)
      @allowed, @asked, @proxies = Networks.new(s.allow_ips), Networks.new(s.ask_ips), Networks.new(s.trusted_proxies)
      @ask_names, @allow_names = Names.any_of(s.ask_names), Names.any_of(s.allow_names)
      @skip = RULES["not_pages"] + s.exempt_paths + s.static_paths
      @contact_path = s.contact[/\A[^?#]*/]
      @told = {}
      @fetch, @ask_provider = Updating.method(:fetch), Provider.method(:ask)
      s.worries.each { |worry| @log.warn("scraper-check: #{worry}") }
    end

    def inspect = "#<ScraperCheck::Checker>"
    def in_memory? = @in_memory

    # The Answer to send instead of the page, or nil for "go on".
    def check(request)
      return human(request) if own_page?(request)

      reason, address = look(request)
      settle(request, reason, address) if reason
    rescue StandardError => e # the site matters more than who is reading it
      broken(request, e)
    end

    # ---------------------------------------------------------- whose address is it

    # The visitor's real address, or nil when it can't be told for sure, and how that was found out.
    #
    # `address_header` is read only when the connection comes from this server, a private network or a trusted proxy. Every proxy adds an entry on
    # the right, so it is read from there, past our own proxies, to the first address that isn't ours: anything further left is only what the
    # visitor typed.
    #
    # When that address is Cloudflare's, the visitor is the one Cloudflare names. If it names nobody, nobody is judged: that would be judging
    # everybody at once. No address of the connection at all is a server listening on a socket file: only this machine's own proxy gets in there.
    def trace(request)
      address, how = Address.parse(request.remote), "the connection itself"
      if address.nil? || ours?(address)
        request.headers.fetch(@settings.address_header.downcase, "").split(",").reverse_each do |entry|
          said = Address.parse(without_port(entry.strip)) or break
          address, how = said, @settings.address_header
          break unless ours?(said)
        end
      end
      return [nil, "no address at all"] if address.nil?
      return [address, "#{how}: this server or a private network"] if Networks.local?(address)
      return [nil, "one of trusted_proxies, which didn't say who it is"] if @proxies.include?(address)

      if @settings.behind_cloudflare && @lists.cloudflare?(address)
        edge, address = address, Address.parse(request.headers["cf-connecting-ip"])
        if address.nil? || Networks.local?(address)
          return [edge, "#{how}, one of Cloudflare's own in ask_ips"] if @asked.include?(edge)

          return [nil, "from Cloudflare, which didn't say who it is"]
        end
        how = "CF-Connecting-IP, from Cloudflare"
      end
      [address, how]
    end

    def visitor(request) = trace(request).first

    def https?(request)
      return true if request.https

      remote = Address.parse(request.remote)
      request.headers.fetch("x-forwarded-proto", "").split(",").last.to_s.strip.casecmp?("https") && (remote.nil? || ours?(remote))
    end

    # ---------------------------------------------------------- the rules

    # Switched on, and the check itself can work: it has its keys and its lists.
    def on? = @settings.enabled && !@settings.site_key.empty? && !@settings.secret_key.empty? && @lists.ready?

    # The reason this visit gets the check (a key of WHY), or nil. It counts as a visit.
    def why(request, signed_in: false)
      reason, = look(request)
      reason unless signed_in
    end

    # Whether this is something no check may ever stop. For a site that has a check of its own for everybody.
    def never_asked?(request)
      !left_alone(request).first.nil?
    rescue StandardError => e
      @log.error("scraper-check failed: #{e.class}: #{e.message}")
      false
    end

    # Why nobody at this address is ever asked, in words, or nil.
    def let_through(address, agent)
      if Networks.local?(address) then "this server or a private network"
      elsif @lists.inside?("search", address) then "a search engine's own crawler"
      # By name only while the lists don't have the monitors' addresses.
      elsif @lists.inside?("monitors", address) || (MONITORS.match?(agent) && !@lists.has?("monitors")) then "an uptime monitor"
      elsif @allowed.include?(address) then "in allow_ips"
      end
    end

    # What the names, the lists and the traffic watcher have on somebody, before looking at what they do.
    def on_a_list(address, agent)
      return "name" if @names.scraper?(agent) || @ask_names&.match?(agent)
      return "scraper" if @asked.include?(address)

      found = {"scraper" => "scrapers", "vpn" => "vpn", "cloud" => "cloud"}.find { |_, group| @lists.inside?(group, address) }
      return found.first if found
      return "cloud" if @lists.cloudflare?(address) # nobody lives there: a program on Cloudflare's own servers
      return "abroad" if @settings.ask_abroad && @lists.abroad?(address)

      "watcher" if @watcher.watched?(address)
    end

    # ---------------------------------------------------------- for the owner

    # A Content-Security-Policy header with the check's box let in: for the check page only.
    def csp(policy) = Csp.header_with_check(policy, @settings.provider)

    # robots.txt's part for the AI crawlers. `allow` stays open to them.
    def robots_lines(allow: [])
      ["# AI crawlers: please stay out.", *@names.current["robots"].map { |name| "User-agent: #{name}" }, *allow.map { |path| "Allow: #{path}" }, "Disallow: /"]
    end

    # Downloads every list now. Updating::Refused if they aren't good enough; the old file is kept then.
    def update_lists(say: ->(_) {}, warn: ->(text) { @log.warn("scraper-check: #{text}") })
      Updating.update(@settings, @names, fetch: @fetch, say: say, warn: warn).tap { @lists.look_again }
    end

    # Would this address be asked, and why? {what => answer, ...}. It counts nothing.
    def explain(text, agent = "")
      address = Address.parse(text) or raise ArgumentError, "#{text.inspect} isn't an address."
      never = let_through(address, agent)
      reason = on_a_list(address, agent) unless never
      answer = if !on? then "no: the check is off, or has no keys or no lists"
               elsif never then "never: #{never}"
               else
                 reason ? "yes: #{WHY[reason]}" : "not for its address or name. What it does can still change that"
               end
      {"Address" => address.to_s, "On the lists as" => @lists.groups_of(address).join(", ").then { |s| s.empty? ? "nothing" : s }, "Asked" => answer}
    end

    private

    def broken(request, error)
      # A store that is down was logged where it happened.
      @log.error("scraper-check failed, so this visitor wasn't asked: #{error.class}: #{error.message}") unless error.is_a?(StoreDown)
      # The check's own address has no page behind it. Whoever is there wants to go on.
      go_on("/") if own_page?(request)
    end

    def told_of(callback, request, reason)
      callback&.call(request.native, reason)
    rescue StandardError => e # whatever the site's own code does
      @log.error("scraper-check: a callback failed: #{e.class}: #{e.message}")
    end

    def ours?(address) = Networks.local?(address) || @proxies.include?(address)

    # Some load balancers write 203.0.113.9:51234 or [2001:db8::1]:51234.
    def without_port(text)
      return text[1..].partition("]").first if text.start_with?("[")

      text.count(":") == 1 ? text.partition(":").first : text
    end

    # Whether this isn't a page somebody opens, or is the one for who can't do the check.
    def skipped?(path)
      path.start_with?(*@skip) || path == @contact_path || (path.start_with?("/sitemap") && path.end_with?(".xml", ".xml.gz", ".txt"))
    end

    # Why this is never asked, in words, or nil. And the visitor's address, if it was looked at.
    def left_alone(request)
      return ["not a GET for a page", nil] unless %w[GET HEAD].include?(request.method)
      return ["not a page (exempt_paths, static_paths, robots.txt...)", nil] if skipped?(request.path)
      return ["its name is in allow_names", nil] if @allow_names&.match?(request.agent)

      address = visitor(request)
      return ["its address can't be told", nil] if address.nil?

      hidden_visitors(request) if Networks.local?(address)
      [let_through(address, request.agent), address]
    end

    # Cheap things first. The sign-in is asked after this, and only when it matters.
    def look(request)
      return nil unless on?

      never, address = left_alone(request)
      return nil if never

      passed = Passes.read(@settings.secret_key, request.cookies.fetch(Passes::COOKIE, ""), @clock.call)
      # Counted by the pass, not the address: a school behind one address shares no limit, and passing again starts a new count. There is nobody to
      # unwatch, so no address either.
      return (["pages", nil] if @watcher.too_many?("pass:#{passed}", request.target)) if passed

      [reason(request, address), address]
    end

    def reason(request, address)
      agent, s = request.agent, @settings
      if Watcher.hidden?(request.path, s.not_hidden)
        @watcher.catch(address, Watcher::HIDDEN_FILE)
        return "watcher"
      end
      return "pages" if @watcher.too_many?(address, request.target)

      listed = on_a_list(address, agent)
      @watcher.seen_again(address) if listed == "watcher"
      return listed if listed
      return "browser" if https?(request) && not_a_browser?(request) # browsers send those headers over https only
      return nil if HONEST.match?(agent)
      return "watcher" if s.visitor_cookie != "" && @watcher.never_keeps_cookies?(address, request.cookies.key?(s.visitor_cookie), request.route)

      "direct" if straight_there?(request)
    end

    # At one of ask_straight_to, from nowhere (typed in, a bookmark, a link in a message) and with no cookie.
    def straight_there?(request)
      s, headers = @settings, request.headers
      return false unless request.path.start_with?(*s.ask_straight_to)
      return false if headers.fetch("referer", "") != "" || headers.fetch("sec-fetch-site", "none") != "none"
      return !request.cookies.key?(s.visitor_cookie) if s.visitor_cookie != ""

      (request.cookies.keys.map(&:downcase) - CSRF_COOKIES - [Passes::COOKIE]).empty?
    end

    # A program: no name, a program's name, or a browser's name without what it always sends.
    def not_a_browser?(request)
      agent = request.agent
      return true if agent.empty? || PROGRAMS.match?(agent)
      return false if HONEST.match?(agent) || !agent.start_with?("Mozilla/")
      return true unless request.headers.key?("accept-language")

      version = agent[SENDS_FETCH_MODE, 1]
      !version.nil? && version[0, 6].to_i >= RULES["sends_fetch_mode_since"] && !request.headers.key?("sec-fetch-mode")
    end

    # Every visitor looks like this server: say so, because then nobody is ever asked.
    def hidden_visitors(request)
      host = request.headers.fetch("host", "").sub(/:\d+\z/, "")
      return if HERE.include?(host) || @settings.address_header != "" || !%w[x-forwarded-for x-real-ip].any? { |name| request.headers.key?(name) }

      once("header", "visitors come through a proxy, but address_header isn't set, so nobody is asked anything")
    end

    def once(what, text)
      @log.warn("scraper-check: #{text}") unless @told[what]
      @told[what] = true
    end

    def settle(request, reason, address)
      if @settings.signed_in&.call(request.native)
        @watcher.person!(address, signed_in: true) if address
        return nil
      end
      @watcher.tally(reason)
      told_of(@settings.on_asked, request, reason)
      if @settings.only_watch
        @log.info("scraper-check would ask: #{reason}")
        return nil
      end
      page(request, request.target, why: reason)
    end

    # ---------------------------------------------------------- the check's own page

    def own_page?(request)
      own = (request.prefix + @settings.human_path).chomp("/")
      [own, "#{own}/", "#{own}/style.css"].include?(request.path)
    end

    def form(request)
      return {} unless request.headers.fetch("content-type", "").start_with?("application/x-www-form-urlencoded")

      body = request.body(BIGGEST_FORM + 1)
      body.bytesize > BIGGEST_FORM ? {} : Percent.form(body)
    end

    # The form posts here, and passing goes on to the page they wanted.
    def human(request)
      if request.path.end_with?("/style.css")
        return sent(request, 200, [["content-type", "text/css; charset=utf-8"], ["cache-control", "public, max-age=86400"]], Data.text("human.css"))
      end
      return sent(request, 405, [["content-type", "text/plain"], ["allow", "GET, HEAD, POST"]], "") unless %w[GET HEAD POST].include?(request.method)

      form = request.method == "POST" ? form(request) : {}
      onward = Page.next_path(form["next"] || Percent.form(request.query)["next"] || "/")
      return go_on(onward) unless on?
      return page(request, onward, status: 200) unless request.method == "POST"

      why = WHY.key?(form["why"]) ? form["why"] : ""
      token = form.fetch(Provider.about(@settings)["field"], "")
      return page(request, onward, why: why, failed: true) unless Provider.verify(@settings, token, @log, @ask_provider)

      seconds = @settings.pass_hours * 3600
      cookie = Passes.header(Passes.make(@settings.secret_key, @clock.call + seconds), seconds, https?(request))
      answer = go_on(onward)
      answer.headers << ["set-cookie", cookie]
      passed(request, why)
      answer
    end

    def passed(request, why)
      told_of(@settings.on_passed, request, why)
      address = visitor(request)
      @watcher.person!(address) if address && !Networks.local?(address)
      @watcher.tally("passed")
      @watcher.tally("ok-#{why}") unless why.empty?
    rescue StandardError => e # they passed, whatever the store does
      broken(request, e)
    end

    def go_on(where)
      location = Percent.encode(where, %r{[^A-Za-z0-9/:;?#\[\]@!$&'()*+,=%._~-]}n)
      Answer.new(303, [["location", location], ["content-type", "text/plain"], ["cache-control", "no-store"], ["content-length", "0"]], "", false)
    end

    def sent(request, status, headers, body)
      Answer.new(status, [*headers, ["content-length", body.bytesize.to_s]], request.method == "HEAD" ? "" : body, false)
    end

    # The check itself. 403 so no search engine or cache keeps it as the page that was asked for.
    def page(request, onward, status: 403, why: "", failed: false)
      action, lang = request.prefix + @settings.human_path, Page.language(request.headers.fetch("accept-language", ""))
      page = Page.new(action: action, style: "#{action.chomp("/")}/style.css", next: Page.next_path(onward), why: why, failed: failed,
                      site_key: @settings.site_key, provider: Provider.about(@settings), contact: Page.contact_link(@settings.contact), lang: lang,
                      words: Page::WORDS[lang], nonce: request.nonce)
      answer = sent(request, status, [["content-type", "text/html; charset=utf-8"], *Page::NO_STORE], (@settings.template&.call(page) || page.html).to_s)
      answer.asking = true
      answer
    end

    def if_old
      Updating.in_background(@settings, @log) { update_lists }
      return unless @lists.built != 0 && Time.now.to_i - @lists.built > OLD * 86_400

      once("old", "the address lists are over #{OLD} days old. Addresses change hands, so people get asked for nothing. " \
                  "Run `scraper-check update-lists` every week, or set auto_update.")
    end
  end
end
