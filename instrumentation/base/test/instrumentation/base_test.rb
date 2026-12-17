# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'

describe OpenTelemetry::Instrumentation::Base do
  after { OpenTelemetry::Instrumentation.instance_variable_set(:@registry, nil) }

  let(:instrumentation) do
    Class.new(OpenTelemetry::Instrumentation::Base) do
      instrumentation_name 'test_instrumentation'
      instrumentation_version '0.1.1'
      telemetry_schema_url 'test_schema_url'
    end
  end

  let(:instrumentation_with_callbacks) do
    Class.new(OpenTelemetry::Instrumentation::Base) do
      attr_writer :present, :compatible
      attr_reader :present_called, :compatible_called, :install_called,
                  :config_yielded

      instrumentation_name 'test_instrumentation'
      instrumentation_version '0.1.1'
      telemetry_schema_url 'test_schema_url'

      present do
        @present_called = true
        @present
      end

      compatible do
        @compatible_called = true
        @compatible
      end

      install do |config|
        @config_yielded = config
        @install_called = true
      end

      option :max_count, default: 5, validate: ->(v) { v.is_a?(Integer) }

      def initialize(*args)
        super
        @present = true
        @compatible = true
        @present_called = false
        @compatible_called = false
        @install_called = false
      end
    end
  end

  it 'is auto-registered' do
    instance = instrumentation.instance
    _(OpenTelemetry::Instrumentation.registry.lookup('test_instrumentation')).must_equal(instance)
  end

  describe '.instance' do
    it 'returns an instance' do
      _(instrumentation.instance).must_be_instance_of(instrumentation)
    end
  end

  describe '.option' do
    let(:instrumentation) do
      Class.new(OpenTelemetry::Instrumentation::Base) do
        instrumentation_name 'test_buggy_instrumentation'
        instrumentation_version '0.0.1'

        option :a, default: 'b', validate: true
      end
    end

    it 'raises argument errors when validate does not receive a callable or valid symbol' do
      _(-> { instrumentation.instance }).must_raise(ArgumentError)
    end
  end

  describe '#name' do
    it 'returns instrumentation name' do
      _(instrumentation.instance.name).must_equal('test_instrumentation')
    end
  end

  describe '#version' do
    it 'returns instrumentation version' do
      _(instrumentation.instance.version).must_equal('0.1.1')
    end
  end

  describe '#schema_url' do
    it 'returns schema url' do
      _(instrumentation.instance.schema_url).must_equal('test_schema_url')
    end
  end

  describe '#present?' do
    describe 'with present block' do
      it 'calls the present block' do
        instance = instrumentation_with_callbacks.instance
        _(instance.present?).must_equal(true)
        _(instance.present_called).must_equal(true)
      end
    end

    describe 'without present block' do
      it 'defaults to false' do
        instance = instrumentation.instance
        _(instance.present?).must_equal(false)
      end
    end
  end

  describe '#compatible?' do
    describe 'with compatible block' do
      it 'calls the compatible block' do
        instance = instrumentation_with_callbacks.instance
        _(instance.compatible?).must_equal(true)
        _(instance.compatible_called).must_equal(true)
      end
    end

    describe 'without compatible block' do
      it 'defaults to true' do
        instance = instrumentation.instance
        _(instance.compatible?).must_equal(true)
      end
    end
  end

  describe '#install' do
    describe 'when installable' do
      it 'calls the install block' do
        instance = instrumentation_with_callbacks.instance
        _(instance.install).must_equal(true)
        _(instance.install_called).must_equal(true)
      end

      it 'yields and sets config' do
        instance = instrumentation_with_callbacks.instance
        config = { max_count: 3 }

        instance.install(config)
        _(instance.config_yielded).must_equal(config)
        _(instance.config).must_equal(config)
      end

      it 'drops and logs unknown config keys before yielding and setting' do
        instance = instrumentation_with_callbacks.instance
        config = { max_count: 3, unknown_config_option: 500 }
        expected_config = { max_count: 3 }

        OpenTelemetry::TestHelpers.with_test_logger do |log_stream|
          instance.install(config)
          _(log_stream.string).must_match(/Instrumentation test_instrumentation ignored the following unknown configuration options \[:unknown_config_option\]/)
        end

        _(instance.config_yielded).must_equal(expected_config)
        _(instance.config).must_equal(expected_config)
      end

      it 'uses the default config options when not provided' do
        instance = instrumentation_with_callbacks.instance
        config = {}
        expected_config = { max_count: 5 }

        instance.install(config)
        _(instance.config_yielded).must_equal(expected_config)
        _(instance.config).must_equal(expected_config)
      end

      it 'uses the default config options and logs when validation fails' do
        instance = instrumentation_with_callbacks.instance
        config = { max_count: 'three' }
        expected_config = { max_count: 5 }

        OpenTelemetry::TestHelpers.with_test_logger do |log_stream|
          instance.install(config)
          _(log_stream.string).must_match(/Instrumentation test_instrumentation configuration option max_count value=three failed validation, falling back to default value=5/)
        end

        _(instance.config_yielded).must_equal(expected_config)
        _(instance.config).must_equal(expected_config)
      end

      describe 'when environment variables are used to set configuration options' do
        after do
          # Force re-install of instrumentation
          instance.instance_variable_set(:@installed, false)
        end

        let(:env_controlled_instrumentation) do
          Class.new(OpenTelemetry::Instrumentation::Base) do
            instrumentation_name 'opentelemetry_instrumentation_env_controlled'
            instrumentation_version '0.0.2'

            present { true }
            compatible { true }
            install { true }

            option(:first, default: 'first_default', validate: :string)
            option(:second, default: :no, validate: %I[yes no maybe])
            option(:third, default: 1, validate: ->(v) { v <= 10 })
            option(:forth, default: false, validate: :boolean)
            option(:fifth, default: true, validate: :boolean)
          end
        end

        let(:instance) { env_controlled_instrumentation.instance }

        it 'installs options defined by environment variable and overrides defaults' do
          OpenTelemetry::TestHelpers.with_env('OTEL_RUBY_INSTRUMENTATION_ENV_CONTROLLED_CONFIG_OPTS' => 'first=non_default_value') do
            instance.install
            _(instance.config).must_equal({ first: 'non_default_value', second: :no, third: 1, forth: false, fifth: true })
          end
        end

        it 'installs boolean type options defined by environment variable and only evalutes the lowercase string "true" to be truthy' do
          OpenTelemetry::TestHelpers.with_env('OTEL_RUBY_INSTRUMENTATION_ENV_CONTROLLED_CONFIG_OPTS' => 'first=non_default_value;forth=true;fifth=truthy') do
            instance.install
            _(instance.config).must_equal({ first: 'non_default_value', second: :no, third: 1, forth: true, fifth: false })
          end
        end

        it 'installs only enum options defined by environment variable that accept a symbol' do
          OpenTelemetry::TestHelpers.with_env('OTEL_RUBY_INSTRUMENTATION_ENV_CONTROLLED_CONFIG_OPTS' => 'second=maybe') do
            instance.install
            _(instance.config).must_equal({ first: 'first_default', second: :maybe, third: 1, forth: false, fifth: true })
          end
        end

        it 'installs options defined by environment variable and overrides local configuration' do
          OpenTelemetry::TestHelpers.with_env('OTEL_RUBY_INSTRUMENTATION_ENV_CONTROLLED_CONFIG_OPTS' => 'first=non_default_value') do
            instance.install(first: 'another_default')
            _(instance.config).must_equal({ first: 'non_default_value', second: :no, third: 1, forth: false, fifth: true })
          end
        end

        it 'installs multiple options defined by environment variable' do
          OpenTelemetry::TestHelpers.with_env('OTEL_RUBY_INSTRUMENTATION_ENV_CONTROLLED_CONFIG_OPTS' => 'first=non_default_value;second=maybe') do
            instance.install(first: 'another_default', second: :yes)
            _(instance.config).must_equal({ first: 'non_default_value', second: :maybe, third: 1, forth: false, fifth: true })
          end
        end

        it 'does not install callable options defined by environment variable' do
          OpenTelemetry::TestHelpers.with_env('OTEL_RUBY_INSTRUMENTATION_ENV_CONTROLLED_CONFIG_OPTS' => 'first=non_default_value;second=maybe;third=5') do
            instance.install(first: 'another_default', second: :yes)
            _(instance.config).must_equal({ first: 'non_default_value', second: :maybe, third: 1, forth: false, fifth: true })
          end
        end
      end

      describe 'when there is an option with a raising validate callable' do
        after do
          # Force re-install of instrumentation
          instance.instance_variable_set(:@installed, false)
        end

        let(:buggy_instrumentation) do
          Class.new(OpenTelemetry::Instrumentation::Base) do
            instrumentation_name 'test_buggy_instrumentation'
            instrumentation_version '0.0.2'

            present { true }
            compatible { true }
            install { true }

            option :first, default: 'first_default', validate: ->(_v) { raise 'hell' }
            option :second, default: 'second_default', validate: ->(v) { v.is_a?(String) }
          end
        end

        let(:instance) { buggy_instrumentation.instance }

        it 'falls back to the default' do
          instance.install(first: 'value', second: 'user_value')
          _(instance.config).must_equal({ first: 'first_default', second: 'user_value' })
        end
      end

      describe 'when there is an option with an enum validation type' do
        after do
          # Force re-install of instrumentation
          instance.instance_variable_set(:@installed, false)
        end

        let(:enum_instrumentation) do
          Class.new(OpenTelemetry::Instrumentation::Base) do
            instrumentation_name 'opentelemetry_instrumentation_enum'
            instrumentation_version '0.0.2'

            present { true }
            compatible { true }
            install { true }

            option(:first, default: :no, validate: %I[yes no maybe])
            option(:second, default: :no, validate: %I[yes no maybe])
          end
        end

        let(:instance) { enum_instrumentation.instance }

        it 'falls back to the default if user option is not an enumerable option' do
          instance.install(first: :yes, second: :perhaps)
          _(instance.config).must_equal({ first: :yes, second: :no })
        end

        it 'installs options defined by environment variable and overrides defaults and user config' do
          OpenTelemetry::TestHelpers.with_env('OTEL_RUBY_INSTRUMENTATION_ENUM_CONFIG_OPTS' => 'first=yes') do
            instance.install(first: :maybe, second: :no)
            _(instance.config).must_equal({ first: :yes, second: :no })
          end
        end

        it 'falls back to install options defined by user config when environment variable fails validation' do
          OpenTelemetry::TestHelpers.with_env('OTEL_RUBY_INSTRUMENTATION_ENUM_CONFIG_OPTS' => 'first=perhaps') do
            instance.install(first: :maybe, second: :no)
            _(instance.config).must_equal({ first: :maybe, second: :no })
          end
        end
      end
    end

    describe 'when uninstallable' do
      it 'returns false' do
        instance = instrumentation_with_callbacks.instance
        instance.compatible = false
        _(instance.install).must_equal(false)
        _(instance.install_called).must_equal(false)
      end
    end

    describe 'without install block defined' do
      it 'returns false' do
        instance = instrumentation.instance
        _(instance.install).must_equal(false)
      end
    end
  end

  describe '#installed?' do
    it 'reflects install state' do
      instance = instrumentation_with_callbacks.instance
      _(instance.installed?).must_equal(false)
      _(instance.install).must_equal(true)
      _(instance.installed?).must_equal(true)
    end
  end

  describe '#config' do
    describe 'before install is called' do
      it 'returns default values for defined options' do
        instance = instrumentation_with_callbacks.instance
        _(instance.config[:max_count]).must_equal(5)
      end

      it 'is empty' do
        instance = instrumentation_with_callbacks.instance
        _(instance.config.empty?).must_equal(true)
      end

      it 'stays empty after reading a default' do
        instance = instrumentation_with_callbacks.instance
        instance.config[:max_count]
        _(instance.config.empty?).must_equal(true)
      end
    end
  end

  describe '#enabled?' do
    describe 'with env var' do
      it 'is disabled when false' do
        OpenTelemetry::TestHelpers.with_env('TEST_INSTRUMENTATION_ENABLED' => 'false') do
          _(instrumentation.instance.enabled?).must_equal(false)
        end
      end

      it 'is enabled when true' do
        OpenTelemetry::TestHelpers.with_env('TEST_INSTRUMENTATION_ENABLED' => 'true') do
          _(instrumentation.instance.enabled?).must_equal(true)
        end
      end

      it 'overrides local config value' do
        OpenTelemetry::TestHelpers.with_env('TEST_INSTRUMENTATION_ENABLED' => 'false') do
          instrumentation.instance.enabled?(enabled: true)
          _(instrumentation.instance.enabled?).must_equal(false)
        end
      end

      describe 'local config' do
        it 'is disabled when false' do
          _(instrumentation.instance.enabled?(enabled: false)).must_equal(false)
        end

        it 'is enabled when true' do
          _(instrumentation.instance.enabled?(enabled: true)).must_equal(true)
        end
      end

      describe 'without env var or config' do
        it 'returns true' do
          _(instrumentation.instance.enabled?).must_equal(true)
        end
      end
    end
  end

  describe 'minimal_instrumentation' do
    before do
      class MinimalBase < OpenTelemetry::Instrumentation::Base
      end
    end

    after do
      Object.send(:remove_const, :MinimalBase)
    end

    describe '#name' do
      it 'is the class name stringified' do
        _(MinimalBase.instance.name).must_equal('MinimalBase')
      end
    end

    describe '#version' do
      it 'defaults to 0.0.0' do
        _(MinimalBase.instance.version).must_equal('0.0.0')
      end
    end

    describe '#schema_url' do
      it 'returns schema url' do
        _(MinimalBase.instance.schema_url).must_be_nil
      end
    end
  end

  describe '#tracer' do
    it 'returns a noop api tracer if not installed' do
      _(instrumentation_with_callbacks.instance.tracer).must_be_kind_of(OpenTelemetry::Trace::Tracer)
    end

    it 'returns named tracer if installed' do
      instance = instrumentation_with_callbacks.instance
      instance.install
      _(instance.tracer).must_be_kind_of(OpenTelemetry::Trace::Tracer)
    end
  end

  describe '#meter' do
    let(:recording_meter_provider) do
      Class.new(OpenTelemetry::Metrics::MeterProvider) do
        attr_reader :requested

        def meter(name, version: nil, attributes: nil)
          @requested = { name: name, version: version }
          super
        end
      end.new
    end

    after { OpenTelemetry::Internal.instance_variable_set(:@meter_provider, OpenTelemetry::Internal::ProxyMeterProvider.new) }

    it 'returns a noop api meter if not installed' do
      _(instrumentation_with_callbacks.instance.meter).must_be_kind_of(OpenTelemetry::Metrics::Meter)
    end

    it 'returns a meter from the internal provider if installed' do
      instance = instrumentation_with_callbacks.instance
      instance.install
      _(instance.meter).must_be_kind_of(OpenTelemetry::Metrics::Meter)
    end

    it 'requests the meter using the instrumentation name and version' do
      OpenTelemetry::Internal.instance_variable_set(:@meter_provider, recording_meter_provider)
      instance = instrumentation_with_callbacks.instance

      instance.install

      _(recording_meter_provider.requested).must_equal({ name: 'test_instrumentation', version: '0.1.1' })
    end
  end

  describe '#logger' do
    let(:recording_logger_provider) do
      Class.new(OpenTelemetry::Logs::LoggerProvider) do
        attr_reader :requested

        def logger(name:, version: nil)
          @requested = { name: name, version: version }
          super
        end
      end.new
    end

    after { OpenTelemetry::Internal.instance_variable_set(:@logger_provider, OpenTelemetry::Internal::ProxyLoggerProvider.new) }

    it 'returns a noop api logger if not installed' do
      _(instrumentation_with_callbacks.instance.logger).must_be_kind_of(OpenTelemetry::Logs::Logger)
    end

    it 'returns a logger from the internal provider if installed' do
      instance = instrumentation_with_callbacks.instance
      instance.install
      _(instance.logger).must_be_kind_of(OpenTelemetry::Logs::Logger)
    end

    it 'requests the logger using the instrumentation name and version' do
      OpenTelemetry::Internal.instance_variable_set(:@logger_provider, recording_logger_provider)
      instance = instrumentation_with_callbacks.instance

      instance.install

      _(recording_logger_provider.requested).must_equal({ name: 'test_instrumentation', version: '0.1.1' })
    end
  end

  describe 'provider resolution' do
    let(:captures_providers) do
      captured = @captured = {}

      Class.new(OpenTelemetry::Instrumentation::Base) do
        instrumentation_name 'captures_providers'
        instrumentation_version '0.2.0'

        present { true }

        install do |_config|
          captured[:tracer] = tracer
          captured[:meter] = meter
          captured[:logger] = logger
          true
        end
      end
    end

    it 'resolves the tracer, meter and logger before running the install block' do
      instance = captures_providers.instance

      instance.install

      _(@captured[:tracer]).must_be_same_as(instance.tracer)
      _(@captured[:meter]).must_be_same_as(instance.meter)
      _(@captured[:logger]).must_be_same_as(instance.logger)
    end
  end

  describe 'the unstable APIs' do
    it 'does not expose the top-level provider accessors to users' do
      refute_respond_to(OpenTelemetry, :meter_provider)
      refute_respond_to(OpenTelemetry, :logger_provider)
    end
  end

  describe 'namespaced instrumentation' do
    before do
      define_instrumentation_subclass('OTel::Instrumentation::Sinatra::Instrumentation', '2.1.0')
    end

    after do
      Object.send(:remove_const, :OTel)
    end

    describe '#name' do
      it 'defaults to the namespace' do
        instance = OTel::Instrumentation::Sinatra::Instrumentation.instance
        _(instance.name).must_equal('OTel::Instrumentation::Sinatra')
      end
    end

    describe '#version' do
      it 'defaults to the version constant' do
        instance = OTel::Instrumentation::Sinatra::Instrumentation.instance
        _(instance.version).must_equal(OTel::Instrumentation::Sinatra::VERSION)
      end
    end
  end

  def define_instrumentation_subclass(name, version = nil)
    names = name.split('::').map(&:to_sym)
    names.inject(Object) do |object, const|
      if const == names[-1]
        object.const_set(:VERSION, version) if version
        object.const_set(const, Class.new(OpenTelemetry::Instrumentation::Base))
      else
        object.const_set(const, Module.new)
      end
    end
  end
end
