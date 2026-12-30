# frozen_string_literal: true

require "fileutils"

module ScraperCheck
  # The packed file the address lists are kept in. Every language's version reads and writes the same one.
  #
  # ADDRLST1, the length of the head (4 bytes, little-endian), the head (JSON), and then for each group in GROUPS, for IPv4 (4 bytes a number)
  # and for IPv6 (8 bytes: the /64), all first addresses and then all last ones.
  module ListsFile
    GROUPS = Data.load("networks")["groups"] # read by position: never in another order
    MAGIC = "ADDRLST1"
    BIGGEST_HEAD = 1024 * 1024
    CODES = {4 => ["L<*", 4], 6 => ["Q<*", 8]}.freeze

    class Bad < StandardError; end

    module_function

    # Writes {"cloud" => {4 => spans, 6 => spans}, ...}: beside the old file, then swapped in, so never half a file.
    def save(path, groups, sources = {}, built: Time.now)
      counts = {}
      body = []
      GROUPS.each do |group|
        CODES.each do |version, (code, _)|
          rows = groups.dig(group, version) || []
          counts["#{group}.#{version}"] = rows.size
          body << rows.map(&:first).pack(code) << rows.map(&:last).pack(code)
        end
      end
      head = JSON.generate({built: built.to_i, sources: sources, counts: counts}).b
      FileUtils.mkdir_p(File.dirname(path))
      part = "#{path}.#{Process.pid}-#{Thread.current.object_id}.part"
      begin
        File.binwrite(part, [MAGIC.b, [head.bytesize].pack("L<"), head, *body].join)
        File.rename(part, path)
      ensure
        FileUtils.rm_f(part)
      end
    end

    def head(file)
      raise Bad, "not an address list" unless file.read(8) == MAGIC.b

      size = file.read(4)&.unpack1("L<")
      raise Bad, "not an address list" if size.nil? || size > BIGGEST_HEAD

      found = JSON.parse(file.read(size).to_s.force_encoding("UTF-8"))
      raise Bad, "not an address list" unless found.is_a?(Hash) && found["built"].is_a?(Integer) && found["counts"].is_a?(Hash)

      found
    rescue JSON::ParserError, EncodingError
      raise Bad, "not an address list"
    end

    # When a file's lists were made; 0 if there is no good file there.
    def built(path)
      File.open(path, "rb") { |file| head(file)["built"] }
    rescue SystemCallError, IOError, Bad
      0
    end

    # The ranges, {"cloud.4" => [firsts, lasts], ...}, and the head. A short or odd file is Bad.
    def read(path)
      File.open(path, "rb") do |file|
        head = head(file)
        keys = GROUPS.product(CODES.to_a).map { |group, (version, (code, width))| ["#{group}.#{version}", code, width] }
        sizes = keys.to_h { |key, _, _| [key, head["counts"].fetch(key, 0)] }
        raise Bad, "odd counts" unless sizes.values.all? { |n| n.is_a?(Integer) && n >= 0 }
        # Before anything is read: a wrong count must not ask for gigabytes. More than that is a newer version's group.
        raise Bad, "half a file" if file.size - file.pos < keys.sum { |key, _, width| 2 * sizes[key] * width }

        ranges = keys.to_h do |key, code, width|
          [key, Array.new(2) { file.read(sizes[key] * width).to_s.unpack(code).freeze }]
        end
        raise Bad, "half a file" if keys.any? { |key, _, _| ranges[key].any? { |side| side.size != sizes[key] } }

        [ranges, head]
      end
    end
  end
end
