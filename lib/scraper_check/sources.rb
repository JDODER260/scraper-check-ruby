# frozen_string_literal: true

module ScraperCheck
  # Where the address lists come from, and how to read them.
  #
  # This gem contains no lists: your server downloads them from the people who make them. The addresses and terms are in data/sources.json. The
  # ones that are off have terms you must read yourself first; name them in `lists_on`.
  Source = Struct.new(:group, :url, :format, :terms, :terms_url, :on, :needed, keyword_init: true) do
    def self.from(about) = new(format: "lines", terms: "Your own", terms_url: "", on: true, needed: false, **about.transform_keys(&:to_sym))
  end

  module Sources
    ALL = Data.load("sources").transform_values { |about| Source.from(about) }.freeze
    YOUR_OWN = %w[lines prefixes].freeze # the formats `extra_lists` may have

    PLAIN = {
      # One address or network a line; a CSV's first column; more after a ; # or , is left out.
      "lines" => ->(text) { text.each_line.map { |line| line.strip[/\A[^;#,\s]*/] }.select { |a| a.match?(/\A\d/) || a.include?(":") } },
      # Google's way of writing it, which nearly everybody copied.
      "prefixes" => ->(text) { JSON.parse(text).fetch("prefixes").map { |p| p["ipv4Prefix"] || p["ipv6Prefix"] } },
      "aws" => lambda { |text|
        found = JSON.parse(text)
        found.fetch("prefixes").map { |p| p["ip_prefix"] } + found.fetch("ipv6_prefixes").map { |p| p["ipv6_prefix"] }
      },
      "oracle" => ->(text) { JSON.parse(text).fetch("regions").flat_map { |region| region["cidrs"].map { |c| c["cidr"] } } }
    }.freeze

    module_function

    # A downloaded list as joined ranges.
    def read(format, text, home_countries, names)
      return Spans.of(PLAIN[format].call(text)) if PLAIN.key?(format)

      found = {4 => [], 6 => []}
      codes = home_countries.map(&:upcase)
      matches = names.company(format) unless format == "home"
      numbers(text) do |version, first, last, rest|
        found[version] << [first, last] if matches ? matches[rest.last] : codes.include?(rest.first)
      end
      found.transform_values { |rows| Spans.joined(rows) }
    end

    # Rows of ip-location-db's files: 4 or 6, first and last address as numbers (IPv6: of the /64), and the rest.
    def numbers(text)
      text.each_line(chomp: true) do |line|
        row = line.include?('"') ? quoted(line) : line.split(",")
        next if row.size < 3

        first, last = Integer(row[0], 10), Integer(row[1], 10)
        raise ArgumentError, "an address that can't be" unless first >= 0 && first <= last && last < 1 << 128

        down = last >> 32 == 0 ? 0 : 64
        yield down == 0 ? 4 : 6, first >> down, last >> down, row.drop(2)
      end
    end

    # A row with a company's name in quotes: 1,2,3,"Shop, Inc".
    def quoted(line)
      "#{line},".scan(/\G(?:"((?:[^"]|"")*)"|([^,]*)),/).map { |inside, plain| inside ? inside.gsub('""', '"') : plain }
    end

    # What is wrong with `lists_on`, `lists_off` and `extra_lists`, in words.
    def problems(lists_on, lists_off, extra)
      found = (lists_on + lists_off).reject { |name| ALL.key?(name) }.map { |name| "There is no list called #{name.inspect}." }
      found += lists_off.select { |name| ALL[name]&.needed }.map { |name| "#{name.inspect} can't be left out: the check needs it." }
      extra.each do |name, about|
        about = about.transform_keys(&:to_s) if about.is_a?(Hash)
        if !about.is_a?(Hash) || (%w[group url] - about.keys).any? || (about.keys - %w[group url format]).any?
          found << "#{name.inspect} needs a group and a url (and may have a format)."
        elsif !ListsFile::GROUPS.include?(about["group"]) || about["group"] == "home"
          found << "#{name.inspect}: there is no group #{about["group"].inspect}."
        elsif !about["url"].to_s.start_with?("https://", "file://")
          found << "#{name.inspect}: only https:// and file:// addresses."
        elsif !YOUR_OWN.include?(about.fetch("format", "lines"))
          found << "#{name.inspect}: the format is one of #{YOUR_OWN.join(", ")}."
        end
      end
      found
    end

    # The lists a site uses, by name.
    def wanted(settings)
      ALL.select do |name, source|
        (source.on || settings.lists_on.include?(name)) && (source.needed || !settings.lists_off.include?(name)) &&
          (source.group != "home" || settings.home_countries.any?)
      end.merge(settings.extra_lists.to_h { |name, about| [name.to_s, Source.from(about)] })
    end
  end
end
