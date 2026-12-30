# frozen_string_literal: true

module ScraperCheck
  # A setting that can't be right. Its text names every one there is, one a line.
  class SettingsError < ArgumentError; end

  # Every setting, with what it is when you leave it out, and what can be wrong with one.
  class Settings
    DEFAULTS = {
      enabled: true,
      # Who draws the check: "turnstile", "hcaptcha" or "recaptcha". The two keys come from them. Without both keys, nobody is ever asked.
      # Left out: SCRAPER_CHECK_SITE_KEY and SCRAPER_CHECK_SECRET_KEY in the environment.
      provider: "turnstile",
      site_key: "",
      secret_key: "",
      # Where the address lists are saved. Without that file, nobody is ever asked.
      lists_file: "",
      # true = a running site downloads new lists by itself once they are update_days old.
      # Leave it false if `scraper-check update-lists` runs from cron or the like.
      auto_update: false,
      update_days: 7,
      # true = also download the newest names of scrapers from django-scraper-check's page on GitHub.
      update_names: false,
      # Lists (by the names in data/sources.json) to leave out, or to add from the ones that are off.
      lists_off: [],
      lists_on: [],
      # Lists of your own: {"The office VPN" => {group: "vpn", url: "https://..."}}
      extra_lists: {},
      # The header your own proxy writes the visitor's address in: "X-Real-IP", or "X-Forwarded-For", which is read from the right. Empty when
      # there is no proxy.
      address_header: "",
      # Proxies of yours with public addresses (a load balancer, a CDN). Private ones needn't be here.
      trusted_proxies: [],
      # false = Cloudflare isn't in front of this site, so whoever comes from there is a program on its servers, and the header it names visitors
      # in (CF-Connecting-IP) is made up.
      behind_cloudflare: true,
      # true = count and log who would be asked, but show the check to nobody.
      only_watch: false,
      # true = also ask everybody from outside home_countries. Update the lists after changing those.
      ask_abroad: false,
      home_countries: ["US"],
      # Addresses or networks: never asked (your own server's, the office's), and always asked.
      allow_ips: [],
      ask_ips: [],
      # Parts of a browser's name (User-Agent): always asked, and never asked. Anybody can type a name, so a name in allow_names is a way in for
      # whoever reads your settings.
      ask_names: [],
      allow_names: [],
      # Beginnings of addresses that aren't pages: an API, webhooks, downloads. Never asked.
      exempt_paths: [],
      # The same, for the folders your files (pictures, scripts, styles) are in.
      static_paths: [],
      # Beginnings of addresses that are never taken for hidden files, like "/wp-login.php" on a WordPress site.
      not_hidden: [],
      # A cookie EVERY visitor gets on their first page, if your site has one: who never keeps it is a program.
      visitor_cookie: "",
      # Beginnings of addresses where a visitor with no cookie and no page before it is asked at once. It can ask real people who open a link
      # from an email or a message.
      ask_straight_to: [],
      # Different pages one visitor may open before being asked (again).
      pages_a_minute: 60,
      pages_an_hour: 600,
      pass_hours: 12,
      # Days an address the traffic watcher caught is kept after it was last seen.
      keep_days: 30,
      # For who can't do the check: an email address, a phone number, or a page ("/contact/", never asked).
      contact: "",
      # The check's own address. The middleware answers it itself.
      human_path: "/are-you-human/",
      # Where things are counted. nil = in this process's memory; "redis://..." or RedisStore.new(client) = shared by all.
      store: nil,
      # Called with the framework's request: true for people who are never asked.
      signed_in: nil,
      # Called with the framework's request and the reason, when somebody is asked and when somebody passed.
      on_asked: nil,
      on_passed: nil,
      # Called with a Page, gives the HTML: your own page in place of the built-in one.
      template: nil,
      # Anything with info, warn and error, like a Logger. nil = warnings and errors go to the error output.
      logger: nil
    }.freeze
    PATHS = %i[exempt_paths static_paths not_hidden ask_straight_to].freeze
    NETWORKS = %i[allow_ips ask_ips trusted_proxies].freeze
    FROM_ENVIRONMENT = {site_key: "SCRAPER_CHECK_SITE_KEY", secret_key: "SCRAPER_CHECK_SECRET_KEY"}.freeze

    attr_reader(*DEFAULTS.keys)

    # The settings in a JSON file. A relative `lists_file` in it is beside that file, wherever the program was started.
    def self.from_file(path)
      found = JSON.parse(File.read(path, encoding: "UTF-8"))
      raise SettingsError, "#{File.basename(path)} holds one {...} with settings in it." unless found.is_a?(Hash)

      file = found["lists_file"]
      found["lists_file"] = File.expand_path(file, File.dirname(File.expand_path(path))) if file.is_a?(String) && !file.empty?
      found.transform_keys(&:to_sym)
    end

    # A SettingsError names everything that is wrong.
    def initialize(given)
      given = given.transform_keys { |name| name.to_s.to_sym }
      FROM_ENVIRONMENT.each { |name, variable| given[name] ||= ENV.fetch(variable, "") }
      given[:lists_file] = given[:lists_file].to_path if given[:lists_file].respond_to?(:to_path)
      given[:store] = named_store(given[:store]) if given[:store].is_a?(String)
      wrong = problems(given)
      raise SettingsError, wrong.join("\n") if wrong.any?

      DEFAULTS.merge(given).each { |name, value| instance_variable_set("@#{name}", value) }
      freeze
    end

    # The secret key belongs in no log.
    def inspect = "#<ScraperCheck::Settings>"
    alias to_s inspect

    # What isn't wrong, but means that nobody is asked, or not what you'd think.
    def worries
      found = []
      if contact != "" && !Page.contact_link(contact)
        found << "contact is an email address, a phone number, or a page: '/contact/' or 'https://...'. It isn't shown now."
      end
      %i[exempt_paths static_paths].each do |name|
        next unless public_send(name).include?("/")

        found << "#{name} has '/' in it, which every address begins with, so nobody is ever asked. To switch the check off, set enabled to false."
      end
      found << "ask_abroad is on without any home_countries, so nobody is asked for being abroad." if ask_abroad && home_countries.empty?
      return found unless enabled

      found << "only_watch is on: it counts who would be asked, and asks nobody." if only_watch
      if site_key.empty? || secret_key.empty?
        found << "site_key and secret_key aren't both set, so nobody is asked anything."
      elsif lists_file.empty?
        found << "lists_file isn't set, so nobody is asked anything."
      end
      found
    end

    private

    def named_store(text)
      return nil if ["", "memory"].include?(text)
      unless text.start_with?("redis://", "rediss://", "unix://")
        raise SettingsError, 'store is "memory", "redis://...", or an object with add, incr, get, set and delete.'
      end

      RedisStore.from_url(text)
    rescue LoadError
      raise SettingsError, 'store: Redis needs one more gem: gem "redis"'
    rescue ArgumentError => e
      raise e.is_a?(SettingsError) ? e : SettingsError.new("store: #{e.message}")
    end

    def problems(given)
      unknown = (given.keys - DEFAULTS.keys).map do |name|
        also = name.to_s.downcase
        "There is no setting called #{name}." + (DEFAULTS.key?(also.to_sym) ? " It is called #{also}." : "")
      end
      wrong = given.slice(*DEFAULTS.keys).filter_map { |name, value| wrong_type(name, value) }
      return unknown + wrong if wrong.any? # the rest would only trip over them

      unknown + wrong_values(DEFAULTS.merge(given))
    end

    def wrong_type(name, value)
      case DEFAULTS[name]
      when nil
        "#{name} is something that can be called: a lambda, a method." unless value.nil? || %i[store logger].include?(name) || value.respond_to?(:call)
      when true, false then "#{name} is true or false, not #{value.inspect}." unless [true, false].include?(value)
      when Numeric then "#{name} is a number above 0, not #{value.inspect}." unless value.is_a?(Numeric) && value.real? && value > 0 && value.finite?
      when String then "#{name} is text#{", not #{value.inspect}" unless name == :secret_key}." unless value.is_a?(String)
      when Hash then "#{name} is a hash, not #{value.inspect}." unless value.is_a?(Hash)
      else
        return "#{name} is a list: [#{value.inspect}]." unless value.is_a?(Array)

        odd = value.find { |one| !one.is_a?(String) }
        "#{name}: #{odd.inspect} isn't text." if odd || value.include?(nil)
      end
    end

    def wrong_values(said)
      found = []
      providers = Data.load("providers").keys
      found << "provider is one of #{providers.join(", ")}." unless providers.include?(said[:provider])
      PATHS.each { |name| said[name].each { |path| found << "#{name}: #{path.inspect} doesn't start with a /." unless path.start_with?("/") } }
      NETWORKS.each { |name| said[name].each { |text| found << "#{name}: #{text.inspect} isn't an address or a network." unless Spans.network(text.strip) } }
      found += Sources.problems(said[:lists_on], said[:lists_off], said[:extra_lists]).map { |text| "The lists: #{text}" }
      path, header = said[:human_path], said[:address_header]
      unless path.match?(%r{\A(/[A-Za-z0-9._~-]+)+/?\z})
        found << "human_path is a path of its own on this site, like #{DEFAULTS[:human_path].inspect}, not #{path.inspect}."
      end
      if header != "" && (!header.match?(/\A[A-Za-z0-9!#$%&'*+.^`|~-]+\z/) || header.match?(/\AHTTP-/i)) # no underscore: that is how Rack writes one
        plain = header.upcase.delete_prefix("HTTP_").tr("_", "-").split("-").map(&:capitalize).join("-")
        found << "address_header is the header as it is sent: #{plain.inspect}."
      end
      missing = said[:store] ? STORE_METHODS.reject { |name| said[:store].respond_to?(name) } : []
      found << "store: it has no #{missing.join(" and no ")}." if missing.any?
      found
    end
  end
end
