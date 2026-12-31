# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

module OpenTelemetry
  module Instrumentation
    module Rack
      module Util
        # Normalizes HTTP request methods according to the HTTP semantic conventions.
        # @api private
        module HTTPMethod
          KNOWN_METHODS = %w[CONNECT DELETE GET HEAD OPTIONS PATCH POST PUT TRACE].to_h { |method| [method, method] }.freeze
          OLD_SPAN_NAMES = KNOWN_METHODS.to_h { |method, _| [method, "HTTP #{method}"] }.freeze
          OTHER_METHOD = '_OTHER'
          UNKNOWN_SPAN_NAME = 'HTTP'

          private_constant :KNOWN_METHODS, :OLD_SPAN_NAMES

          module_function

          # Returns a well-known method as-is, or `_OTHER` for unknown methods.
          # @param method [String] the request method
          # @return [String]
          def normalize(method)
            KNOWN_METHODS[method] || OTHER_METHOD
          end

          # Returns the stable HTTP span name for the request method.
          # @param method [String] the request method
          # @return [String]
          def span_name(method)
            KNOWN_METHODS[method] || UNKNOWN_SPAN_NAME
          end

          # Returns the old semconv HTTP span name for the request method.
          # @param method [String] the request method
          # @return [String]
          def old_span_name(method)
            OLD_SPAN_NAMES[method] || UNKNOWN_SPAN_NAME
          end
        end
      end
    end
  end
end
