# frozen_string_literal: true

module ScraperCheck
  # Letting the check's box through a site's Content-Security-Policy, on the check page only.
  module Csp
    module_function

    def read(policy)
      policy.split(";").each_with_object({}) do |part, out|
        name, *values = part.split
        out[name.downcase] ||= values if name
      end
    end

    # The same policy, with the provider's scripts and frames let in.
    #
    # A policy without script-src (or frame-src) goes by a broader one, so that is copied first: a script-src with nothing but the provider in it
    # would shut the site's own scripts out.
    def with_check(policy, provider = "turnstile")
      hosts = Data.load("providers")[provider]["hosts"]
      let_in = ->(values) { (values - ["'none'"]) | hosts }
      changed = policy.dup
      {"script-src" => %w[default-src], "frame-src" => %w[child-src default-src]}.each do |name, broader|
        found = [name, *broader].find { |n| policy.key?(n) }
        changed[name] = let_in.call(policy[found]) if found # else nothing is shut out, so there is nothing to let in
      end
      changed["script-src-elem"] = let_in.call(policy["script-src-elem"]) if policy.key?("script-src-elem")
      changed
    end

    # The same for a header as it is sent. It may hold several policies, with commas between them.
    def header_with_check(value, provider = "turnstile")
      value.split(",").reject { |one| one.strip.empty? }
           .map { |one| with_check(read(one), provider).map { |name, values| [name, *values].join(" ") }.join("; ") }.join(", ")
    end
  end
end
