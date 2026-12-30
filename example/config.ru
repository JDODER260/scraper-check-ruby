# frozen_string_literal: true

# A tiny site with the check around it: rackup example/config.ru, then open http://localhost:9292/
#
# The address lists are downloaded first, which takes a minute or two. The keys are Turnstile's own for testing: they always pass. There is no
# proxy here and you are on this computer, so you aren't asked. See the check itself at http://localhost:9292/are-you-human/
require "scraper_check"

use ScraperCheck::Middleware, site_key: "1x00000000000000000000AA", secret_key: "1x0000000000000000000000000000000AA",
                              lists_file: "addresses.bin", auto_update: true, contact: "help@example.com"
run ->(_env) { [200, {"content-type" => "text/plain"}, ["The page you came for."]] }
