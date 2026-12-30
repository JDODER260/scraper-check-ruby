# frozen_string_literal: true

require "rake/testtask"

Rake::TestTask.new { |t| t.libs = %w[lib test] and t.pattern = "test/*_test.rb" and t.warning = true }
task default: :test
