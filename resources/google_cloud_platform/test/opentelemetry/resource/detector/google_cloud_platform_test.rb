# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

require 'test_helper'

describe OpenTelemetry::Resource::Detector::GoogleCloudPlatform do
  let(:detector) { OpenTelemetry::Resource::Detector::GoogleCloudPlatform }

  GCP_ENV_KEYS = %w[
    KUBERNETES_SERVICE_HOST
    K_CONFIGURATION
    K_SERVICE
    K_REVISION
    FUNCTION_TARGET
    GAE_ENV
    GAE_SERVICE
    GAE_RUNTIME
    GAE_INSTANCE
    GAE_VERSION
    GKE_NAMESPACE_ID
    GOOGLE_CLOUD_PROJECT
    GCLOUD_PROJECT
    DEVSHELL_PROJECT_ID
    GCE_METADATA_HOST
    HOSTNAME
    CONTAINER_NAME
  ].freeze

  def with_env(overrides = {})
    keys = (GCP_ENV_KEYS + overrides.keys).uniq
    saved = keys.to_h { |key| [key, ENV.fetch(key, nil)] }
    GCP_ENV_KEYS.each { |key| ENV.delete(key) }
    overrides.each do |key, value|
      if value.nil?
        ENV.delete(key)
      else
        ENV[key] = value
      end
    end
    yield
  ensure
    saved.each do |key, value|
      if value.nil?
        ENV.delete(key)
      else
        ENV[key] = value
      end
    end
  end

  def stub_gcp_env(attrs = {})
    gcp_env_mock = instance_double(Google::Cloud::Env)
    allow(gcp_env_mock).to receive_messages(
      metadata?: attrs.fetch(:metadata?, true),
      project_id: attrs.fetch(:project_id, 'opentelemetry'),
      instance_zone: attrs.fetch(:instance_zone, 'us-central1-a'),
      instance_machine_type: attrs.fetch(:instance_machine_type, nil),
      kubernetes_engine_namespace_id: attrs.fetch(:kubernetes_engine_namespace_id, nil),
      knative_service_id: attrs.fetch(:knative_service_id, nil),
      knative_service_revision: attrs.fetch(:knative_service_revision, nil)
    )
    allow(gcp_env_mock).to receive(:instance_attribute).with('cluster-location').and_return(attrs.fetch(:cluster_location, nil))
    allow(gcp_env_mock).to receive(:instance_attribute).with('cluster-name').and_return(attrs.fetch(:cluster_name, nil))
    allow(gcp_env_mock).to receive(:lookup_metadata).with('instance', 'id').and_return(attrs.fetch(:instance_id, nil))
    allow(gcp_env_mock).to receive(:lookup_metadata).with('instance', 'hostname').and_return(attrs.fetch(:instance_hostname, nil))
    allow(Google::Cloud::Env).to receive(:new).and_return(gcp_env_mock)
    gcp_env_mock
  end

  describe '.detect' do
    before do
      WebMock.disable_net_connect!
      stub_request(:get, 'http://169.254.169.254/')
        .with(headers: { 'Metadata-Flavor' => 'Google' })
        .to_return(status: 200, body: '', headers: {})
    end

    after do
      WebMock.allow_net_connect!
    end

    it 'returns an empty resource when metadata server is unavailable' do
      with_env do
        detected_resource = detector.detect
        _(detected_resource).must_be_instance_of(OpenTelemetry::SDK::Resources::Resource)
        _(detected_resource.attribute_enumerator.to_h).must_equal({})
      end
    end

    it 'returns an empty resource when knative env vars are set without GCP metadata' do
      with_env('K_SERVICE' => 'my-service', 'K_REVISION' => '1', 'K_CONFIGURATION' => 'my-config') do
        detected_resource = detector.detect
        _(detected_resource).must_be_instance_of(OpenTelemetry::SDK::Resources::Resource)
        _(detected_resource.attribute_enumerator.to_h).must_equal({})
      end
    end

    it 'returns an empty resource when metadata? is false even if compute_engine? is true' do
      gcp_env_mock = stub_gcp_env(metadata?: false)
      allow(gcp_env_mock).to receive(:compute_engine?).and_return(true)

      with_env do
        detected_resource = detector.detect
        _(detected_resource.attribute_enumerator.to_h).must_equal({})
      end
    end

    it 'detects Cloud Run via metadata availability when compute_engine? is false' do
      stub_request(:get, 'http://169.254.169.254/')
        .with(headers: { 'Metadata-Flavor' => 'Google' })
        .to_return(status: 200, body: "computeMetadata/\n", headers: { 'Metadata-Flavor' => 'Google' })
      stub_request(:get, 'http://169.254.169.254/computeMetadata/v1/project/project-id')
        .with(headers: { 'Metadata-Flavor' => 'Google' })
        .to_return(status: 200, body: 'my-project', headers: { 'Metadata-Flavor' => 'Google' })
      stub_request(:get, 'http://169.254.169.254/computeMetadata/v1/instance/zone')
        .with(headers: { 'Metadata-Flavor' => 'Google' })
        .to_return(status: 200, body: 'projects/123/zones/us-central1-1', headers: { 'Metadata-Flavor' => 'Google' })

      with_env('K_SERVICE' => 'my-run-service', 'K_REVISION' => 'my-run-service-00001', 'K_CONFIGURATION' => 'my-run-service') do
        real_env = Google::Cloud::Env.new
        if real_env.respond_to?(:compute_smbios)
          real_env.compute_smbios.override_product_name = 'OtherVendor'
          _(real_env.compute_engine?).must_equal(false)
        end
        allow(Google::Cloud::Env).to receive(:new).and_return(real_env)

        detected_resource = detector.detect
        _(detected_resource.attribute_enumerator.to_h).must_equal(
          {
            'cloud.provider' => 'gcp',
            'cloud.account.id' => 'my-project',
            'cloud.platform' => 'gcp_cloud_run',
            'faas.name' => 'my-run-service',
            'faas.version' => 'my-run-service-00001',
            'cloud.region' => 'us-central1',
            'cloud.availability_zone' => 'us-central1-1'
          }
        )
      end
    end

    describe 'when running on GKE' do
      before do
        stub_gcp_env(
          cluster_location: 'us-central1',
          cluster_name: 'opentelemetry-cluster',
          instance_zone: 'us-central1-a',
          instance_id: 'opentelemetry-test',
          instance_hostname: 'opentelemetry-node-1',
          kubernetes_engine_namespace_id: 'default',
          instance_machine_type: 'e2-standard-4',
          knative_service_id: 'knative-on-gke',
          knative_service_revision: '2'
        )
        allow(Socket).to receive(:gethostname).and_return('socket-host')
      end

      it 'detects GKE attributes and sets cloud.platform exclusively' do
        env_vars = {
          'KUBERNETES_SERVICE_HOST' => '10.96.0.1',
          'HOSTNAME' => 'opentelemetry-host-name-1',
          'CONTAINER_NAME' => 'app-container',
          'K_CONFIGURATION' => 'knative-config',
          'FUNCTION_TARGET' => 'fn-target',
          'GAE_SERVICE' => 'default',
          'GAE_ENV' => 'standard'
        }

        with_env(env_vars) do
          detected_resource = detector.detect
          _(detected_resource).must_be_instance_of(OpenTelemetry::SDK::Resources::Resource)
          _(detected_resource.attribute_enumerator.to_h).must_equal(
            {
              'cloud.provider' => 'gcp',
              'cloud.account.id' => 'opentelemetry',
              'cloud.platform' => 'gcp_kubernetes_engine',
              'cloud.region' => 'us-central1',
              'cloud.availability_zone' => 'us-central1-a',
              'host.id' => 'opentelemetry-test',
              'host.name' => 'opentelemetry-host-name-1',
              'k8s.cluster.name' => 'opentelemetry-cluster',
              'k8s.namespace.name' => 'default',
              'k8s.pod.name' => 'opentelemetry-host-name-1',
              'k8s.node.name' => 'opentelemetry-node-1',
              'container.name' => 'app-container'
            }
          )
        end
      end

      it 'falls back to GCE when KUBERNETES_SERVICE_HOST is not set' do
        with_env('HOSTNAME' => 'gce-host') do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h).must_equal(
            {
              'cloud.provider' => 'gcp',
              'cloud.account.id' => 'opentelemetry',
              'cloud.platform' => 'gcp_compute_engine',
              'cloud.availability_zone' => 'us-central1-a',
              'host.id' => 'opentelemetry-test',
              'host.name' => 'gce-host'
            }
          )
        end
      end

      it 'falls back to GCE on non-GKE Kubernetes without cluster-location metadata' do
        stub_gcp_env(
          cluster_location: nil,
          instance_zone: 'us-central1-a',
          instance_id: 'gce-vm-1',
          instance_hostname: 'gce-node-1',
          instance_machine_type: 'e2-medium'
        )

        with_env('KUBERNETES_SERVICE_HOST' => '10.96.0.1', 'HOSTNAME' => 'k8s-pod-1') do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h).must_equal(
            {
              'cloud.provider' => 'gcp',
              'cloud.account.id' => 'opentelemetry',
              'cloud.platform' => 'gcp_compute_engine',
              'cloud.availability_zone' => 'us-central1-a',
              'host.id' => 'gce-vm-1',
              'host.name' => 'k8s-pod-1'
            }
          )
        end
      end
    end

    describe 'when running on Cloud Run' do
      before do
        stub_gcp_env(
          instance_zone: 'us-central1-1',
          knative_service_id: 'test-cloud-run-service',
          knative_service_revision: 'test-cloud-run-service-00001',
          instance_machine_type: 'e2-medium'
        )
      end

      it 'detects Cloud Run attributes and sets cloud.platform to gcp_cloud_run' do
        with_env('K_CONFIGURATION' => 'test-cloud-run-service', 'GAE_SERVICE' => 'default') do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h).must_equal(
            {
              'cloud.provider' => 'gcp',
              'cloud.account.id' => 'opentelemetry',
              'cloud.platform' => 'gcp_cloud_run',
              'faas.name' => 'test-cloud-run-service',
              'faas.version' => 'test-cloud-run-service-00001',
              'cloud.region' => 'us-central1',
              'cloud.availability_zone' => 'us-central1-1'
            }
          )
        end
      end

      it 'prefers Cloud Run over Cloud Functions when both K_CONFIGURATION and FUNCTION_TARGET are set' do
        with_env('K_CONFIGURATION' => 'test-cloud-run-fn', 'FUNCTION_TARGET' => 'hello_http') do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h['cloud.platform']).must_equal('gcp_cloud_run')
        end
      end

      it 'omits cloud.region when instance_zone has no hyphen' do
        stub_gcp_env(
          instance_zone: 'invalid',
          knative_service_id: 'test-cloud-run-service',
          knative_service_revision: 'test-cloud-run-service-00001'
        )

        with_env('K_CONFIGURATION' => 'test-cloud-run-service') do
          attrs = detector.detect.attribute_enumerator.to_h
          _(attrs.key?('cloud.region')).must_equal(false)
          _(attrs['cloud.availability_zone']).must_equal('invalid')
        end
      end
    end

    describe 'when running on Cloud Functions' do
      before do
        stub_gcp_env(
          instance_zone: 'us-central1-a',
          knative_service_id: 'test-google-cloud-function',
          knative_service_revision: '2',
          instance_machine_type: 'e2-medium'
        )
      end

      it 'detects Cloud Functions attributes and sets cloud.platform to gcp_cloud_functions' do
        with_env('FUNCTION_TARGET' => 'hello_http', 'GAE_SERVICE' => 'default') do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h).must_equal(
            {
              'cloud.provider' => 'gcp',
              'cloud.account.id' => 'opentelemetry',
              'cloud.platform' => 'gcp_cloud_functions',
              'faas.name' => 'test-google-cloud-function',
              'faas.version' => '2',
              'cloud.region' => 'us-central1',
              'cloud.availability_zone' => 'us-central1-a'
            }
          )
        end
      end
    end

    describe 'when running on App Engine' do
      before do
        stub_gcp_env(
          instance_zone: 'us-central1-a',
          instance_id: 'gae-flex-vm-1',
          instance_hostname: 'gae-flex-node-1',
          instance_machine_type: 'e2-medium'
        )
      end

      it 'detects App Engine Standard and sets cloud.platform to gcp_app_engine' do
        with_env('GAE_ENV' => 'standard') do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h).must_equal(
            {
              'cloud.provider' => 'gcp',
              'cloud.account.id' => 'opentelemetry',
              'cloud.platform' => 'gcp_app_engine'
            }
          )
        end
      end

      it 'detects App Engine Flex without falling through to GCE' do
        with_env('GAE_SERVICE' => 'default') do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h).must_equal(
            {
              'cloud.provider' => 'gcp',
              'cloud.account.id' => 'opentelemetry',
              'cloud.platform' => 'gcp_app_engine'
            }
          )
        end
      end
    end

    describe 'when running on GCE' do
      let(:project_id) { 'opentelemetry' }
      let(:instance_hostname) { 'opentelemetry-node-1' }

      before do
        stub_gcp_env(
          project_id: project_id,
          instance_zone: 'us-central1-a',
          instance_id: 'opentelemetry-test',
          instance_hostname: instance_hostname,
          instance_machine_type: 'e2-medium'
        )
        allow(Socket).to receive(:gethostname).and_return('socket-hostname')
      end

      it 'detects GCE attributes and sets cloud.platform to gcp_compute_engine' do
        with_env('HOSTNAME' => 'opentelemetry-host-name-1') do
          detected_resource = detector.detect
          _(detected_resource).must_be_instance_of(OpenTelemetry::SDK::Resources::Resource)
          _(detected_resource.attribute_enumerator.to_h).must_equal(
            {
              'cloud.provider' => 'gcp',
              'cloud.account.id' => 'opentelemetry',
              'cloud.platform' => 'gcp_compute_engine',
              'cloud.availability_zone' => 'us-central1-a',
              'host.id' => 'opentelemetry-test',
              'host.name' => 'opentelemetry-host-name-1'
            }
          )
        end
      end

      it 'falls back to instance hostname metadata when HOSTNAME is absent' do
        with_env do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h['host.name']).must_equal('opentelemetry-node-1')
        end
      end

      it 'falls back to Socket.gethostname when HOSTNAME and instance hostname are absent' do
        stub_gcp_env(
          project_id: project_id,
          instance_zone: 'us-central1-a',
          instance_id: 'opentelemetry-test',
          instance_hostname: nil,
          instance_machine_type: 'e2-medium'
        )

        with_env do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h['host.name']).must_equal('socket-hostname')
        end
      end

      it 'handles Socket.gethostname errors gracefully' do
        stub_gcp_env(
          project_id: project_id,
          instance_zone: 'us-central1-a',
          instance_id: 'opentelemetry-test',
          instance_hostname: nil,
          instance_machine_type: 'e2-medium'
        )
        allow(Socket).to receive(:gethostname).and_raise(StandardError, 'hostname unavailable')

        with_env do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h.key?('host.name')).must_equal(false)
        end
      end

      it 'handles MetadataServerNotResponding on lookup_metadata gracefully' do
        skip unless defined?(Google::Cloud::Env::MetadataServerNotResponding)

        gcp_env_mock = stub_gcp_env(
          project_id: project_id,
          instance_zone: 'us-central1-a',
          instance_machine_type: 'e2-medium'
        )
        allow(gcp_env_mock).to receive(:lookup_metadata).and_raise(Google::Cloud::Env::MetadataServerNotResponding)
        allow(Socket).to receive(:gethostname).and_return('socket-hostname')

        with_env do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h).must_equal(
            {
              'cloud.provider' => 'gcp',
              'cloud.account.id' => 'opentelemetry',
              'cloud.platform' => 'gcp_compute_engine',
              'cloud.availability_zone' => 'us-central1-a',
              'host.name' => 'socket-hostname'
            }
          )
        end
      end

      describe 'and a nil resource value is detected' do
        let(:project_id) { nil }

        it 'returns a resource without that attribute' do
          with_env('HOSTNAME' => 'opentelemetry-host-name-1') do
            _(detector.detect.attribute_enumerator.to_h.key?('cloud.account.id')).must_equal(false)
          end
        end
      end

      describe 'and an empty string resource value is detected' do
        let(:project_id) { '' }

        it 'returns a resource without that attribute' do
          with_env('HOSTNAME' => 'opentelemetry-host-name-1') do
            _(detector.detect.attribute_enumerator.to_h.key?('cloud.account.id')).must_equal(false)
          end
        end
      end
    end

    describe 'when running on an unrecognized GCP platform' do
      before do
        stub_gcp_env(
          project_id: 'opentelemetry',
          instance_machine_type: nil
        )
      end

      it 'returns only common GCP cloud attributes' do
        with_env do
          detected_resource = detector.detect
          _(detected_resource.attribute_enumerator.to_h).must_equal(
            {
              'cloud.provider' => 'gcp',
              'cloud.account.id' => 'opentelemetry'
            }
          )
        end
      end
    end
  end
end
