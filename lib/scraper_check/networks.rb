# frozen_string_literal: true

require "ipaddr"

module ScraperCheck
  # An internet address: 4 or 6, and its number.
  Address = Struct.new(:version, :number) do
    # The address, or nil. An IPv4 one dressed as IPv6 is undressed, and a zone (%eth0) is left out.
    def self.parse(text)
      plain = text.to_s.strip
      if (four = Address.four(plain))
        return new(4, four)
      end
      return nil unless plain.match?(/\A[0-9a-f:.]*:[0-9a-f:.]*(%[^\s\/]+)?\z/i)

      number = IPAddr.new(plain.split("%").first, Socket::AF_INET6).to_i
      number >> 32 == 0xffff ? new(4, number & 0xffffffff) : new(6, number)
    rescue IPAddr::Error
      nil
    end

    def self.four(text)
      return nil unless text.match?(/\A(\d{1,3}\.){3}\d{1,3}\z/) && !text.match?(/(\A|\.)0\d/)

      parts = text.split(".").map(&:to_i)
      parts.reduce { |a, b| (a << 8) + b } if parts.all? { |n| n < 256 }
    end

    def to_s = IPAddr.new(number, version == 4 ? Socket::AF_INET : Socket::AF_INET6).to_s

    # How an address is written down: itself, or for IPv6 its /64 (one home, or one server).
    def name = version == 4 ? to_s : "#{Address.new(6, number >> 64 << 64)}/64"
  end

  # Piles of networks, as sorted ranges of numbers: {4 => [[first, last], ...], 6 => [...]}
  module Spans
    module_function

    # Sorted, and with everything that overlaps or touches made one.
    def joined(rows)
      rows.sort.each_with_object([]) do |(first, last), out|
        if out.any? && first <= out[-1][1] + 1
          out[-1][1] = last if last > out[-1][1]
        else
          out << [first, last]
        end
      end
    end

    # Addresses and networks as joined ranges. What isn't one is left out. IPv6 is kept as the numbers of its /64 networks, unless `whole`.
    def of(networks, whole: false)
      found = {4 => [], 6 => []}
      networks.each do |text|
        version, first, last = network(text.to_s.strip)
        next unless version

        down = version == 6 && !whole ? 64 : 0
        found[version] << [first >> down, last >> down]
      end
      found.transform_values { |rows| joined(rows) }
    end

    def network(text)
      address, slash, size = text.partition("/")
      number = Address.four(address)
      version, bits = number ? [4, 32] : [6, 128]
      number ||= IPAddr.new(address, Socket::AF_INET6).to_i if address.match?(/\A[0-9a-f:.]*:[0-9a-f:.]*\z/i)
      return nil unless number && (slash.empty? || (size.match?(/\A\d{1,3}\z/) && size.to_i <= bits))

      rest = bits - (slash.empty? ? bits : size.to_i)
      [version, number >> rest << rest, number | ((1 << rest) - 1)]
    rescue IPAddr::Error
      nil
    end

    def within?(firsts, lasts, number)
      i = (firsts.bsearch_index { |first| first > number } || firsts.size) - 1
      i >= 0 && number <= lasts[i]
    end
  end

  # A fixed pile of networks.
  class Networks
    def initialize(networks, whole: false)
      @down = whole ? 0 : 64
      @sides = Spans.of(networks, whole: whole).transform_values { |rows| [rows.map(&:first), rows.map(&:last)] }
    end

    def include?(address)
      Spans.within?(*@sides[address.version], address.version == 6 ? address.number >> @down : address.number)
    end

    LOCAL = new(Data.load("networks")["local"], whole: true)
    NOT_LOCAL = new(Data.load("networks")["local_except"], whole: true)

    # This computer or a private network: the proxy beside the site, a health check, tests.
    def self.local?(address) = LOCAL.include?(address) && !NOT_LOCAL.include?(address)
  end
end
