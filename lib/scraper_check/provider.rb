# frozen_string_literal: true

require "net/http"

module ScraperCheck
  # Asking the check's provider whether it was passed.
  module Provider
    TIMEOUT = 5

    module_function

    # script, css_class, field, verify_url and hosts of the provider in the settings.
    def about(settings) = Data.load("providers")[settings.provider]

    def ask(url, fields)
      uri = URI(url)
      Net::HTTP.start(uri.host, uri.port, use_ssl: true, open_timeout: TIMEOUT, read_timeout: TIMEOUT) do |wire|
        JSON.parse(wire.post(uri.request_uri, URI.encode_www_form(fields), "Content-Type" => "application/x-www-form-urlencoded").body)
      end
    end

    # True if the provider says so, or can't be asked: a person must always be able to go on.
    #
    # The visitor's address isn't sent along. None of them needs it.
    def verify(settings, token, log, ask)
      return false if token.empty? || token.size > 8192

      begin
        answer = ask.call(about(settings)["verify_url"], {"secret" => settings.secret_key, "response" => token})
        passed, errors = answer.fetch("success") == true, Array(answer["error-codes"])
      rescue StandardError => e # down, slow, or an answer that makes no sense
        log.warn("scraper-check: #{settings.provider} could not check a visitor (#{e.class}); letting them through")
        return true
      end
      if !passed && errors.any? { |code| code.to_s.include?("secret") }
        log.error("scraper-check: secret_key is wrong, so everybody who answers the check gets through")
        return true
      end
      passed
    end
  end
end
