# frozen_string_literal: true

require_relative "helper"

class StoreTest < Case
  include ScraperCheck

  def alike(store)
    assert_equal [true, false], [store.add("a", "1", 60), store.add("a", "2", 60)]
    assert_equal ["1", nil], [store.get("a"), store.get("none")]
    assert_equal [1, 2, 3], Array.new(3) { store.incr("n", 60) }
    store.set("a", "3", 60)
    store.delete("n")
    assert_equal ["3", nil], [store.get("a"), store.get("n")]
    Array.new(8) { Thread.new { 50.times { store.incr("many", 60) } } }.each(&:join)
    assert_equal "400", store.get("many")
  end

  def test_memory = alike(MemoryStore.new)

  # A real one: REDIS_URL=redis://localhost:6379/9 rake
  def test_redis
    skip "no REDIS_URL" unless ENV["REDIS_URL"]
    store = RedisStore.from_url(ENV["REDIS_URL"])
    %w[a n many].each { |key| store.delete(key) }
    alike(store)
    one, two = make(store: store), make(store: ENV["REDIS_URL"])
    refute_nil one.check(visit(HOME, "/.env"))
    refute_nil two.check(visit(HOME, "/"))
    one.watcher.forget_about(one.visitor(visit))
  end

  def test_memory_runs_out_and_stays_small
    clock = Clock.new
    store = MemoryStore.new(most: 100, clock: clock)
    store.set("watched", "1", 86_400 * 30)
    1000.times { |i| store.incr("k#{i}", 60) }
    assert_equal [101, "1", nil, "1"], [store.size, store.get("watched"), store.get("k1"), store.get("k999")]
    clock.now += 60
    assert_nil store.get("k999")
  end
end

class UpdatingTest < Case
  include ScraperCheck

  # Made-up downloads that are big enough to be believed.
  def files(**changed)
    lambda do |url|
      changed.each { |part, text| url.include?(part.to_s) and (text ? (return text) : raise(IOError, "down")) }
      return "16777216,1300000000,US\n" if url.include?("country-ipv4")
      return Array.new(10_500) { |i| ((0x2600 << 112) + (i << 66)).then { |a| "#{a},#{a + 5},US\n" } }.join if url.include?("country-ipv6")
      return Array.new(1100) { |i| (2_000_000_000 + (i * 600)).then { |a| "#{a},#{a + 255},1,Hetzner Online GmbH\n" } }.join if url.include?("asn-ipv4")

      url.include?("json") ? JSON.generate({prefixes: [{ipv4Prefix: "66.249.64.0/27"}], ipv6_prefixes: [], regions: []}) : ""
    end
  end

  def updated(**changed)
    Dir.mktmpdir do |folder|
      checker = make(lists_file: File.join(folder, "new", "a.bin"))
      checker.fetch = files(**changed)
      checker.update_lists
      assert checker.lists.ready?
      assert_nil checker.check(visit(GOOGLE))
    end
  end

  def test_good_and_refused
    updated
    updated(gptbot: nil)
    one = ->(network) { JSON.generate({prefixes: [{ipv4Prefix: network}]}) }
    [{googlebot: nil}, {"asn-ipv4": ""}, {"country-ipv4": "16777216,16777300,US\n"}, {gptbot: one["0.0.0.0/1"]}, {bingbot: one["5.0.0.0/7"]}].each do |changed|
      assert_raises(Updating::Refused, changed.keys.inspect) { updated(**changed) }
    end
  end

  def test_only_https
    %w[http://x.example/ ftp://x.example/ /etc/passwd].each { |url| assert_raises(ArgumentError) { Updating.fetch(url) } }
    assert_raises(ArgumentError) { Updating.onward("https://x.example/a", "http://x.example/") }
    assert_equal "https://x.example/b", Updating.onward("https://x.example/a", "/b")
    assert_includes Updating.fetch("file://#{__FILE__}"), "class UpdatingTest"
  end

  def test_by_itself_and_one_at_a_time
    Dir.mktmpdir do |folder|
      path = File.join(folder, "a.bin")
      checker = make(lists_file: path, auto_update: true)
      times, slow = Queue.new, files
      checker.fetch = ->(url) { times << url; slow.call(url) }
      checker.check(visit(CLOUD))
      200.times { File.exist?(path) && !File.exist?("#{path}.updating") ? break : sleep(0.05) }
      all = Array.new(times.size) { times.pop }
      assert_equal all.uniq, all
      checker.lists.look_again
      assert checker.lists.ready?
      assert_nil Updating.in_background(checker.settings, Quiet.new) { flunk "not old yet" }
    end
  end
end

class CliTest < Case
  def run_it(*args)
    code = nil
    out, err = capture_io { code = ScraperCheck::Cli.main(["--lists-file", LISTS, *args]) }
    [code, out + err]
  end

  def test_them
    ENV["SCRAPER_CHECK_SITE_KEY"], ENV["SCRAPER_CHECK_SECRET_KEY"] = "a", "b"
    assert_includes run_it("explain", CLOUD)[1], "yes: Rented server"
    assert_includes run_it("explain", GOOGLE)[1], "never: a search"
    assert_equal 1, run_it("explain", "junk")[0]
    assert_includes run_it("kept-about", HOME, "--delete")[1], "Nothing is kept"
    assert_equal 0, run_it("report", "--days", "2")[0]
    assert_equal 2, run_it("--config", "nothing.json", "report")[0]
    assert_equal 2, run_it("explain")[0]
    assert_equal 2, run_it("--what")[0]
  ensure
    ENV.delete("SCRAPER_CHECK_SITE_KEY")
    ENV.delete("SCRAPER_CHECK_SECRET_KEY")
  end
end
