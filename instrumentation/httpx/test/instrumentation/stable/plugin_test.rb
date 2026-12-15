# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'

require_relative '../../../lib/opentelemetry/instrumentation/httpx'
require_relative '../../../lib/opentelemetry/instrumentation/httpx/stable/plugin'

describe OpenTelemetry::Instrumentation::HTTPX::Stable::Plugin do
  let(:instrumentation) { OpenTelemetry::Instrumentation::HTTPX::Instrumentation.instance }
  let(:exporter) { EXPORTER }
  let(:span) { exporter.finished_spans.first }

  before do
    skip unless ENV['BUNDLE_GEMFILE'].include?('stable')

    exporter.reset
    stub_request(:get, 'http://example.com/success').to_return(status: 200)
    stub_request(:get, 'http://example.com/failure').to_return(status: 500)
    stub_request(:get, 'http://example.com/timeout').to_timeout
  end

  # Force re-install of instrumentation
  after { instrumentation.instance_variable_set(:@installed, false) }

  describe 'tracing' do
    before do
      instrumentation.install
    end

    it 'before request' do
      _(exporter.finished_spans.size).must_equal 0
    end

    it 'after request with non-standard HTTP method' do
      stub_request(:purge, 'http://example.com/cache').to_return(status: 200)
      HTTPX.request('PURGE', 'http://example.com/cache')

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'HTTP'
      _(span.attributes['http.request.method']).must_equal '_OTHER'
      _(span.attributes['http.request.method_original']).must_equal 'PURGE'
      _(span.attributes['http.response.status_code']).must_equal 200
      _(span.attributes['url.scheme']).must_equal 'http'
      _(span.attributes['server.address']).must_equal 'example.com'
      _(span.attributes['url.path']).must_equal '/cache'
      assert_requested(
        :purge,
        'http://example.com/cache',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end

    it 'after request with success code' do
      HTTPX.get('http://example.com/success')

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'GET'
      _(span.attributes['http.request.method']).must_equal 'GET'
      _(span.attributes['http.response.status_code']).must_equal 200
      _(span.attributes['url.scheme']).must_equal 'http'
      _(span.attributes['server.address']).must_equal 'example.com'
      _(span.attributes['url.path']).must_equal '/success'
      assert_requested(
        :get,
        'http://example.com/success',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end

    it 'after request with failure code' do
      HTTPX.get('http://example.com/failure')

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'GET'
      _(span.attributes['http.request.method']).must_equal 'GET'
      _(span.attributes['http.response.status_code']).must_equal 500
      _(span.attributes['url.scheme']).must_equal 'http'
      _(span.attributes['server.address']).must_equal 'example.com'
      _(span.attributes['url.path']).must_equal '/failure'
      assert_requested(
        :get,
        'http://example.com/failure',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end

    it 'after request timeout' do
      response = HTTPX.get('http://example.com/timeout')
      assert_kind_of(HTTPX::ErrorResponse, response)
      assert_kind_of(HTTPX::TimeoutError, response.error)

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'GET'
      _(span.attributes['http.request.method']).must_equal 'GET'
      _(span.attributes['url.scheme']).must_equal 'http'
      _(span.attributes['server.address']).must_equal 'example.com'
      _(span.attributes['url.path']).must_equal '/timeout'
      _(span.status.code).must_equal(
        OpenTelemetry::Trace::Status::ERROR
      )
      _(span.status.description).must_match(
        /\ATimed out/
      )
      assert_requested(
        :get,
        'http://example.com/timeout',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end

    it 'merges HTTP client context' do
      client_context_attrs = {
        'test.attribute' => 'test.value', 'http.request.method' => 'OVERRIDE'
      }

      OpenTelemetry::Common::HTTP::ClientContext.with_attributes(client_context_attrs) do
        HTTPX.get('http://example.com/success')
      end

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'GET'
      _(span.attributes['http.request.method']).must_equal 'OVERRIDE'
      _(span.attributes['http.response.status_code']).must_equal 200
      _(span.attributes['url.scheme']).must_equal 'http'
      _(span.attributes['server.address']).must_equal 'example.com'
      _(span.attributes['url.path']).must_equal '/success'
      _(span.attributes['test.attribute']).must_equal 'test.value'
      assert_requested(
        :get,
        'http://example.com/success',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end

    it 'accepts peer service name from config' do
      instrumentation.instance_variable_set(:@installed, false)
      instrumentation.install(peer_service: 'example:httpx')

      HTTPX.get('http://example.com/success')

      _(span.attributes['peer.service']).must_equal 'example:httpx'
    end

    it 'prioritizes context attributes over config for peer service name' do
      instrumentation.instance_variable_set(:@installed, false)
      instrumentation.install(peer_service: 'example:static')

      client_context_attrs = { 'peer.service' => 'example:custom' }
      OpenTelemetry::Common::HTTP::ClientContext.with_attributes(client_context_attrs) do
        HTTPX.get('http://example.com/success')
      end

      _(span.attributes['peer.service']).must_equal 'example:custom'
    end

    it 'sets url.query attribute when query params present' do
      stub_request(:get, 'http://example.com/search?q=foo').to_return(status: 200)
      HTTPX.get('http://example.com/search?q=foo')

      _(exporter.finished_spans.size).must_equal 1
      _(span.attributes['url.query']).must_equal 'q=foo'
      _(span.attributes['url.path']).must_equal '/search'
    end

    it 'sets server.port attribute' do
      HTTPX.get('http://example.com/success')

      _(exporter.finished_spans.size).must_equal 1
      _(span.attributes['server.port']).must_equal 80
    end
  end

  describe 'http.client.request.duration' do
    before { instrumentation.install }
    describe 'without metrics SDK installed' do
      before { skip if defined?(OpenTelemetry::SDK::Metrics) }

      it 'completes the request and records the span without recording metrics' do
        HTTPX.get('http://example.com/success')

        _(instrumentation.client_request_duration_histogram.enabled?).must_equal false
        _(exporter.finished_spans.size).must_equal 1
        _(span.attributes['http.response.status_code']).must_equal 200
      end
    end

    describe 'with metrics SDK installed' do
      let(:metric_exporter) { METRIC_EXPORTER }

      before do
        skip unless defined?(OpenTelemetry::SDK::Metrics)

        metric_exporter.pull
        metric_exporter.reset
      end

      def duration_metric
        metric_exporter.pull
        metric_exporter.metric_snapshots.find { |m| m.name == 'http.client.request.duration' }
      end

      def duration_data_points
        duration_metric&.data_points || []
      end

      it 'records a successful request' do
        HTTPX.get('http://example.com/success')

        metric = duration_metric
        _(metric.unit).must_equal 's'
        _(metric.description).must_equal 'Duration of HTTP client requests.'
        _(metric.instrument_kind).must_equal :histogram
        _(metric.data_points.size).must_equal 1

        data_point = metric.data_points.first
        _(data_point.count).must_equal 1
      end

      it 'records the attributes of a successful request' do
        HTTPX.get('http://example.com/success')

        data_point = duration_metric.data_points.first
        expected = {
          'http.request.method' => 'GET',
          'server.address' => 'example.com',
          'server.port' => 80,
          'http.response.status_code' => 200
        }
        _(data_point.attributes).must_equal(expected)
      end

      it 'records a duration close to the span duration' do
        HTTPX.get('http://example.com/success')

        span_duration = (span.end_timestamp - span.start_timestamp) / 1_000_000_000.0
        data_point = duration_data_points.first
        _(data_point.sum).must_be :>, 0
        _(data_point.sum).must_be_close_to span_duration, 0.01
      end

      it 'records error.type for an error status code' do
        HTTPX.get('http://example.com/failure')

        data_point = duration_data_points.first
        expected = {
          'http.request.method' => 'GET',
          'server.address' => 'example.com',
          'server.port' => 80,
          'http.response.status_code' => 500,
          'error.type' => '500'
        }
        _(data_point.attributes).must_equal(expected)
      end

      it 'records error.type for an exception' do
        HTTPX.get('http://example.com/timeout')

        attributes = duration_data_points.first.attributes.dup
        # HTTPX reports a stubbed timeout as TimeoutError (1.7) or RequestTimeoutError (1.9)
        _(%w[HTTPX::TimeoutError HTTPX::RequestTimeoutError]).must_include attributes.delete('error.type')
        expected = {
          'http.request.method' => 'GET',
          'server.address' => 'example.com',
          'server.port' => 80
        }
        _(attributes).must_equal(expected)
      end

      it 'records _OTHER for an unknown http method' do
        stub_request(:purge, 'http://example.com/cache').to_return(status: 200)
        HTTPX.request('PURGE', 'http://example.com/cache')

        expected = {
          'http.request.method' => '_OTHER',
          'server.address' => 'example.com',
          'server.port' => 80,
          'http.response.status_code' => 200
        }
        _(duration_data_points.first.attributes).must_equal(expected)
      end

      it 'does not record span-only or client context attributes' do
        client_context_attrs = {
          'test.attribute' => 'test.value', 'http.request.method' => 'OVERRIDE'
        }

        OpenTelemetry::Common::HTTP::ClientContext.with_attributes(client_context_attrs) do
          HTTPX.get('http://example.com/success')
        end

        data_point = duration_metric.data_points.first
        expected = {
          'http.request.method' => 'GET',
          'server.address' => 'example.com',
          'server.port' => 80,
          'http.response.status_code' => 200
        }
        _(data_point.attributes).must_equal(expected)
      end
    end
  end
end
