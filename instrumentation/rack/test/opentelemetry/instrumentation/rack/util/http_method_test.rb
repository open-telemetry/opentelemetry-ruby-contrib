# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'

require_relative '../../../../../lib/opentelemetry/instrumentation/rack/util/http_method'

describe OpenTelemetry::Instrumentation::Rack::Util::HTTPMethod do
  let(:described_class) { OpenTelemetry::Instrumentation::Rack::Util::HTTPMethod }

  describe '.normalize' do
    it 'accepts the well-known HTTP methods' do
      %w[CONNECT DELETE GET HEAD OPTIONS PATCH POST PUT TRACE].each do |method|
        _(described_class.normalize(method)).must_equal method
      end
    end

    it 'maps unknown methods to _OTHER' do
      _(described_class.normalize('FOO')).must_equal '_OTHER'
    end

    it 'is case-sensitive' do
      _(described_class.normalize('get')).must_equal '_OTHER'
    end

    it 'maps invalid UTF-8 methods to _OTHER' do
      _(described_class.normalize("G\xFFT".b)).must_equal '_OTHER'
    end
  end

  describe '.span_name' do
    it 'returns the method for known methods' do
      _(described_class.span_name('GET')).must_equal 'GET'
    end

    it 'returns HTTP for unknown methods' do
      _(described_class.span_name('FOO')).must_equal 'HTTP'
    end

    it 'returns HTTP for invalid UTF-8 methods' do
      _(described_class.span_name("G\xFFT".b)).must_equal 'HTTP'
    end
  end

  describe '.old_span_name' do
    it 'returns HTTP plus the method for known methods' do
      _(described_class.old_span_name('GET')).must_equal 'HTTP GET'
    end

    it 'returns HTTP for unknown methods' do
      _(described_class.old_span_name('FOO')).must_equal 'HTTP'
    end

    it 'returns HTTP for invalid UTF-8 methods' do
      _(described_class.old_span_name("G\xFFT".b)).must_equal 'HTTP'
    end
  end
end
