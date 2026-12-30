# frozen_string_literal: true

require "openssl"
require "securerandom"

module ScraperCheck
  # Remembering who passed: a signed cookie. v1.<id>.<until>.<signature>, the same in every language's version.
  module Passes
    COOKIE = "scraper_check_pass"

    module_function

    def signature(secret, text)
      key = OpenSSL::Digest.digest("SHA256", "scraper-check pass v1:#{secret}")
      OpenSSL::HMAC.hexdigest("SHA256", key, text)
    end

    def make(secret, till)
      text = "v1.#{SecureRandom.hex(8)}.#{till.to_i}"
      "#{text}.#{signature(secret, text)}"
    end

    # What tells this pass from others, or nil for one that is no good or has run out.
    def read(secret, cookie, now)
      found = cookie.match(/\A(v1\.([0-9a-f]{16})\.([0-9]{1,12}))\.([0-9a-f]{64})\z/)
      return nil if found.nil? || secret.empty?

      found[2] if OpenSSL.fixed_length_secure_compare(signature(secret, found[1]), found[4]) && now < found[3].to_i
    end

    def header(value, seconds, https)
      "#{COOKIE}=#{value}; Path=/; Max-Age=#{seconds.to_i}; HttpOnly; SameSite=Lax#{"; Secure" if https}"
    end
  end
end
