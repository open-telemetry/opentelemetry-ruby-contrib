# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

module OpenTelemetry
  module Instrumentation
    module Excon
      module Middlewares
        module Stable
          # Excon middleware for instrumentation
          class TracerMiddleware < ::Excon::Middleware::Base
            # Constant for the HTTP status range. Deprecated. Use HttpHelper::HTTP_STATUS_SUCCESS_RANGE
            HTTP_STATUS_SUCCESS_RANGE = (100..399)

            def request_call(datum)
              return @stack.request_call(datum) if untraced?(datum)

              span_data = HttpHelper.span_attrs_for_stable(datum[:method])

              attributes = { 'url.scheme' => datum[:scheme],
                             'url.path' => datum[:path],
                             'url.full' => OpenTelemetry::Common::Utilities.cleanse_url(::Excon::Utils.request_uri(datum)),
                             'server.address' => datum[:hostname],
                             'server.port' => datum[:port] }
              query = ::Excon::Utils.query_string(datum).delete_prefix('?')
              attributes['url.query'] = query unless query.empty?
              peer_service = Excon::Instrumentation.instance.config[:peer_service]
              attributes[OpenTelemetry::SemanticConventions::Trace::PEER_SERVICE] = peer_service if peer_service
              attributes.merge!(span_data.attributes)
              span = tracer.start_span(span_data.span_name, attributes: attributes, kind: :client)
              ctx = OpenTelemetry::Trace.context_with_span(span)
              datum[:otel_span] = span
              datum[:otel_token] = OpenTelemetry::Context.attach(ctx)
              datum[:otel_start_time] = Process.clock_gettime(Process::CLOCK_MONOTONIC)
              OpenTelemetry.propagation.inject(datum[:headers])
              @stack.request_call(datum)
            end

            def response_call(datum)
              @stack.response_call(datum).tap do |d|
                handle_response(d)
              end
            end

            def error_call(datum)
              handle_response(datum)
              @stack.error_call(datum)
            end

            # Returns a copy of the default stack with the trace middleware injected
            def self.around_default_stack
              ::Excon.defaults[:middlewares].dup.tap do |default_stack|
                # If the default stack contains a version of the trace middleware already...
                existing_trace_middleware = default_stack.find { |m| m <= TracerMiddleware }
                default_stack.delete(existing_trace_middleware) if existing_trace_middleware
                # Inject after the ResponseParser middleware
                response_middleware_index = default_stack.index(::Excon::Middleware::ResponseParser).to_i
                default_stack.insert(response_middleware_index + 1, self)
              end
            end

            private

            def handle_response(datum)
              span = datum.delete(:otel_span)
              token = datum.delete(:otel_token)
              start_time = datum.delete(:otel_start_time)
              OpenTelemetry::Context.detach(token) if token
              # The metric is recorded whether or not the span is sampled
              record_duration_metric(start_time, datum) if start_time
              return unless span&.recording?

              if datum.key?(:response)
                response = datum[:response]
                span.set_attribute('http.response.status_code', response[:status])
                span.status = OpenTelemetry::Trace::Status.error unless HttpHelper::HTTP_STATUS_SUCCESS_RANGE.cover?(response[:status].to_i)
              end

              if datum.key?(:error)
                span.status = OpenTelemetry::Trace::Status.error('Request has failed')
                span.record_exception(datum[:error])
              end

              span.finish
            rescue StandardError => e
              OpenTelemetry.handle_error(e)
            end

            def record_duration_metric(start_time, datum)
              duration = Process.clock_gettime(Process::CLOCK_MONOTONIC) - start_time
              histogram = client_request_duration_histogram
              return unless histogram

              error_type = datum[:error].class.name if datum.key?(:error)
              histogram.record(duration, attributes: HttpHelper.metric_attrs(datum[:method], datum[:hostname], datum[:port], datum[:response], error_type))
            end

            def tracer
              Excon::Instrumentation.instance.tracer
            end

            def client_request_duration_histogram
              Excon::Instrumentation.instance.client_request_duration_histogram
            end

            def untraced?(datum)
              datum.key?(:otel_span) || Excon::Instrumentation.instance.untraced?(datum[:host])
            end
          end
        end
      end
    end
  end
end
