# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

require 'simplecov'
require 'bundler/setup'
Bundler.require(:default, :development, :test)

require 'minitest/autorun'
require 'rspec/mocks/minitest_integration'
require 'webmock/minitest'

# global opentelemetry-sdk setup:
EXPORTER = OpenTelemetry::SDK::Trace::Export::InMemorySpanExporter.new
span_processor = OpenTelemetry::SDK::Trace::Export::SimpleSpanProcessor.new(EXPORTER)

OpenTelemetry::SDK.configure do |c|
  c.error_handler = ->(exception:, message:) { raise(exception || message) }
  c.logger = Logger.new($stderr, level: ENV.fetch('OTEL_LOG_LEVEL', 'fatal').to_sym)
  c.add_span_processor span_processor
end

# global opentelemetry-metrics-sdk setup, only in the metrics Appraisal:
if defined?(OpenTelemetry::SDK::Metrics)
  # Delta temporality allows each test to see only the metrics it recorded
  ENV['OTEL_EXPORTER_OTLP_METRICS_TEMPORALITY_PREFERENCE'] ||= 'delta'

  METRIC_EXPORTER = OpenTelemetry::SDK::Metrics::Export::InMemoryMetricPullExporter.new
  OpenTelemetry.meter_provider.add_metric_reader(METRIC_EXPORTER)
end

def with_sampler(sampler)
  previous_sampler = OpenTelemetry.tracer_provider.sampler
  OpenTelemetry.tracer_provider.sampler = sampler
  yield
ensure
  OpenTelemetry.tracer_provider.sampler = previous_sampler
end

# Excon 1.4.0+ requires resolver_factory parameter
# TODO: Remove when minimum supported Excon version is >= 1.4.0
def excon_socket_options(hostname:, port:)
  options = { hostname: hostname, port: port }
  options[:resolver_factory] = Excon::ResolverFactory if defined?(Excon::ResolverFactory)

  options
end
