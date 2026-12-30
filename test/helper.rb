# frozen_string_literal: true

require "minitest/autorun"
require "tmpdir"
require "scraper_check"

CASES = JSON.parse(File.read(File.join(__dir__, "conformance.json"), encoding: "UTF-8"))
LISTS = File.join(__dir__, "test-lists.bin")
HOME, CLOUD, GOOGLE = "8.20.30.40", "3.10.20.30", "66.249.64.5" # made-up visitors, in test-lists.bin
HUMAN = "/are-you-human/"
BROWSER = {
  "User-Agent" => "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/143.0.0.0 Safari/537.36",
  "Accept-Language" => "en-US,en;q=0.9", "Sec-Fetch-Mode" => "navigate"
}.freeze

class Quiet
  attr_reader :said

  def initialize = @said = []
  %i[info warn error].each { |name| define_method(name) { |text| @said << text } }
end

class Clock
  attr_accessor :now

  def initialize = @now = 1_800_000_000.0
  def call = @now
end

module Making
  def make(**given)
    checker = ScraperCheck::Checker.new(**{site_key: "site-key", secret_key: "secret-key", lists_file: LISTS, address_header: "X-Real-IP", logger: Quiet.new, **given})
    checker.ask_provider = ->(_url, fields) { {"success" => fields["response"] == "good"} }
    checker
  end

  def visit(address = HOME, target = "/some-page/", method: "GET", https: true, form: nil, prefix: "", remote: "127.0.0.1", headers: {})
    sent = {**BROWSER, "X-Real-IP" => address, **headers}
    method, sent["Content-Type"] = "POST", "application/x-www-form-urlencoded" if form
    body = form ? URI.encode_www_form(form) : ""
    ScraperCheck::Request.new(method, target, https: https, remote: remote, headers: sent.compact, prefix: prefix) { |most| body[0, most] }
  end

  def header(answer, name) = answer.headers.to_h[name]
  def passing(checker, address = CLOUD, **form) = checker.check(visit(address, HUMAN, form: {"cf-turnstile-response" => "good", **form.transform_keys(&:to_s)}))
end

class Case < Minitest::Test
  include Making
end
