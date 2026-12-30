# frozen_string_literal: true

module ScraperCheck
  # Percent signs in addresses and forms.
  module Percent
    module_function

    def decode(text) = text.b.gsub(/%(\h\h)/) { $1.hex.chr }.force_encoding("UTF-8").scrub
    def encode(text, but_not) = text.b.gsub(but_not) { |byte| format("%%%02X", byte.ord) }.force_encoding("UTF-8")

    # {"next" => "/a"} out of "next=/a&...". The first one of each name, and nothing out of a form with very many.
    def form(text)
      pieces = text.split("&")
      return {} if pieces.size > 50

      pieces.reverse.to_h { |piece| piece.split("=", 2).then { |name, value| [name, value].map { |part| decode(part.to_s.tr("+", " ")) } } }
            .reject { |_, value| value.empty? }
    end
  end

  # One visit. No framework is known here.
  #
  #   target      the path and query, percent-encoded as they were sent
  #   remote      the address of the connection, "" for a socket file
  #   headers     {"Accept-Language" => "..."}, or a list of pairs if some were sent twice
  #   prefix      where the app is mounted ("/shop"), already part of the target
  #   route       the framework's pattern for this page ("/item/:id"), if it is known. Never the page's own address
  #   native      the framework's own request, for your callbacks
  #   nonce       for a Content-Security-Policy that goes by them: text, or something that gives it when called
  #   a block     gives at most that many bytes (or one more) of the form
  class Request
    attr_reader :method, :target, :https, :remote, :headers, :prefix, :route, :native, :cookies, :path, :query

    def initialize(method, target, https: false, remote: "", headers: {}, prefix: "", route: nil, native: nil, nonce: "", &body)
      @method = method
      @target = text(target)
      @https, @remote, @prefix, @route, @native, @nonce, @body = https, remote.to_s, prefix, route, native, nonce, body
      @headers = joined(headers)
      @cookies = read_cookies(@headers.fetch("cookie", ""))
      raw, _, @query = @target.partition("?")
      @path = Percent.decode(raw)
    end

    def agent = @headers.fetch("user-agent", "")
    def nonce = (@nonce.respond_to?(:call) ? @nonce.call : @nonce).to_s
    def body(most) = text(@body&.call(most))

    private

    # Servers give bytes. A strange one in them must not be an error later on.
    def text(said) = String.new(said.to_s, encoding: "UTF-8").scrub

    # By name in small letters. One that was sent twice is one with a comma, as servers have it.
    def joined(headers)
      headers.each_with_object({}) do |(name, value), out|
        key, value = name.to_s.downcase, text(value)
        out[key] = out.key?(key) ? out[key] + (key == "cookie" ? "; " : ", ") + value : value
      end
    end

    # Read one by one, so that an odd cookie of somebody else's doesn't hide the others.
    def read_cookies(text)
      text.split(";").each_with_object({}) do |piece, out|
        name, equals, value = piece.partition("=")
        out[name.strip] ||= value.strip.gsub(/\A"+|"+\z/, "") unless equals.empty?
      end
    end
  end

  # What to send instead of the page. `asking` is true when it is the check itself.
  Answer = Struct.new(:status, :headers, :body, :asking)
end
