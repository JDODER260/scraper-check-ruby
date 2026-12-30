# frozen_string_literal: true

module ScraperCheck
  # For any Rack site (Sinatra, Hanami, Roda...):
  #
  #   use ScraperCheck::Middleware, site_key: "...", secret_key: "...", lists_file: "..."
  #
  # Or with one you made yourself: use ScraperCheck::Middleware, checker
  class Middleware
    # `native` is what your callbacks get. Left out: a Rack::Request, or without the gem rack the env.
    def self.request_from(env, native: nil, nonce: "")
      headers = env.filter_map { |name, value| [name[5..].tr("_", "-"), value] if name.is_a?(String) && name.start_with?("HTTP_") }
      headers << ["content-type", env["CONTENT_TYPE"]]
      prefix = env["SCRIPT_NAME"].to_s.chomp("/")
      query = env["QUERY_STRING"].to_s
      path = Percent.encode("#{prefix}#{env["PATH_INFO"].to_s.empty? ? "/" : env["PATH_INFO"]}", /[^\x21-\x7e]/n) # most servers have it encoded already
      Request.new(env["REQUEST_METHOD"], query.empty? ? path : "#{path}?#{query}",
                  https: env["rack.url_scheme"] == "https", remote: env["REMOTE_ADDR"], headers: headers, prefix: prefix, nonce: nonce,
                  native: native || (defined?(Rack::Request) ? Rack::Request.new(env) : env)) { |most| body(env, most) }
    end

    # Somebody before us (Rack::MethodOverride, for one) may have read the form already. It can't be read twice.
    def self.body(env, most)
      read = env["rack.request.form_hash"]
      read ? URI.encode_www_form(read.select { |_, value| value.is_a?(String) }) : env["rack.input"]&.read(most)
    end

    attr_reader :checker

    def initialize(app, checker = nil, **settings)
      @app = app
      @checker = checker || Checker.new(**settings)
    end

    def call(env)
      answer = @checker.check(Middleware.request_from(env))
      answer ? [answer.status, answer.headers.to_h, [answer.body]] : @app.call(env)
    end
  end
end
