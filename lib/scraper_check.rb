# frozen_string_literal: true

require "json"

# An "Are you human?" page for the visitors who look like scrapers and AI crawlers, and only for them.
module ScraperCheck
  # What comes along in data/, the same in every language's version.
  module Data
    DIR = File.expand_path("scraper_check/data", __dir__)
    @held = {}

    def self.text(name) = File.read(File.join(DIR, name), encoding: "UTF-8")
    def self.load(name) = @held[name] ||= JSON.parse(text("#{name}.json"), freeze: true)

    # A pattern out of data/. There ^ and $ are the ends of the text; in Ruby they are the ends of a line.
    def self.pattern(text, options = nil) = Regexp.new(text.gsub("^", "\\A").gsub("$", "\\Z"), options)
  end
end

%w[version networks lists_file lists names sources store settings request passes csp page provider updating watcher checker middleware cli].each do |part|
  require_relative "scraper_check/#{part}"
end
