# frozen_string_literal: true

require_relative "helper"

# The cases every language's version answers alike. django-scraper-check gave the answers.
class ConformanceTest < Case
  include ScraperCheck

  DONE = []
  Minitest.after_run { (left = CASES.keys - DONE - %w[about base_settings]).empty? or abort "cases nobody ran: #{left}" }

  def cases(part)
    DONE << part
    refute_empty CASES[part]
    CASES[part]
  end

  def settings_of(given)
    all = {**CASES["base_settings"], **given["settings"]}
    all["lists_file"] = LISTS if all["lists_file"] != ""
    all.transform_keys(&:to_sym)
  end

  def test_who_is_asked
    cases("why").each do |one|
      asked = []
      checker = make(**settings_of(one), signed_in: ->(native) { native["signed_in"] }, on_asked: ->(_, why) { asked << why })
      one["steps"].each_with_index do |step, i|
        cookies = step["cookies"].dup
        unless step["pass"].empty?
          text = "v1.#{Digest::SHA256.hexdigest(step["pass"])[0, 16]}.99999999999"
          cookies[Passes::COOKIE] = "#{text}.#{Passes.signature("secret-key", text)}"
        end
        headers = {**step["headers"], "cookie" => cookies.map { |k, v| "#{k}=#{v}" }.join("; ")}
        asked.clear
        answer = checker.check(ScraperCheck::Request.new(step["method"], step["path"], https: step["https"], remote: step["remote"], headers: headers, native: step))
        assert_equal [step["why"]].compact, asked, "#{one["name"]} #{i}"
        assert_equal step["why"].nil?, answer.nil?
      end
    end
  end

  def test_whose_address
    cases("visitor").each do |one|
      checker = make(**settings_of(one), address_header: one["address_header"])
      said = checker.visitor(ScraperCheck::Request.new("GET", "/", remote: one["remote"], headers: one["headers"]))&.to_s
      one["visitor"].nil? ? assert_nil(said, one.inspect) : assert_equal(one["visitor"], said, one.inspect)
    end
  end

  def test_reading_the_lists
    cases("reading").each do |one|
      found = Sources.read(one["format"], one["text"], ["US"], Names.new)
      assert_equal one["spans"], found.to_h { |v, rows| [v.to_s, rows.map { |row| row.map(&:to_s) }] }, one["format"]
    end
  end

  def test_the_small_ones
    {
      "hidden" => Watcher.method(:hidden?), "local" => ->(text) { Networks.local?(Address.parse(text)) }, "parse" => ->(text) { Address.parse(text)&.to_s },
      "contact" => Page.method(:contact_link), "next" => Page.method(:next_path), "language" => Page.method(:language)
    }.each do |part, work|
      cases(part).each { |text, right| assert_equal [right], [work.call(text)], "#{part} #{text.inspect}" }
    end
    cases("mostly_without").each { |one| assert_equal one["program"], Watcher.mostly_without?(*one.values_at("without", "kept", "seconds")), one.inspect }
    cases("csp").each { |one| assert_equal one["after"], Csp.with_check(Csp.read(one["before"])), one.inspect }
    cases("pass").each { |one| assert_equal one["id"], Passes.read(*one.values_at("secret", "cookie", "now")).to_s, one.inspect }
  end

  def test_names
    cases("names").each do |one|
      ok = begin
        Names.checked(one["names"].nil? ? Data.load("names") : one["names"]) && true
      rescue ArgumentError
        false
      end
      assert_equal one["ok"], ok, one["what"]
    end
  end
end
