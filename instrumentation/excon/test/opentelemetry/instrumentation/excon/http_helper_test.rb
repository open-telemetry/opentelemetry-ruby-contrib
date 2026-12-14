# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'

require_relative '../../../../lib/opentelemetry/instrumentation/excon'

describe OpenTelemetry::Instrumentation::Excon::HttpHelper do
  describe '.metric_attrs' do
    it 'includes response attributes for a successful response' do
      response = { status: 200, status_line: "HTTP/1.1 200 OK\r\n" }

      _(OpenTelemetry::Instrumentation::Excon::HttpHelper.metric_attrs('GET', 'example.com', 80, response, nil)).must_equal(
        'http.request.method' => 'GET',
        'server.address' => 'example.com',
        'server.port' => 80,
        'http.response.status_code' => 200,
        'network.protocol.version' => '1.1'
      )
    end

    it 'omits network.protocol.version for a response without a status line' do
      attributes = OpenTelemetry::Instrumentation::Excon::HttpHelper.metric_attrs('GET', 'example.com', 80, { status: 200 }, nil)

      _(attributes.key?('network.protocol.version')).must_equal false
    end

    it 'normalizes the http method' do
      attributes = OpenTelemetry::Instrumentation::Excon::HttpHelper.metric_attrs(:get, 'example.com', 80, nil, nil)
      _(attributes['http.request.method']).must_equal 'GET'

      attributes = OpenTelemetry::Instrumentation::Excon::HttpHelper.metric_attrs('PURGE', 'example.com', 80, nil, nil)
      _(attributes['http.request.method']).must_equal '_OTHER'
    end

    it 'sets error.type to the status code for an error response' do
      attributes = OpenTelemetry::Instrumentation::Excon::HttpHelper.metric_attrs('GET', 'example.com', 80, { status: 503 }, nil)

      _(attributes['error.type']).must_equal '503'
    end

    it 'prefers the error class over the status code for error.type' do
      attributes = OpenTelemetry::Instrumentation::Excon::HttpHelper.metric_attrs('GET', 'example.com', 80, { status: 503 }, 'Excon::Error::ServiceUnavailable')

      _(attributes['http.response.status_code']).must_equal 503
      _(attributes['error.type']).must_equal 'Excon::Error::ServiceUnavailable'
    end

    it 'sets error.type to the error class and omits response attributes without a response' do
      attributes = OpenTelemetry::Instrumentation::Excon::HttpHelper.metric_attrs('GET', 'example.com', 443, nil, 'Excon::Error::Timeout')

      _(attributes).must_equal(
        'http.request.method' => 'GET',
        'server.address' => 'example.com',
        'server.port' => 443,
        'error.type' => 'Excon::Error::Timeout'
      )
    end

    it 'omits a nil server.address' do
      attributes = OpenTelemetry::Instrumentation::Excon::HttpHelper.metric_attrs('GET', nil, 80, nil, nil)

      _(attributes.key?('server.address')).must_equal false
    end
  end
end
