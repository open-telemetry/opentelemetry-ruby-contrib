# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'
require_relative '../../../../../../lib/opentelemetry/instrumentation/rack'
require_relative '../../../../../../lib/opentelemetry/instrumentation/rack/instrumentation'
require_relative '../../../../../../lib/opentelemetry/instrumentation/rack/middlewares/dup/event_handler'

describe 'OpenTelemetry::Instrumentation::Rack::Middlewares::Dup::EventHandler' do
  include Rack::Test::Methods

  let(:instrumentation_module) { OpenTelemetry::Instrumentation::Rack }
  let(:instrumentation_class) { instrumentation_module::Instrumentation }
  let(:instrumentation) { instrumentation_class.instance }
  let(:instrumentation_enabled) { true }

  let(:config) do
    {
      untraced_endpoints: untraced_endpoints,
      untraced_requests: untraced_requests,
      allowed_request_headers: allowed_request_headers,
      allowed_response_headers: allowed_response_headers,
      url_quantization: url_quantization,
      response_propagators: response_propagators,
      enabled: instrumentation_enabled,
      use_rack_events: true
    }
  end

  let(:exporter) { EXPORTER }
  let(:finished_spans) { exporter.finished_spans }
  let(:rack_span) { exporter.finished_spans.first }
  let(:proxy_event) { rack_span.events&.first }
  let(:uri) { '/' }
  let(:handler) do
    OpenTelemetry::Instrumentation::Rack::Middlewares::Dup::EventHandler.new
  end

  let(:after_close) { nil }
  let(:response_body) { Rack::BodyProxy.new(['Hello World']) { after_close&.call } }

  let(:service) do
    ->(_arg) { [200, { 'Content-Type' => 'text/plain' }, response_body] }
  end
  let(:untraced_endpoints) { [] }
  let(:untraced_requests) { nil }
  let(:allowed_request_headers) { nil }
  let(:allowed_response_headers) { nil }
  let(:response_propagators) { nil }
  let(:url_quantization) { nil }
  let(:headers) { {} }
  let(:app) do
    Rack::Builder.new.tap do |builder|
      builder.use Rack::Events, [handler]
      builder.run service
    end
  end

  before do
    skip unless ENV['BUNDLE_GEMFILE'].include?('dup')

    ENV['OTEL_SEMCONV_STABILITY_OPT_IN'] = 'http/dup'
    exporter.reset

    # simulate a fresh install:
    instrumentation.instance_variable_set(:@installed, false)
    instrumentation.install(config)
  end

  # Simulating buggy instrumentation that starts a span, sets the ctx
  # but fails to detach or close the span
  describe 'broken instrumentation' do
    let(:service) do
      lambda do |_env|
        span = OpenTelemetry.tracer_provider.tracer('buggy').start_span('I never close')
        OpenTelemetry::Context.attach(OpenTelemetry::Trace.context_with_span(span))
        [200, { 'Content-Type' => 'text/plain' }, response_body]
      end
    end

    it 'still closes the rack span' do
      assert_raises OpenTelemetry::Context::DetachError do
        get uri, {}, headers
      end
      _(finished_spans.size).must_equal 1
      _(rack_span.name).must_equal 'GET'
      OpenTelemetry::Context.clear
    end
  end

  describe '#call' do
    before do
      get uri, {}, headers
    end

    it 'record a span' do
      _(rack_span.attributes['http.method']).must_equal 'GET'
      _(rack_span.attributes['http.status_code']).must_equal 200
      _(rack_span.attributes['http.target']).must_equal '/'
      _(rack_span.attributes['http.url']).must_be_nil
      _(rack_span.attributes['http.request.method']).must_equal 'GET'
      _(rack_span.attributes['http.response.status_code']).must_equal 200
      _(rack_span.attributes['url.path']).must_equal '/'
      _(rack_span.attributes['url.full']).must_be_nil
      _(rack_span.name).must_equal 'GET'
      _(rack_span.kind).must_equal :server
      _(rack_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
      _(rack_span.parent_span_id).must_equal OpenTelemetry::Trace::INVALID_SPAN_ID
      _(proxy_event).must_be_nil
    end

    describe 'with an unknown request method' do
      let(:headers) { { 'REQUEST_METHOD' => 'FOO' } }

      before do
        exporter.reset
        get uri, {}, headers
      end

      it 'records _OTHER and uses HTTP as the span name' do
        _(rack_span.attributes['http.method']).must_equal '_OTHER'
        _(rack_span.attributes['http.request.method']).must_equal '_OTHER'
        _(rack_span.name).must_equal 'HTTP'
      end
    end

    describe 'with an invalid UTF-8 request method' do
      let(:headers) { { 'REQUEST_METHOD' => "G\xFFT".b } }

      before do
        exporter.reset
        get uri, {}, headers
      end

      it 'records _OTHER and produces an encodable span name' do
        _(rack_span.attributes['http.method']).must_equal '_OTHER'
        _(rack_span.attributes['http.request.method']).must_equal '_OTHER'
        _(rack_span.name).must_equal 'HTTP'
        _(rack_span.name.valid_encoding?).must_equal true
        _(rack_span.name.encoding).must_equal Encoding::UTF_8
        _(rack_span.attributes['http.method'].valid_encoding?).must_equal true
        _(rack_span.attributes['http.request.method'].valid_encoding?).must_equal true
      end
    end

    describe 'with a hijacked response' do
      let(:service) do
        lambda do |env|
          env['rack.hijack?'] = true
          [-1, {}, []]
        end
      end

      it 'sets the span status to "unset"' do
        _(rack_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
      end
    end

    describe 'when baggage is set' do
      let(:headers) do
        Hash(
          'baggage' => 'foo=123'
        )
      end

      let(:service) do
        lambda do |_env|
          _(OpenTelemetry::Baggage.raw_entries['foo'].value).must_equal('123')
          [200, { 'Content-Type' => 'text/plain' }, response_body]
        end
      end

      it 'sets baggage in the request context' do
        _(rack_span.name).must_equal 'GET'
      end
    end

    describe 'when a query is passed in' do
      let(:uri) { '/endpoint?query=true' }

      it 'records the query path' do
        _(rack_span.attributes['http.target']).must_equal '/endpoint?query=true'
        _(rack_span.attributes['url.path']).must_equal '/endpoint'
        _(rack_span.attributes['url.query']).must_equal 'query=true'
        _(rack_span.name).must_equal 'GET'
      end
    end

    describe 'config[:untraced_endpoints]' do
      let(:service) do
        lambda do |_env|
          OpenTelemetry.tracer_provider.tracer('req').in_span('in_req_span') {}
          [200, { 'Content-Type' => 'text/plain' }, response_body]
        end
      end

      describe 'when an array is passed in' do
        let(:uri) { '/ping' }
        let(:untraced_endpoints) { ['/ping'] }

        it 'does not trace paths listed in the array' do
          ping_span = finished_spans.find { |s| s.attributes['http.target'] == '/ping' }
          ping_span_stable = finished_spans.find { |s| s.attributes['url.path'] == '/ping' }

          _(ping_span).must_be_nil
          _(ping_span_stable).must_be_nil

          _(finished_spans.size).must_equal 0
        end
      end

      describe 'when nil is passed in' do
        let(:config) { { untraced_endpoints: nil } }

        it 'traces everything' do
          get '/ping'

          ping_span = finished_spans.find { |s| s.attributes['http.target'] == '/ping' }
          ping_span_stable = finished_spans.find { |s| s.attributes['url.path'] == '/ping' }
          _(ping_span).wont_be_nil
          _(ping_span_stable).wont_be_nil

          root_span = finished_spans.find { |s| s.attributes['http.target'] == '/' }
          root_span_stable = finished_spans.find { |s| s.attributes['url.path'] == '/' }
          _(root_span).wont_be_nil
          _(root_span_stable).wont_be_nil
        end
      end
    end

    describe 'config[:untraced_requests]' do
      let(:service) do
        lambda do |_env|
          OpenTelemetry.tracer_provider.tracer('req').in_span('in_req_span') {}
          [200, { 'Content-Type' => 'text/plain' }, response_body]
        end
      end

      describe 'when a callable is passed in' do
        let(:uri) { '/assets' }
        let(:untraced_requests) do
          ->(env) { env['PATH_INFO'] =~ %r{^\/assets} }
        end

        it 'does not trace requests in which the callable returns true' do
          assets_span = finished_spans.find { |s| s.attributes['http.target'] == '/assets' }
          assets_span_stable = finished_spans.find { |s| s.attributes['url.path'] == '/assets' }
          _(assets_span).must_be_nil
          _(assets_span_stable).must_be_nil

          _(finished_spans.size).must_equal 0
        end
      end

      describe 'when nil is passed in' do
        let(:config) { { untraced_requests: nil } }

        it 'traces everything' do
          get '/assets'

          asset_span = finished_spans.find { |s| s.attributes['http.target'] == '/assets' }
          asset_span_stable = finished_spans.find { |s| s.attributes['url.path'] == '/assets' }
          _(asset_span).wont_be_nil
          _(asset_span_stable).wont_be_nil

          root_span = finished_spans.find { |s| s.attributes['http.target'] == '/' }
          root_span_stable = finished_spans.find { |s| s.attributes['url.path'] == '/' }

          _(root_span).wont_be_nil
          _(root_span_stable).wont_be_nil
        end
      end
    end

    describe 'config[:allowed_request_headers]' do
      let(:headers) do
        Hash(
          'CONTENT_LENGTH' => '123',
          'CONTENT_TYPE' => 'application/json',
          'HTTP_FOO_BAR' => 'http foo bar value'
        )
      end

      it 'defaults to nil' do
        _(rack_span.attributes['http.request.header.foo_bar']).must_be_nil
      end

      describe 'when configured' do
        let(:allowed_request_headers) do
          ['foo_BAR']
        end

        it 'returns attribute' do
          _(rack_span.attributes['http.request.header.foo_bar']).must_equal 'http foo bar value'
        end
      end

      describe 'when content-type' do
        let(:allowed_request_headers) { ['CONTENT_TYPE'] }

        it 'returns attribute' do
          _(rack_span.attributes['http.request.header.content_type']).must_equal 'application/json'
        end
      end

      describe 'when content-length' do
        let(:allowed_request_headers) { ['CONTENT_LENGTH'] }

        it 'returns attribute' do
          _(rack_span.attributes['http.request.header.content_length']).must_equal '123'
        end
      end
    end

    describe 'config[:allowed_response_headers]' do
      let(:service) do
        ->(_env) { [200, { 'Foo-Bar' => 'foo bar response header' }, ['OK']] }
      end

      it 'defaults to nil' do
        _(rack_span.attributes['http.response.header.foo_bar']).must_be_nil
      end

      describe 'when configured' do
        let(:allowed_response_headers) { ['Foo-Bar'] }

        it 'returns attribute' do
          _(rack_span.attributes['http.response.header.foo_bar']).must_equal 'foo bar response header'
        end

        describe 'case-sensitively' do
          let(:allowed_response_headers) { ['fOO-bAR'] }

          it 'returns attribute' do
            _(rack_span.attributes['http.response.header.foo_bar']).must_equal 'foo bar response header'
          end
        end
      end
    end

    describe 'client.address' do
      describe 'given a direct request' do
        let(:headers) { Hash('REMOTE_ADDR' => '203.0.113.7') }

        it 'sets client.address to the remote address' do
          _(rack_span.attributes['client.address']).must_equal '203.0.113.7'
        end
      end

      describe 'given a request through a trusted proxy' do
        # Rack::Request.ip_filter trusts loopback and private ranges (e.g. 10.0.0.0/8) by default
        let(:headers) { Hash('REMOTE_ADDR' => '10.0.0.1', 'HTTP_X_FORWARDED_FOR' => '198.51.100.1, 203.0.113.7, 10.0.0.2') }

        it 'sets client.address to the rightmost untrusted forwarded address' do
          _(rack_span.attributes['client.address']).must_equal '203.0.113.7'
        end
      end

      describe 'given a forwarded header from an untrusted peer' do
        let(:headers) { Hash('REMOTE_ADDR' => '198.51.100.1', 'HTTP_X_FORWARDED_FOR' => '203.0.113.7') }

        it 'ignores the forwarded header' do
          _(rack_span.attributes['client.address']).must_equal '198.51.100.1'
        end
      end
    end

    describe 'given request proxy headers' do
      let(:headers) { Hash('HTTP_X_REQUEST_START' => '1677723466') }

      it 'records an event' do
        _(proxy_event.name).must_equal 'http.proxy.request.started'
        _(proxy_event.timestamp).must_equal 1_677_723_466_000_000_000
      end
    end

    describe '#called with 400 level http status code' do
      let(:service) do
        ->(_env) { [404, { 'Foo-Bar' => 'foo bar response header' }, ['Not Found']] }
      end

      it 'leaves status code unset' do
        _(rack_span.attributes['http.status_code']).must_equal 404
        _(rack_span.attributes['http.response.status_code']).must_equal 404
        _(rack_span.kind).must_equal :server
        _(rack_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
      end
    end
  end

  describe 'url quantization' do
    describe 'when using standard Rack environment variables' do
      describe 'without quantization' do
        it 'span.name defaults to low cardinality name HTTP method' do
          get '/really_long_url'

          _(rack_span.name).must_equal 'GET'
          _(rack_span.attributes['http.target']).must_equal '/really_long_url'
          _(rack_span.attributes['url.path']).must_equal '/really_long_url'
        end
      end

      describe 'with simple quantization' do
        let(:quantization_example) do
          ->(url, _env) { url.to_s }
        end

        let(:url_quantization) { quantization_example }

        it 'sets the span.name to the full path' do
          get '/really_long_url'

          _(rack_span.name).must_equal '/really_long_url'
          _(rack_span.attributes['http.target']).must_equal '/really_long_url'
          _(rack_span.attributes['url.path']).must_equal '/really_long_url'
        end
      end

      describe 'with quantization' do
        let(:quantization_example) do
          # demonstrate simple shortening of URL:
          ->(url, _env) { url.to_s[0..5] }
        end
        let(:url_quantization) { quantization_example }

        it 'mutates url according to url_quantization' do
          get '/really_long_url'

          _(rack_span.name).must_equal '/reall'
        end
      end
    end

    describe 'when using Action Dispatch custom environment variables' do
      describe 'without quantization' do
        it 'span.name defaults to low cardinality name HTTP method' do
          get '/really_long_url', {}, { 'REQUEST_URI' => '/action-dispatch-uri' }

          _(rack_span.name).must_equal 'GET'
          _(rack_span.attributes['http.target']).must_equal '/really_long_url'
          _(rack_span.attributes['url.path']).must_equal '/really_long_url'
        end
      end

      describe 'with simple quantization' do
        let(:quantization_example) do
          ->(url, _env) { url.to_s }
        end

        let(:url_quantization) { quantization_example }

        it 'sets the span.name to the full path' do
          get '/really_long_url', {}, { 'REQUEST_URI' => '/action-dispatch-uri' }

          _(rack_span.name).must_equal '/action-dispatch-uri'
          _(rack_span.attributes['http.target']).must_equal '/really_long_url'
          _(rack_span.attributes['url.path']).must_equal '/really_long_url'
        end
      end

      describe 'with quantization' do
        let(:quantization_example) do
          # demonstrate simple shortening of URL:
          ->(url, _env) { url.to_s[0..5] }
        end
        let(:url_quantization) { quantization_example }

        it 'mutates url according to url_quantization' do
          get '/really_long_url', {}, { 'REQUEST_URI' => '/action-dispatch-uri' }

          _(rack_span.name).must_equal '/actio'
        end
      end
    end
  end

  describe 'response_propagators' do
    describe 'with default options' do
      it 'does not inject the traceresponse header' do
        get '/ping'
        _(last_response.headers).wont_include('traceresponse')
      end
    end

    describe 'with ResponseTextMapPropagator' do
      let(:response_propagators) { [OpenTelemetry::Trace::Propagation::TraceContext::ResponseTextMapPropagator.new] }

      it 'injects the traceresponse header' do
        get '/ping'
        _(last_response.headers).must_include('traceresponse')
      end
    end

    describe 'response propagators that raise errors' do
      class EventMockPropagator < OpenTelemetry::Trace::Propagation::TraceContext::ResponseTextMapPropagator
        class CustomError < StandardError
        end

        def inject(carrier)
          raise CustomError, 'Injection failed'
        end
      end

      let(:response_propagators) { [EventMockPropagator.new, OpenTelemetry::Trace::Propagation::TraceContext::ResponseTextMapPropagator.new] }

      it 'is fault tolerant' do
        expect(OpenTelemetry).to receive(:handle_error).with(exception: instance_of(EventMockPropagator::CustomError), message: /Unable/)

        get '/ping'
        _(last_response.headers).must_include('traceresponse')
      end
    end
  end

  describe '#call with error' do
    class EventHandlerError < StandardError
    end

    let(:service) do
      ->(_env) { raise EventHandlerError }
    end

    it 'records error in span and then re-raises' do
      assert_raises EventHandlerError do
        get '/'
      end

      _(rack_span.status.code).must_equal OpenTelemetry::Trace::Status::ERROR
    end
  end

  describe 'when the instrumentation is disabled' do
    let(:instrumenation_enabled) { false }

    it 'does nothing' do
      _(rack_span).must_be_nil
    end
  end

  describe 'when response body is called' do
    let(:after_close) { -> { OpenTelemetry::Instrumentation::Rack.current_span.add_event('after-response-called') } }

    it 'has access to a Rack read/write span' do
      get '/'
      _(rack_span.events.map(&:name)).must_include('after-response-called')
    end
  end

  describe 'when response body is called' do
    let(:response_body) { ['Simple, Hello World!'] }

    it 'has access to a Rack read/write span' do
      get '/'
      _(rack_span.attributes['http.method']).must_equal 'GET'
      _(rack_span.attributes['http.status_code']).must_equal 200
      _(rack_span.attributes['http.target']).must_equal '/'
      _(rack_span.attributes['http.url']).must_be_nil
      _(rack_span.attributes['http.request.method']).must_equal 'GET'
      _(rack_span.attributes['http.response.status_code']).must_equal 200
      _(rack_span.attributes['url.path']).must_equal '/'
      _(rack_span.attributes['url.full']).must_be_nil
      _(rack_span.name).must_equal 'GET'
      _(rack_span.kind).must_equal :server
      _(rack_span.status.code).must_equal OpenTelemetry::Trace::Status::UNSET
      _(rack_span.parent_span_id).must_equal OpenTelemetry::Trace::INVALID_SPAN_ID
      _(proxy_event).must_be_nil
    end
  end

  describe 'cross-fiber context detachment' do
    it 'finishes span without error when on_finish is called from different fiber' do
      # No "calls to detach should match corresponding calls to attach" errors
      expect(OpenTelemetry).not_to receive(:handle_error)

      request = Rack::MockRequest.env_for('/')
      rack_request = Rack::Request.new(request)
      response = Rack::Response.new([], 201, {})

      fiber1 = Fiber.new do
        handler.on_start(rack_request, nil)
        Fiber.yield
      end
      fiber1.resume

      fiber2 = Fiber.new do
        handler.on_finish(rack_request, response)
      end
      fiber2.resume

      _(finished_spans.size).must_equal 1
      _(rack_span.name).must_equal 'GET'
      _(rack_span.attributes['http.status_code']).must_equal 201
      _(rack_span.attributes['http.response.status_code']).must_equal 201
    end

    it 'detaches context normally when same fiber' do
      # No "calls to detach should match corresponding calls to attach" errors
      expect(OpenTelemetry).not_to receive(:handle_error)

      request = Rack::MockRequest.env_for('/')
      rack_request = Rack::Request.new(request)
      response = Rack::Response.new

      handler.on_start(rack_request, nil)
      handler.on_finish(rack_request, response)

      _(finished_spans.size).must_equal 1
      _(rack_span.name).must_equal 'GET'
    end
  end

  # This might happen if one Sinatra app is called by another
  # See: https://github.com/open-telemetry/opentelemetry-ruby-contrib/issues/2425
  describe 'when nested inside another EventHandler in the same fiber' do
    let(:inner_handler) { OpenTelemetry::Instrumentation::Rack::Middlewares::Dup::EventHandler.new }
    let(:inner_app) do
      Rack::Builder.new.tap do |builder|
        builder.use Rack::Events, [inner_handler]
        builder.run service
      end
    end
    let(:app) do
      inner = inner_app
      Rack::Builder.new.tap do |builder|
        builder.use Rack::Events, [handler]
        builder.run inner
      end
    end

    it 'does not raise attach/detach errors and produces two correctly nested spans' do
      # No "calls to detach should match corresponding calls to attach" errors
      expect(OpenTelemetry).not_to receive(:handle_error)

      get uri, {}, headers

      _(finished_spans.size).must_equal 2

      outer_span = finished_spans.find { |s| s.parent_span_id == OpenTelemetry::Trace::INVALID_SPAN_ID }
      inner_span = finished_spans.find { |s| s.parent_span_id != OpenTelemetry::Trace::INVALID_SPAN_ID }

      _(outer_span).wont_be_nil
      _(inner_span).wont_be_nil
      _(inner_span.parent_span_id).must_equal outer_span.span_id
    end
  end

  # Combines the fiber bug reported in #2130 with the multi-app Sinatra fix in #2476
  describe 'when nested inside another EventHandler across a fiber boundary' do
    let(:inner_handler) { OpenTelemetry::Instrumentation::Rack::Middlewares::Dup::EventHandler.new }
    let(:inner_app) do
      Rack::Builder.new.tap do |builder|
        builder.use Rack::Events, [inner_handler]
        builder.run service
      end
    end
    let(:app) do
      inner = inner_app
      Rack::Builder.new.tap do |builder|
        builder.use Rack::Events, [handler]
        builder.use WrapInFiber
        builder.run inner
      end
    end

    it 'does not raise attach/detach errors and produces two correctly nested spans' do
      # No "calls to detach should match corresponding calls to attach" errors
      expect(OpenTelemetry).not_to receive(:handle_error)

      get uri, {}, headers

      _(finished_spans.size).must_equal 2

      outer_span = finished_spans.find { |s| s.parent_span_id == OpenTelemetry::Trace::INVALID_SPAN_ID }
      inner_span = finished_spans.find { |s| s.parent_span_id != OpenTelemetry::Trace::INVALID_SPAN_ID }

      _(outer_span).wont_be_nil
      _(inner_span).wont_be_nil
      _(inner_span.parent_span_id).must_equal outer_span.span_id

      # The context attach/detach should still be balanced, so after these
      # spans finish, we should go back to a bare ROOT context
      _(OpenTelemetry::Context.current).must_equal OpenTelemetry::Context::ROOT
    end
  end
end
