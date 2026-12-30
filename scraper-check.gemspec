# frozen_string_literal: true

require_relative "lib/scraper_check/version"

Gem::Specification.new do |s|
  s.name = "scraper-check"
  s.version = ScraperCheck::VERSION
  s.author = "JDODER260"
  s.summary = "An \"Are you human?\" page for the visitors who look like scrapers and AI crawlers, and only for them. For any Rack site."
  s.homepage = "https://github.com/JDODER260/scraper-check-ruby"
  s.license = "MIT"
  s.required_ruby_version = ">= 3.2"
  s.files = Dir["lib/**/*", "exe/*", "*.md", "LICENSE"]
  s.bindir = "exe"
  s.executables = ["scraper-check"]
  s.metadata = {"changelog_uri" => "#{s.homepage}/blob/main/CHANGELOG.md", "bug_tracker_uri" => "#{s.homepage}/issues"}
end
