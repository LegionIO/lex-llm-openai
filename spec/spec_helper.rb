# frozen_string_literal: true

require 'bundler/setup'
require 'legion/logging'
require 'legion/extensions/llm'

Legion::Logging.setup(level: 'fatal', log_file: File::NULL, log_stdout: false, async: false)

# The discovery actor fails loud when the LegionIO actor runtime is missing;
# stub the runtime surface before the gem loads so the actor class loads.
require_relative 'support/actor_runtime_stubs'
require 'legion/extensions/llm/openai'

# Load the conformance kit from the installed lex-llm gem.
# Per B1b consumer pattern: spec/ ships in lex-llm but is NOT on load path.
begin
  require 'rspec'

  kit_path = File.join(
    Gem.loaded_specs['lex-llm'].full_gem_path,
    'spec/legion/extensions/llm/conformance'
  )
  # The kit's own *_spec.rb files are lex-llm's self-tests (they require
  # lex-llm's spec_helper and support files); consumers load the shared
  # example groups and fixtures only.
  Dir[File.join(kit_path, '**', '*.rb')].each do |f|
    next if f.end_with?('_spec.rb')

    require f
  end
  Legion::Logging.debug { "Conformance kit loaded from #{kit_path}" }
rescue Gem::LoadError, StandardError => e
  Legion::Logging.warn("[spec_helper] conformance kit not available: #{e.message}")
end
