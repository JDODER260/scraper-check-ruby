# frozen_string_literal: true

require_relative "helper"
require "rack"
require "rack/lint"
require "rack/mock"

class RackTest < Case
  def setup(before = ->(app) { app })
    checker = make(signed_in: ->(request) { request.params["member"] == "yes" })
    site = ->(env) { [200, {"content-type" => "text/plain"}, ["the page #{env["rack.input"]&.read}"]] }
    @app = Rack::MockRequest.new(Rack::Lint.new(before.call(ScraperCheck::Middleware.new(Rack::Lint.new(site), checker))))
  end

  def ask(method, path, address, **more)
    env = {**BROWSER, "X-Real-IP" => address}.transform_keys { |name| "HTTP_#{name.upcase.tr("-", "_")}" }
    @app.request(method, path, "REMOTE_ADDR" => "127.0.0.1", **env, **more)
  end

  def test_when_somebody_read_the_form_first
    require "rack/method_override"
    setup(->(app) { Rack::MethodOverride.new(app) })
    passed = ask("POST", HUMAN, CLOUD, "CONTENT_TYPE" => "application/x-www-form-urlencoded", input: "cf-turnstile-response=good&next=/a")
    assert_equal [303, "/a"], [passed.status, passed["location"]]
  end

  def test_a_site
    assert_equal "the page ", ask("GET", "/", HOME).body
    asked = ask("GET", "/caf%C3%A9?x=1", CLOUD)
    assert_equal 403, asked.status
    assert_includes asked.body, 'value="/caf%C3%A9?x=1"'
    form = {"CONTENT_TYPE" => "application/x-www-form-urlencoded", input: "cf-turnstile-response=good&next=/caf%25C3%25A9"}
    passed = ask("POST", HUMAN, CLOUD, **form)
    assert_equal [303, "/caf%C3%A9"], [passed.status, passed["location"]]
    assert_equal "the page ", ask("GET", "/", CLOUD, "HTTP_COOKIE" => passed["set-cookie"].split(";").first).body
    assert_equal "the page a=1", ask("POST", "/form", CLOUD, input: "a=1").body
    assert_equal 200, ask("GET", "/x?member=yes", CLOUD).status
    assert_equal "", ask("HEAD", "/", CLOUD).body
  end
end
