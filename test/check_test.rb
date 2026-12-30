# frozen_string_literal: true

require_relative "helper"

class CheckTest < Case
  include ScraperCheck

  def test_asked_once_and_going_on
    checker = make(contact: "help@shop.example")
    assert_nil checker.check(visit(HOME))
    asked = checker.check(visit(CLOUD, "/a?b=1&c=2"))
    assert_equal [403, true], [asked.status, asked.asking]
    assert_includes asked.body, 'name="next" value="/a?b=1&amp;c=2"'
    assert_includes asked.body, "mailto:help@shop.example"
    assert_includes header(asked, "cache-control"), "no-store"
    assert_equal asked.body.bytesize.to_s, header(asked, "content-length")
    passed = passing(checker, next: "/a?b=1", why: "cloud")
    assert_equal [303, "/a?b=1"], [passed.status, header(passed, "location")]
    assert_match(/; Path=\/; Max-Age=43200; HttpOnly; SameSite=Lax; Secure\z/, header(passed, "set-cookie"))
    assert_nil checker.check(visit(CLOUD, headers: {"Cookie" => header(passed, "set-cookie").split(";").first}))
    refute_nil checker.check(visit(CLOUD, headers: {"Cookie" => "#{Passes::COOKIE}=v1.0123456789abcdef.99999999999.#{"0" * 64}"}))
    assert_equal({"cloud" => 1 + 1, "passed" => 1, "ok-cloud" => 1}, checker.watcher.totals(1).values.first)
  end

  def test_not_passed_and_never_to_another_site
    failed = make.check(visit(CLOUD, HUMAN, form: {"cf-turnstile-response" => "bad"}))
    assert_equal 403, failed.status
    assert_includes failed.body, 'role="alert"'
    assert_equal "/", header(passing(make, next: "//evil.example"), "location")
    assert_equal "/caf%C3%A9", header(passing(make, next: "/café"), "location")
    assert_equal "/", header(passing(make, next: "/x\r\nSet-Cookie: a=b"), "location")
  end

  def test_the_page_by_hand
    checker = make
    page = checker.check(visit(HOME, HUMAN, headers: {"Accept-Language" => "de-AT"}))
    assert_equal 200, page.status
    assert_includes page.body, '<html lang="de">'
    head = checker.check(visit(HOME, HUMAN, method: "HEAD"))
    assert_equal ["", true], [head.body, header(head, "content-length").to_i > 0]
    assert_equal 405, checker.check(visit(HOME, HUMAN, method: "PUT")).status
    assert_equal "text/css; charset=utf-8", header(checker.check(visit(CLOUD, "#{HUMAN}style.css")), "content-type")
    off = make(enabled: false).check(visit(HOME, "#{HUMAN}?next=/a"))
    assert_equal [303, "/a"], [off.status, header(off, "location")]
    assert_includes make.check(visit(CLOUD, "/shop/item", prefix: "/shop")).body, 'action="/shop/are-you-human/"'
    assert_equal 200, make.check(visit(CLOUD, "/shop/are-you-human", prefix: "/shop")).status
  end

  def test_a_page_of_your_own_and_a_nonce
    checker = make(provider: "hcaptcha", template: ->(page) { "<b>#{page.provider["css_class"]} #{page.why}</b>" })
    assert_equal "<b>h-captcha cloud</b>", checker.check(visit(CLOUD)).body
    request = Request.new("GET", "/", remote: CLOUD, nonce: -> { 'a"b' })
    assert_includes make(address_header: "").check(request).body, 'nonce="a&quot;b"'
  end

  def test_the_watcher
    checker = make
    refute_nil checker.check(visit(HOME, "/.env"))
    refute_nil checker.check(visit(HOME, "/"))
    who = checker.visitor(visit)
    assert_includes checker.watcher.kept_about(who).keys, "scraper_check:watched:#{HOME}"
    refute_includes checker.watcher.kept_about(who).to_s, ".env"
    passing(checker, HOME)
    assert_nil checker.check(visit(HOME, "/other"))
    checker.check(visit(HOME, "/.env"))
    assert_nil checker.check(visit(HOME, "/third"))
    checker.watcher.forget_about(who)
    assert_empty checker.watcher.kept_about(who)
    assert_nil make(not_hidden: ["/wp-login.php"]).check(visit(HOME, "/WP-login.php"))
  end

  def test_who_never_keeps_the_cookie
    clock = Clock.new
    checker = make(visitor_cookie: "visitor", clock: clock)
    6.times { assert_nil checker.check(visit(HOME, "/a")) }
    clock.now += 600
    refute_nil checker.check(visit(HOME, "/a"))
    clock.now += 86_400 * 31
    assert_nil checker.check(visit(HOME, "/b", headers: {"Cookie" => "visitor=1"}))
  end

  def test_files_and_only_watching
    checker = make(static_paths: ["/static/"])
    assert(Array.new(100) { |i| checker.check(visit(HOME, "/static/#{i}.js")) }.none?)
    assert_nil checker.check(visit)
    told = []
    assert_nil make(only_watch: true, on_asked: ->(_, why) { told << why }).check(visit(CLOUD))
    assert_equal ["cloud"], told
  end

  def test_forged_and_strange
    checker = make
    refute_nil checker.check(visit(CLOUD, headers: {"CF-Connecting-IP" => GOOGLE}))
    twice = Request.new("GET", "/", remote: "127.0.0.1", headers: [["X-Real-IP", GOOGLE], ["X-Real-IP", CLOUD]])
    assert_equal CLOUD, checker.visitor(twice).to_s
    refute_nil checker.check(visit(HOME, headers: {"User-Agent" => "Mozilla/5.0 Chrome/#{"9" * 6000}", "Sec-Fetch-Mode" => nil}))
    # Bytes that are no text, in every place, where a program would like them to be an error.
    refute_nil make(ask_names: ["Bötli"]).check(visit(CLOUD, "/\xff%ff%".b, headers: {"User-Agent" => "Mozilla/5.0 \xff".b, "Cookie" => "\xff=\xfe; a".b}))
    refute_nil checker.check(visit(HOME, "/a%0a/.env"))
    assert checker.https?(visit(https: false, headers: {"X-Forwarded-Proto" => "http, https"}))
    refute checker.https?(visit(https: false, remote: CLOUD, headers: {"X-Forwarded-Proto" => "https"}))
  end

  def test_what_breaks_stops_nobody
    broken = Object.new
    STORE_METHODS.each { |name| broken.define_singleton_method(name) { |*| raise IOError, "down" } }
    checker = make(store: broken)
    assert_nil checker.check(visit(CLOUD))
    assert_equal 303, passing(checker).status
    bad = ->(*) { raise "no" }
    assert_nil make(signed_in: bad).check(visit(CLOUD))
    assert_nil make(template: bad).check(visit(CLOUD))
    refute_nil make(on_asked: bad).check(visit(CLOUD))
    assert_equal 303, passing(make(on_passed: bad)).status
    assert_equal 303, make(template: bad).check(visit(CLOUD, HUMAN)).status
    [bad, ->(*) { {"success" => false, "error-codes" => ["invalid-input-secret"]} }, ->(*) { "what?" }].each do |ask|
      checker = make
      checker.ask_provider = ask
      assert_equal 303, passing(checker).status
      refute_includes checker.settings.logger.said.to_s, "secret-key"
    end
  end

  def test_bad_lists
    whole = File.binread(LISTS)
    Dir.mktmpdir do |folder|
      path = File.join(folder, "a.bin")
      ["", "ADDRLST1", whole[0..-2], "x" * 500, whole[0, 12] + ("[" * 200) + whole[212..]].each do |junk|
        File.binwrite(path, junk)
        assert_nil make(lists_file: path).check(visit(CLOUD))
      end
      File.binwrite(path, whole)
      checker = make(lists_file: path)
      refute_nil checker.check(visit(CLOUD))
      File.binwrite(path, whole[0..-10])
      checker.lists.look_again
      refute_nil checker.check(visit(CLOUD, "/2"))
      ListsFile.save(path, {"search" => Spans.of([GOOGLE])}, built: 5)
      checker.lists.look_again
      assert_nil checker.check(visit(CLOUD, "/3"))
      ranges, head = ListsFile.read(LISTS)
      again = ranges.each_with_object({}) { |(key, (a, b)), out| (out[key.split(".")[0]] ||= {})[key.split(".")[1].to_i] = a.zip(b) }
      ListsFile.save(path, again, head["sources"], built: head["built"])
      assert_equal ranges, ListsFile.read(path).first
    end
  end

  def test_mistakes_are_said_at_the_start
    [{site_keys: "x"}, {SITE_KEY: "x"}, {exempt_paths: "/a/"}, {exempt_paths: ["api"]}, {exempt_paths: [nil]}, {allow_ips: ["1.2.3"]}, {provider: "x"}, {lists_on: ["x"]},
     {lists_off: ["Googlebot"]}, {pages_a_minute: 0}, {address_header: "HTTP_X_REAL_IP"}, {store: Object.new}, {store: "x"}, {signed_in: 5}, {human_path: "/"},
     {enabled: nil}, {extra_lists: {"x" => {group: "home", url: "https://x.example"}}}].each do |wrong|
      assert_raises(SettingsError, wrong.inspect) { make(**wrong) }
    end
    make(extra_lists: {"Office" => {group: "vpn", url: "https://x.example"}}, lists_file: Pathname.new(LISTS))
    refute_includes make.settings.inspect + make.inspect, "secret-key"
  end

  def test_it_says_when_nobody_is_asked
    said = Quiet.new
    make(site_key: "", logger: said)
    make(address_header: "", logger: said).check(visit(headers: {"Host" => "shop.example"}))
    assert_match(/aren't both set.*address_header isn't set/m, said.said.join("\n"))
  end
end
