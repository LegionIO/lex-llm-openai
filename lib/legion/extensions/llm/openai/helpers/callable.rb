# frozen_string_literal: true

require 'legion/extensions/llm/routing/provider_outcome'
require 'legion/extensions/llm/openai/instance_discovery'
require 'legion/extensions/llm/openai/provider'
require 'legion/extensions/llm/openai/chatgpt/provider'

module Legion
  module Extensions
    module Llm
      module Openai
        module Helpers
          # Callable wrapper for an OpenAI provider instance. Implements the
          # fleet dispatch operations by delegating to the per-instance
          # Openai::Provider (errors propagate so normalize_dispatch_error can
          # classify them), plus the `disconnect` and `normalize_dispatch_error
          # (error:)` contracts required by Inventory::CallableHandle and
          # Routing::ProviderOutcome.
          #
          # Defined in its own file so the actor's runtime guard (the Every base
          # is absent in a standalone load) does not prevent specs from loading it.
          class Callable
            include Legion::Logging::Helper
            include Legion::Extensions::Llm::Fleet::CallableParams

            def initialize(instance_cfg:, provider: nil, **)
              normalized = Legion::Extensions::Llm::Openai::InstanceDiscovery.normalize_instance_config(instance_cfg)
              @instance_cfg = normalized.transform_values do |value|
                value.is_a?(String) ? value.dup.freeze : value
              end.freeze
              @provider_class = if @instance_cfg[:auth_mode] == :chatgpt
                                  Legion::Extensions::Llm::Openai::Chatgpt::Provider
                                else
                                  Legion::Extensions::Llm::Openai::Provider
                                end
              @injected_provider = provider
              @disconnected = false
            end

            def disconnected?
              @disconnected
            end

            def disconnect(**)
              @disconnected = true
              @provider&.disconnect
              log.debug { '[openai][callable] disconnected' }
            end

            def provider
              @provider ||= @injected_provider || @provider_class.new(@instance_cfg)
            end

            # -- Fleet dispatch operations ----------------------------------------
            # The fleet passes `model:` as the offering's raw model id (String).
            # B4: the callable hands it to the wire unchanged — no wrapping, no
            # default, no fallback. The 0.8.0 funnel renders `model:` verbatim
            # into the payload, so a wrapped value would corrupt the request.

            def chat(messages, model:, **rest)
              # Canonical boundary (N x N law): pipeline dispatch delivers
              # Canonical::Message objects only. Hash/legacy shapes are the
              # bypass class — reject loudly, never coerce.
              provider.enforce_canonical_messages!(messages)
              provider.chat(messages, model: model, **completion_kwargs(**rest))
            end

            def stream_chat(messages, model:, **rest, &)
              provider.enforce_canonical_messages!(messages)
              provider.stream_chat(messages, model: model, **completion_kwargs(**rest), &)
            end

            def embed(text:, model:, **rest)
              named, params = split_fleet_kwargs(options: rest, named_keys: %i[dimensions headers])
              provider.embed(text: text, model: model, params: params, **named)
            end

            def count_tokens(messages:, model:, **rest)
              provider.enforce_canonical_messages!(messages)
              _named, params = split_fleet_kwargs(options: rest)
              provider.count_tokens(messages: messages, model: model, params: params)
            end

            def image(prompt:, model:, **rest)
              provider.image(prompt: prompt, model: model, **rest)
            end

            def moderate(input:, model:, **rest)
              provider.moderate(input: input, model: model, **rest)
            end

            def normalize_dispatch_error(error:, **)
              unless error.is_a?(Legion::Extensions::Llm::Openai::Chatgpt::Error)
                return provider.normalize_dispatch_error(error: error)
              end

              if error.kind == :rate_limited && @instance_cfg[:auth_mode] == :chatgpt
                identity = Legion::JSON.dump([@instance_cfg.fetch(:account_id), @instance_cfg[:workspace_id]])
                quota_domain = Legion::Extensions::Llm::Routing::QuotaDomainKey.new(
                  provider_family: :openai, opaque_id: "chatgpt:#{::Digest::SHA256.hexdigest(identity)}"
                )
              end
              Legion::Extensions::Llm::Routing::ProviderOutcome.new(
                kind: error.kind, reason: error.message, retry_after: error.retry_after,
                quota_domain: quota_domain, metadata: error.metadata
              )
            end
          end
        end
      end
    end
  end
end
