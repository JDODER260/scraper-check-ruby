# frozen_string_literal: true

module ScraperCheck
  # Where things are counted and remembered: in this process's memory, or in Redis, shared by all of them.
  #
  # A store of your own is any object with these five. They may be called from many threads at once.
  #
  #   add(key, value, seconds)   only if the key isn't there; true if it was put there
  #   incr(key, seconds)         one more, and how many there are now; a new key starts at 1 and lives that long
  #   get(key)                   a String or nil
  #   set(key, value, seconds)
  #   delete(key)
  #
  # Keys and values are text. A store that raises stops nobody: the visitor is let through.
  STORE_METHODS = %i[add incr get set delete].freeze

  # In this process's memory. Every worker process counts for itself, so with three workers the limits are about three times as high, and a
  # restart forgets everything.
  #
  # It never holds more than `most` pages and page counts, and `most` watched addresses and people: apart, so that a flood of visitors can't push
  # the watched addresses out.
  class MemoryStore
    A_DAY = 24 * 60 * 60

    # Entries that live about as long as each other. The one unused for longest goes when it is full.
    class Shelf
      attr_reader :held

      def initialize(most)
        @most = most
        @held = {}
        @swept = 0.0
      end

      def get(key, now)
        found = @held.delete(key)
        return nil if found.nil? || found[1] <= now

        @held[key] = found # the last one again
      end

      def put(key, value, till, now)
        if now - @swept >= 60 || now < @swept
          @swept = now
          @held.delete_if { |_, (_, ends)| ends <= now }
        end
        @held.delete(key)
        @held[key] = [value, till]
        @held.shift while @held.size > @most
      end
    end

    def initialize(most: 100_000, clock: -> { Time.now.to_f })
      @clock = clock
      @lock = Mutex.new
      @short, @long = Shelf.new(most), Shelf.new(most)
    end

    def add(key, value, seconds)
      @lock.synchronize do
        now = @clock.call
        next false if find(key, now)

        put(key, value, seconds, now)
        true
      end
    end

    def incr(key, seconds)
      @lock.synchronize do
        now = @clock.call
        found = find(key, now)
        next found[0] = (found[0].to_i + 1).to_s if found

        put(key, "1", seconds, now)
        "1"
      end.to_i
    end

    def get(key) = @lock.synchronize { find(key, @clock.call)&.first&.dup }
    def set(key, value, seconds) = @lock.synchronize { put(key, value, seconds, @clock.call) }
    def delete(key) = @lock.synchronize { [@short, @long].each { |shelf| shelf.held.delete(key) } }
    def size = @short.held.size + @long.held.size

    private

    def find(key, now) = @short.get(key, now) || @long.get(key, now)

    def put(key, value, seconds, now)
      shelf, other = seconds < A_DAY ? [@short, @long] : [@long, @short]
      other.held.delete(key)
      shelf.put(key, value, now + seconds, now)
    end
  end

  # In Redis (or Valkey), with your own client of the gem "redis", or a ConnectionPool of them: RedisStore.new(Redis.new(url: "...", timeout: 1)).
  # Give the client short timeouts, because a visitor waits for it.
  class RedisStore
    def self.from_url(url)
      require "redis"
      new(Redis.new(url: url, timeout: 1))
    end

    def initialize(client)
      @client = client
    end

    def add(key, value, seconds) = on { |redis| redis.set(key, value, nx: true, ex: whole(seconds)) } ? true : false

    # Both in one go, so that a counter can never be left without an end.
    def incr(key, seconds)
      on do |redis|
        redis.multi do |together|
          together.set(key, 0, nx: true, ex: whole(seconds))
          together.incr(key)
        end
      end.last.to_i
    end

    def get(key) = on { |redis| redis.get(key) }
    def set(key, value, seconds) = on { |redis| redis.set(key, value, ex: whole(seconds)) }
    def delete(key) = on { |redis| redis.del(key) }

    private

    def on(&work) = @client.respond_to?(:with) ? @client.with(&work) : yield(@client)
    def whole(seconds) = [1, seconds.to_i].max
  end

  # The store failed a moment ago.
  class StoreDown < StandardError; end

  # A store that is left alone for a few seconds after it failed, so that visitors don't all wait for it in turn.
  class Guarded
    REST = 5

    def initialize(store, log)
      @store = store
      @log = log
      @until = nil
    end

    STORE_METHODS.each do |name|
      define_method(name) do |*given|
        raise StoreDown if @until && ScraperCheck.monotonic < @until

        begin
          @store.public_send(name, *given)
        rescue StandardError => e
          @until = ScraperCheck.monotonic + REST
          @log.error("scraper-check: the store failed (#{e.class}), so nobody is asked for a moment")
          raise StoreDown
        end
      end
    end
  end
end
