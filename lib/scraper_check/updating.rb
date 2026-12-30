# frozen_string_literal: true

require "net/http"

module ScraperCheck
  # Downloading the lists: by `scraper-check update-lists`, or by the site itself (`auto_update`).
  module Updating
    # The new lists aren't good enough to use. The old file is kept.
    class Refused < StandardError; end

    BIGGEST = 80 * 1024 * 1024 # no list is near this
    TIMEOUT = 60
    TRY_AGAIN = 6 * 60 * 60 # seconds before a failed update by the site itself is tried again
    CUT_OFF = 30 * 60       # one that never finished, because the site was restarted in the middle

    module_function

    # A list, over https (or a file of the site's own). Anything else is an ArgumentError.
    def fetch(url, redirects = 5)
      return File.read(url.delete_prefix("file://").sub(%r{\A/(?=[A-Za-z]:/)}, ""), BIGGEST, mode: "rb").force_encoding("UTF-8").scrub if url.start_with?("file://")
      raise ArgumentError, "only https:// and file:// addresses" unless url.downcase.start_with?("https://")

      uri = URI(url)
      whole = +""
      Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: TIMEOUT, read_timeout: TIMEOUT) do |wire|
        wire.request_get(uri.request_uri, "User-Agent" => "Mozilla/5.0 (compatible; address list update)") do |answer|
          if answer.is_a?(Net::HTTPRedirection)
            raise ArgumentError, "sent on too often" if redirects.zero?

            return fetch(onward(url, answer["location"]), redirects - 1)
          end
          raise IOError, "HTTP #{answer.code}" unless answer.is_a?(Net::HTTPOK)

          answer.read_body do |part|
            whole << part
            raise IOError, "far too big" if whole.bytesize > BIGGEST
          end
        end
      end
      whole.force_encoding("UTF-8").scrub
    end

    def onward(url, location)
      found = URI.join(url, location.to_s).to_s
      raise ArgumentError, "sent on to an address that isn't https" unless found.downcase.start_with?("https://")

      found
    end

    # Downloads every list and saves the file. How many addresses or networks each list had.
    #
    # One list being down is only reported, unless it is a needed one. A pile that came back far too small or too wide is Refused, and the old file
    # kept.
    def update(settings, names, fetch:, say:, warn:)
      raise Refused, "lists_file isn't set, so there is nowhere to save the lists." if settings.lists_file.empty?

      if settings.update_names
        begin
          names.save(fetch.call(Names::URL))
          say.call("Newest names: saved")
        rescue StandardError => e # the ones we have are fine
          warn.call("Newest names: skipped (#{e.message})")
        end
      end
      wanted = Sources.wanted(settings)
      rows = ListsFile::GROUPS.to_h { |group| [group, {4 => [], 6 => []}] }
      counted = {}
      url = text = nil
      wanted.sort_by { |_, source| source.url }.each do |name, source| # one download for two lists
        if url != source.url
          url = text = nil # let go of the old one first: some are large
          text = fetch.call(source.url)
          url = source.url
        end
        spans = Sources.read(source.format, text, settings.home_countries, names)
        counted[name] = spans.values.sum(&:size)
        spans.each { |version, part| rows[source.group][version].concat(part) }
      rescue StandardError => e # one list down shouldn't lose the others
        raise Refused, "#{name}: #{e.message} (needed; the old file is kept)" if source.needed

        warn.call("#{name}: skipped (#{e.message})")
      end
      groups = rows.transform_values { |both| both.transform_values { |part| Spans.joined(part) } }
      refuse_odd(groups, settings.home_countries)
      ListsFile.save(settings.lists_file, groups, counted)
      wanted.each_key { |name| say.call("#{name}: #{counted[name]}") if counted.key?(name) }
      counted
    end

    # Half a list of a country would send half its people to the check, and so on: refuse those.
    def refuse_odd(groups, home_countries)
      size = ->(group) { groups[group][4].sum { |first, last| last - first + 1 } }
      wrong = []
      if home_countries.any?
        usa = home_countries.map(&:upcase).include?("US") # the one whose size is known here
        wrong << "home countries" if size["home"].zero? || (usa && (size["home"] < 1_200_000_000 || groups["home"][6].size < 10_000))
      end
      wrong << "cloud" if groups["cloud"][4].size < 1000
      wrong << "search" if groups["search"][4].empty?
      # Gone wrong the other way: nobody's list covers a quarter of the internet.
      wrong += %w[cloud scrapers vpn].select { |group| size[group] > 1_100_000_000 }
      # Let through without a look, so these must stay small.
      wrong += %w[search monitors].select { |group| size[group] > 20_000_000 }
      raise Refused, "Came back wrong, the old file is kept: #{wrong.join(", ")}" if wrong.any?
    end

    # One worker at a time, and after a failure not again for a while.
    def our_turn?(lock)
      FileUtils.mkdir_p(File.dirname(lock))
      if File.exist?(lock)
        about = File.stat(lock)
        File.delete(lock) if Time.now - about.mtime > (about.size.zero? ? CUT_OFF : TRY_AGAIN)
      end
      File.open(lock, File::CREAT | File::EXCL | File::WRONLY).close
      true
    rescue SystemCallError
      false
    end

    # Does the work beside the site's own, if the lists are missing or old and it was asked for. The Thread, or nil.
    def in_background(settings, log)
      return nil unless settings.auto_update && settings.enabled && !settings.lists_file.empty?
      return nil if Time.now.to_i - ListsFile.built(settings.lists_file) < settings.update_days * 86_400

      lock = "#{settings.lists_file}.updating"
      return nil unless our_turn?(lock)

      Thread.new do
        yield
        File.delete(lock)
        log.info("scraper-check: new address lists")
      rescue StandardError => e # tried again in TRY_AGAIN; the old lists still work
        log.warn("scraper-check: the address lists were not updated: #{e.message}")
        File.write(lock, "failed")
      end
    end
  end
end
