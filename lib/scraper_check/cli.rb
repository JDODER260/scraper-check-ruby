# frozen_string_literal: true

require "optparse"

module ScraperCheck
  # scraper-check update-lists | explain | kept-about | report
  module Cli
    module_function

    def update_lists(checker, say = method(:puts))
      counted = checker.update_lists(say: say, warn: say)
      say.call("Saved #{counted.size} lists to #{checker.settings.lists_file}")
      0
    rescue Updating::Refused => e
      say.call(e.message)
      1
    end

    def explain(checker, address, name = "", say = method(:puts))
      checker.explain(address, name).each { |what, answer| say.call("#{what}: #{answer}") }
      0
    rescue ArgumentError => e
      say.call(e.message)
      1
    end

    def kept_about(checker, text, delete: false, say: method(:puts))
      address = Address.parse(text)
      if address.nil?
        say.call("#{text.inspect} isn't an address.")
        return 1
      end
      only_here(checker, say)
      kept = checker.watcher.kept_about(address)
      kept.each { |key, value| say.call("#{key} = #{value}") }
      checker.watcher.forget_about(address) if delete
      say.call(if kept.empty? then "Nothing is kept." else delete ? "Deleted." : "#{kept.size} things. --delete takes them away." end)
      0
    end

    def report(checker, days = 7, say = method(:puts))
      only_here(checker, say)
      age = checker.lists.age
      say.call(age ? "Address lists: #{age.round} days old" : "No address lists yet: nobody is asked.")
      checker.watcher.totals(days).each do |day, row|
        asked = row.slice(*Checker::WHY.keys)
        say.call("#{day}: asked #{asked.values.sum}, passed #{row.fetch("passed", 0)}")
        asked.sort_by { |_, n| -n }.each { |what, n| say.call("    #{Checker::WHY[what]}: #{n} (#{row.fetch("ok-#{what}", 0)} passed)") }
      end
      0
    end

    def only_here(checker, say)
      return unless checker.in_memory?

      say.call("The store is this program's own memory, so what the running site counted isn't seen here. Use Redis for that.")
    end

    def main(argv)
      with = {name: "", days: 7}
      parser = OptionParser.new do |o|
        o.banner = "Usage: scraper-check [--config FILE] [--lists-file FILE] update-lists | explain ADDRESS | kept-about ADDRESS | report"
        o.on("--config FILE", "a JSON file with your settings")
        o.on("--lists-file FILE", "where the lists are, in place of the one in --config")
        o.on("--name NAME", "explain: the browser's name (User-Agent) it used")
        o.on("--delete", "kept-about: delete it all; this can't be undone")
        o.on("--days N", Integer, "report: how many days")
      end
      command, address, *more = parser.parse(argv, into: with)
      checker = lambda do
        given = with[:config] ? Settings.from_file(with[:config]) : {}
        given[:lists_file] = with[:"lists-file"] if with[:"lists-file"]
        Checker.new(**given, auto_update: false)
      end
      raise OptionParser::ParseError, "too much: #{more.join(" ")}" if more.any?

      case [command, address]
      in ["update-lists", nil] then update_lists(checker.call)
      in ["report", nil] then report(checker.call, with[:days])
      in ["explain", String] then explain(checker.call, address, with[:name])
      in ["kept-about", String] then kept_about(checker.call, address, delete: with[:delete])
      else
        warn parser.help
        2
      end
    rescue OptionParser::ParseError, SettingsError, SystemCallError, JSON::ParserError => e
      warn e.message
      2
    end
  end
end
