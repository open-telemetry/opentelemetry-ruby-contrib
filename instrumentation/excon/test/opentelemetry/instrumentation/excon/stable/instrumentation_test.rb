# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'

require_relative '../../../../../lib/opentelemetry/instrumentation/excon'
require_relative '../../../../../lib/opentelemetry/instrumentation/excon/middlewares/stable/tracer_middleware'
require_relative '../../../../../lib/opentelemetry/instrumentation/excon/patches/stable/socket'

describe OpenTelemetry::Instrumentation::Excon::Instrumentation do
  let(:instrumentation) { OpenTelemetry::Instrumentation::Excon::Instrumentation.instance }
  let(:exporter) { EXPORTER }
  let(:span) { exporter.finished_spans.first }

  before do
    skip unless ENV['BUNDLE_GEMFILE'].include?('stable')

    exporter.reset
    stub_request(:get, 'http://example.com/success').to_return(status: 200)
    stub_request(:get, 'http://example.com/success?hello=there').to_return(status: 200)
    stub_request(:get, 'http://example.com/failure').to_return(status: 500)
    stub_request(:get, 'http://example.com/timeout').to_timeout
    stub_request(:get, 'http://example.com/users/123').to_return(status: 200)

    # this is currently a noop but this will future proof the test
    @orig_propagation = OpenTelemetry.propagation
    propagator = OpenTelemetry::Trace::Propagation::TraceContext.text_map_propagator
    OpenTelemetry.propagation = propagator
  end

  after do
    # Force re-install of instrumentation
    instrumentation.instance_variable_set(:@installed, false)

    OpenTelemetry.propagation = @orig_propagation
  end

  describe 'tracing' do
    before do
      instrumentation.install
    end

    it 'before request' do
      _(exporter.finished_spans).must_be_empty
    end

    it 'after request with success code' do
      Excon.get('http://example.com/success')

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'GET'
      _(span.attributes['http.request.method']).must_equal 'GET'
      _(span.attributes['url.scheme']).must_equal 'http'
      _(span.attributes['http.response.status_code']).must_equal 200
      _(span.attributes['url.path']).must_equal '/success'
      _(span.attributes['url.query']).must_be_nil
      _(span.attributes['url.full']).must_equal 'http://example.com/success'
      assert_requested(
        :get,
        'http://example.com/success',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end

    specify 'after request with capital-letters HTTP method' do
      Excon.new('http://example.com/success').request(method: 'GET')

      _(span.attributes['http.request.method']).must_equal 'GET'
    end

    it 'handles unknown HTTP method' do
      stub_request(:purge, 'http://example.com/purge').to_return(status: 200)

      Excon.new('http://example.com/purge').request(method: 'PURGE')

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'HTTP'
      _(span.attributes['http.request.method']).must_equal '_OTHER'
      _(span.attributes['http.request.method_original']).must_equal 'PURGE'
      _(span.attributes['url.scheme']).must_equal 'http'
      _(span.attributes['http.response.status_code']).must_equal 200
      _(span.attributes['url.path']).must_equal '/purge'
      _(span.attributes['url.full']).must_equal 'http://example.com/purge'
      assert_requested(
        :purge,
        'http://example.com/purge',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end

    it 'after request with failure code' do
      Excon.get('http://example.com/failure')

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'GET'
      _(span.attributes['http.request.method']).must_equal 'GET'
      _(span.attributes['url.scheme']).must_equal 'http'
      _(span.attributes['http.response.status_code']).must_equal 500
      _(span.attributes['url.path']).must_equal '/failure'
      _(span.attributes['url.full']).must_equal 'http://example.com/failure'
      _(span.attributes['url.query']).must_be_nil
      assert_requested(
        :get,
        'http://example.com/failure',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end

    it 'after request timeout' do
      expect do
        Excon.get('http://example.com/timeout')
      end.must_raise Excon::Error::Timeout

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'GET'
      _(span.attributes['http.request.method']).must_equal 'GET'
      _(span.attributes['url.scheme']).must_equal 'http'
      _(span.attributes['url.path']).must_equal '/timeout'
      _(span.attributes['url.full']).must_equal 'http://example.com/timeout'
      _(span.attributes['url.query']).must_be_nil
      _(span.status.code).must_equal(
        OpenTelemetry::Trace::Status::ERROR
      )
      _(span.status.description).must_equal('Request has failed')
      assert_requested(
        :get,
        'http://example.com/timeout',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )

      exception_event = span.events.first
      _(exception_event.attributes['exception.type']).must_equal('Excon::Error::Timeout')
      _(exception_event.attributes['exception.message']).must_equal('Excon::Error::Timeout')
    end

    it 'merges HTTP client context' do
      client_context_attrs = {
        'test.attribute' => 'test.value', 'http.request.method' => 'OVERRIDE'
      }
      OpenTelemetry::Common::HTTP::ClientContext.with_attributes(client_context_attrs) do
        Excon.get('http://example.com/success')
      end

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'GET'
      _(span.attributes['http.request.method']).must_equal 'OVERRIDE'
      _(span.attributes['url.scheme']).must_equal 'http'
      _(span.attributes['http.response.status_code']).must_equal 200
      _(span.attributes['url.path']).must_equal '/success'
      _(span.attributes['url.full']).must_equal 'http://example.com/success'
      _(span.attributes['url.query']).must_be_nil
      _(span.attributes['test.attribute']).must_equal 'test.value'
      assert_requested(
        :get,
        'http://example.com/success',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end

    it 'records url query' do
      Excon.get('http://example.com/success?hello=there')

      _(exporter.finished_spans.size).must_equal 1
      _(span.attributes['url.query']).must_equal 'hello=there'
      assert_requested(
        :get,
        'http://example.com/success?hello=there',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end

    it 'records url query passed as a hash' do
      Excon.get('http://example.com/success', query: { 'hello' => 'there' })

      _(exporter.finished_spans.size).must_equal 1
      _(span.attributes['url.query']).must_equal 'hello=there'
      assert_requested(:get, 'http://example.com/success?hello=there')
    end

    it 'omits url query when passed an empty hash' do
      Excon.get('http://example.com/success', query: {})

      _(exporter.finished_spans.size).must_equal 1
      _(span.attributes).wont_include('url.query')
      assert_requested(:get, 'http://example.com/success')
    end

    it 'accepts peer service name from config' do
      instrumentation.instance_variable_set(:@installed, false)
      instrumentation.install(peer_service: 'example:faraday')

      Excon.get('http://example.com/success')

      _(span.attributes['peer.service']).must_equal 'example:faraday'
    end

    it 'prioritizes context attributes over config for peer service name' do
      instrumentation.instance_variable_set(:@installed, false)
      instrumentation.install(peer_service: 'example:faraday')

      client_context_attrs = { 'peer.service' => 'example:custom' }
      OpenTelemetry::Common::HTTP::ClientContext.with_attributes(client_context_attrs) do
        Excon.get('http://example.com/success')
      end

      _(span.attributes['peer.service']).must_equal 'example:custom'
    end

    describe 'context detachment with non-recording spans' do
      it 'detaches context when span is not recorded' do
        with_sampler(OpenTelemetry::SDK::Trace::Samplers::ALWAYS_OFF) do
          initial_context = OpenTelemetry::Context.current
          Excon.get('http://example.com/success')
          final_context = OpenTelemetry::Context.current

          _(final_context).must_equal initial_context
          _(exporter.finished_spans).must_be_empty
        end
      end
    end
  end

  describe 'untraced?' do
    before do
      instrumentation.install(untraced_hosts: ['foobar.com', /bazqux\.com/])

      stub_request(:get, 'http://example.com/body').to_return(status: 200)
      stub_request(:get, 'http://foobar.com/body').to_return(status: 200)
      stub_request(:get, 'http://bazqux.com/body').to_return(status: 200)
    end

    it 'does not create a span when request ignored using a string' do
      Excon.get('http://foobar.com/body')
      _(exporter.finished_spans).must_be_empty
    end

    it 'does not create a span when request ignored using a regexp' do
      Excon.get('http://bazqux.com/body')
      _(exporter.finished_spans).must_be_empty
    end

    it 'does not create a span on connect when request ignored using a regexp' do
      uri = URI.parse('http://bazqux.com')

      Excon::Socket.new(excon_socket_options(hostname: uri.host, port: uri.port))

      _(exporter.finished_spans).must_be_empty
    end

    it 'creates a span for a non-ignored request' do
      Excon.get('http://example.com/body')

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'GET'
      _(span.attributes['http.request.method']).must_equal 'GET'
    end

    it 'creates a span on connect for a non-ignored request' do
      uri = URI.parse('http://example.com')

      Excon::Socket.new(excon_socket_options(hostname: uri.host, port: uri.port))

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal('connect')
      _(span.kind).must_equal(:internal)
      _(span.attributes['server.address']).must_equal('example.com')
      _(span.attributes['server.port']).must_equal(80)
    end
  end

  # NOTE: WebMock introduces an extra HTTP request span due to the way the mocking is implemented.
  describe '#connect' do
    before do
      instrumentation.install
      WebMock.allow_net_connect!
    end

    after do
      WebMock.disable_net_connect!
    end

    it 'emits span on connect' do
      port = nil

      TCPServer.open('localhost', 0) do |server|
        Thread.start do
          server.accept
        rescue IOError
          nil
        end

        port = server.addr[1]

        _(-> { Excon.get("http://localhost:#{port}/example", read_timeout: 0) }).must_raise(Excon::Error::Timeout, Excon::Error::Socket)
      end

      _(exporter.finished_spans.size).must_equal(3)
      _(span.name).must_equal 'connect'
      _(span.attributes['server.address']).must_equal('localhost')
      _(span.attributes['server.port']).wont_be_nil
      _(span.attributes['server.port']).must_equal(port)

      assert_http_spans(port: port, target: '/example', exception: ['Excon::Error::Timeout', 'Excon::Error::Socket'])
    end

    it 'captures errors' do
      _(-> { Excon.get('http://invalid.invalid:9999/example') }).must_raise

      _(exporter.finished_spans.size).must_equal(3)
      _(span.name).must_equal 'connect'
      _(span.attributes['server.address']).must_equal('invalid.invalid')
      _(span.attributes['server.port']).must_equal(9_999)

      span_event = span.events.first
      _(span_event.name).must_equal 'exception'
      # Depending on the Ruby and Excon Version this will be a SocketError, Socket::ResolutionError or Resolv::ResolvError
      _(span_event.attributes['exception.type']).must_match(/(Socket|Resolv)/)

      assert_http_spans(host: 'invalid.invalid', port: 9_999, target: '/example')
    end

    it '[BUG] fails to emit an HTTP CONNECT span when connecting through an SSL proxy for an HTTP service' do
      _(-> { Excon.get('http://localhost/', proxy: 'https://proxy_user:proxy_pass@localhost') }).must_raise(Excon::Error::Socket)

      _(exporter.finished_spans.size).must_equal(3)
      _(span.name).must_equal 'connect'
      _(span.kind).must_equal(:internal)
      _(span.attributes['server.address']).must_equal('localhost')
      _(span.attributes['server.port']).must_equal(443)

      assert_http_spans
    end

    it 'emits an HTTP CONNECT span when connecting through an SSL proxy' do
      _(-> { Excon.get('https://localhost/', proxy: 'https://proxy_user:proxy_pass@localhost') }).must_raise(Excon::Error::Socket)

      _(exporter.finished_spans.size).must_equal(3)
      _(span.name).must_equal 'CONNECT'
      _(span.kind).must_equal(:client)
      _(span.attributes['server.address']).must_equal('localhost')
      _(span.attributes['server.port']).must_equal(443)

      assert_http_spans(scheme: 'https')
    end

    it 'emits a "connect" span when connecting through an non-ssl proxy' do
      _(-> { Excon.get('http://localhost', proxy: 'https://proxy_user:proxy_pass@localhost') }).must_raise(Excon::Error::Socket)

      _(exporter.finished_spans.size).must_equal(3)
      _(span.name).must_equal 'connect'
      _(span.kind).must_equal(:internal)
      _(span.attributes['server.address']).must_equal('localhost')
      _(span.attributes['server.port']).must_equal(443)

      assert_http_spans(exception: 'Excon::Error::Socket')
    end

    it 'emits no spans when untraced' do
      OpenTelemetry::Common::Utilities.untraced do
        _(-> { Excon.get('http://localhost', proxy: 'https://proxy_user:proxy_pass@localhost') }).must_raise(Excon::Error::Socket)

        _(exporter.finished_spans.size).must_equal(0)
      end
    end

    it 'uses url.template in span name when present in client context' do
      client_context_attrs = { 'url.template' => '/users/{id}' }
      OpenTelemetry::Common::HTTP::ClientContext.with_attributes(client_context_attrs) do
        Excon.get('http://example.com/users/123')
      end

      _(exporter.finished_spans.size).must_equal 1
      _(span.name).must_equal 'GET /users/{id}'
      _(span.attributes['http.request.method']).must_equal 'GET'
      _(span.attributes['url.template']).must_equal '/users/{id}'
      assert_requested(
        :get,
        'http://example.com/users/123',
        headers: { 'Traceparent' => "00-#{span.hex_trace_id}-#{span.hex_span_id}-01" }
      )
    end
  end

  describe 'http.client.request.duration' do
    before do
      instrumentation.install
    end

    describe 'without metrics SDK installed' do
      before { skip if defined?(OpenTelemetry::SDK::Metrics) }

      it 'completes the request and records the span without recording metrics' do
        Excon.get('http://example.com/success')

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
        Excon.get('http://example.com/success')

        metric = duration_metric
        _(metric.unit).must_equal 's'
        _(metric.description).must_equal 'Duration of HTTP client requests.'
        _(metric.instrument_kind).must_equal :histogram
        _(metric.data_points.size).must_equal 1

        data_point = metric.data_points.first
        _(data_point.count).must_equal 1
        _(data_point.attributes).must_equal(
          'http.request.method' => 'GET',
          'server.address' => 'example.com',
          'server.port' => 80,
          'http.response.status_code' => 200
        )
      end

      it 'records a duration no longer than the span duration' do
        Excon.get('http://example.com/success')

        span_duration = (span.end_timestamp - span.start_timestamp) / 1_000_000_000.0
        data_point = duration_data_points.first
        _(data_point.sum).must_be :>, 0
        _(data_point.sum).must_be :<=, span_duration
      end

      it 'records error.type for an error status code' do
        Excon.get('http://example.com/failure')

        _(duration_data_points.first.attributes).must_equal(
          'http.request.method' => 'GET',
          'server.address' => 'example.com',
          'server.port' => 80,
          'http.response.status_code' => 500,
          'error.type' => '500'
        )
      end

      it 'records the error class as error.type when an unexpected status code raises' do
        expect do
          Excon.get('http://example.com/failure', expects: 200)
        end.must_raise Excon::Error::InternalServerError

        attributes = duration_data_points.first.attributes
        _(attributes['http.response.status_code']).must_equal 500
        _(attributes['error.type']).must_equal 'Excon::Error::InternalServerError'
      end

      it 'records each attempt of a retried request' do
        expect do
          Excon.get('http://example.com/timeout', idempotent: true, retry_limit: 2)
        end.must_raise Excon::Error::Timeout

        _(exporter.finished_spans.size).must_equal 2
        _(duration_data_points.sum(&:count)).must_equal 2
      end

      it 'records _OTHER for an unknown http method' do
        stub_request(:purge, 'http://example.com/purge').to_return(status: 200)

        Excon.new('http://example.com/purge').request(method: 'PURGE')

        attributes = duration_data_points.first.attributes
        _(attributes['http.request.method']).must_equal '_OTHER'
        _(attributes.key?('http.request.method_original')).must_equal false
      end

      it 'does not record span-only or client context attributes' do
        client_context_attrs = { 'peer.service' => 'foo', 'url.template' => '/users/{id}', 'http.request.method' => 'OVERRIDE' }
        OpenTelemetry::Common::HTTP::ClientContext.with_attributes(client_context_attrs) do
          Excon.get('http://example.com/success?hello=there')
        end

        _(duration_data_points.first.attributes).must_equal(
          'http.request.method' => 'GET',
          'server.address' => 'example.com',
          'server.port' => 80,
          'http.response.status_code' => 200
        )
      end

      it 'records a request whose span is not sampled' do
        with_sampler(OpenTelemetry::SDK::Trace::Samplers::ALWAYS_OFF) do
          Excon.get('http://example.com/success')
        end

        _(exporter.finished_spans).must_be_empty
        _(duration_data_points.first.count).must_equal 1
      end

      it 'does not record an untraced host' do
        stub_request(:get, 'http://foobar.com/body').to_return(status: 200)
        instrumentation.instance_variable_set(:@installed, false)
        instrumentation.install(untraced_hosts: ['foobar.com'])

        Excon.get('http://foobar.com/body')

        _(duration_data_points).must_be_empty
      end

      it 'does not record in an untraced context' do
        OpenTelemetry::Common::Utilities.untraced do
          Excon.get('http://example.com/success')
        end

        _(duration_data_points).must_be_empty
      end

      # WebMock answers with a response that Excon did not parse and repeats
      # allowed requests on a second connection, so these tests bypass it.
      describe 'with a real connection' do
        before { WebMock.disable! }
        after { WebMock.enable! }

        it 'records network.protocol.version from the response status line' do
          port = nil

          TCPServer.open('127.0.0.1', 0) do |server|
            port = server.addr[1]
            responder = Thread.start do
              client = server.accept
              client.gets("\r\n\r\n")
              client.write("HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")
              client.close
            end

            Excon.get("http://127.0.0.1:#{port}/success")
            responder.join
          end

          data_point = duration_data_points.first
          _(data_point.count).must_equal 1
          _(data_point.attributes).must_equal(
            'http.request.method' => 'GET',
            'server.address' => '127.0.0.1',
            'server.port' => port,
            'http.response.status_code' => 200,
            'network.protocol.version' => '1.1'
          )
        end

        it 'records error.type and omits response attributes when no response is received' do
          closed_port = TCPServer.open('127.0.0.1', 0) { |server| server.addr[1] }

          expect do
            Excon.get("http://127.0.0.1:#{closed_port}/success")
          end.must_raise Excon::Error::Socket

          data_point = duration_data_points.first
          _(data_point.count).must_equal 1
          _(data_point.attributes).must_equal(
            'http.request.method' => 'GET',
            'server.address' => '127.0.0.1',
            'server.port' => closed_port,
            'error.type' => 'Excon::Error::Socket'
          )
        end
      end
    end
  end

  def assert_http_spans(scheme: 'http', host: 'localhost', port: nil, target: '/', exception: nil)
    valid_exceptions =
      case exception
      when Array then exception
      else [exception]
      end
    exporter.finished_spans[1..].each do |http_span|
      _(http_span.name).must_equal 'GET'
      _(http_span.attributes['http.request.method']).must_equal 'GET'
      _(http_span.attributes['url.scheme']).must_equal scheme
      _(http_span.attributes['url.path']).must_equal target
      _(http_span.attributes['url.full']).must_equal "#{scheme}://#{host}#{port&.to_s&.prepend(':')}#{target}"
      _(http_span.status.code).must_equal(
        OpenTelemetry::Trace::Status::ERROR
      )

      if exception
        exception_event = http_span.events.first
        _(valid_exceptions).must_include(exception_event.attributes['exception.type'])
      end
    end
  end
end
