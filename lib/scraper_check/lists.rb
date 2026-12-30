# frozen_string_literal: true

module ScraperCheck
  def self.monotonic = Process.clock_gettime(Process::CLOCK_MONOTONIC)

  # The address lists a running site goes by: read when first needed, and again when the file is newer.
  class Lists
    RECHECK = 600     # seconds between looks for a newer file
    RECHECK_NONE = 15 # the same while there is no file at all
    CLOUDFLARE = Networks.new(Data.load("networks")["cloudflare"]) # its edge, for when a file has none

    attr_reader :built

    def initialize(path, &when_looked)
      @path = path.to_s
      @when_looked = when_looked
      @lock = Mutex.new
      @ranges = {}
      @built = 0
      @looked = nil
    end

    # Look for a newer file at the next question. What there is stays in use until then.
    def look_again = @looked = nil

    def has?(group)
      ranges = now
      [4, 6].any? { |version| ranges["#{group}.#{version}"]&.first&.any? }
    end

    # Without lists Google's crawler can't be told from somebody using its name, so then nobody is asked.
    def ready? = has?("search")

    # Days since the lists in use were made, or nil without any.
    def age = ready? ? (Time.now.to_i - @built) / 86_400.0 : nil

    def inside?(group, address)
      ranges = now["#{group}.#{address.version}"]
      !ranges.nil? && Spans.within?(ranges[0], ranges[1], address.version == 6 ? address.number >> 64 : address.number)
    end

    def groups_of(address) = ListsFile::GROUPS.select { |group| inside?(group, address) }
    def cloudflare?(address) = CLOUDFLARE.include?(address) || inside?("cloudflare", address)

    # Outside home_countries. False too when it can't be told.
    def abroad?(address) = now["home.#{address.version}"]&.first&.any? && !inside?("home", address)

    private

    def due? = @looked.nil? || ScraperCheck.monotonic - @looked >= (@ranges.empty? ? RECHECK_NONE : RECHECK)

    def now
      looked = false
      if due?
        @lock.synchronize do
          if due?
            look
            @looked = ScraperCheck.monotonic
            looked = true
          end
        end
        @when_looked&.call if looked
      end
      @ranges
    end

    def look
      made = @path.empty? ? 0 : ListsFile.built(@path)
      @ranges, @built = ListsFile.read(@path).first, made if made != 0 && made != @built
    rescue SystemCallError, IOError, ListsFile::Bad
      nil # a bad new file: what we have is better
    end
  end
end
