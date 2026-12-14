# frozen_string_literal: true

# Copyright The OpenTelemetry Authors
#
# SPDX-License-Identifier: Apache-2.0

require 'google-cloud-env'

module OpenTelemetry
  module Resource
    module Detector
      # GoogleCloudPlatform contains detect class method for determining gcp environment resource attributes
      module GoogleCloudPlatform
        extend self

        RESOURCE = OpenTelemetry::SemanticConventions::Resource
        METADATA_ERRORS = defined?(Google::Cloud::Env::MetadataServerNotResponding) ? [Google::Cloud::Env::MetadataServerNotResponding].freeze : [].freeze
        private_constant :RESOURCE, :METADATA_ERRORS

        # Detects Google Cloud Platform resource attributes from the current environment.
        #
        # @return [OpenTelemetry::SDK::Resources::Resource] The detected GCP resource, or an empty
        #   resource if the GCP metadata server is unavailable.
        def detect
          gcp_env = Google::Cloud::Env.new
          return OpenTelemetry::SDK::Resources::Resource.create({}) unless gcp_env.metadata?

          resource_attributes = {
            RESOURCE::CLOUD_PROVIDER => 'gcp',
            RESOURCE::CLOUD_ACCOUNT_ID => gcp_env.project_id
          }

          if gke?(gcp_env)
            detect_gke(gcp_env, resource_attributes)
          elsif cloud_run?
            detect_serverless(gcp_env, resource_attributes, 'gcp_cloud_run')
          elsif cloud_functions?
            detect_serverless(gcp_env, resource_attributes, 'gcp_cloud_functions')
          elsif app_engine?
            resource_attributes[RESOURCE::CLOUD_PLATFORM] = 'gcp_app_engine'
          elsif gce?(gcp_env)
            detect_gce(gcp_env, resource_attributes)
          end

          resource_attributes.delete_if { |_key, value| value.nil? || value.empty? }
          OpenTelemetry::SDK::Resources::Resource.create(resource_attributes)
        end

        private

        def gke?(gcp_env)
          !ENV['KUBERNETES_SERVICE_HOST'].to_s.empty? &&
            !gcp_env.instance_attribute('cluster-location').to_s.empty?
        end

        # Check Cloud Run before Cloud Functions because Cloud Run functions
        # (including Cloud Functions 2nd gen) set both K_CONFIGURATION and
        # FUNCTION_TARGET, whereas Cloud Functions 1st gen only sets FUNCTION_TARGET.
        def cloud_run?
          !ENV['K_CONFIGURATION'].to_s.empty?
        end

        def cloud_functions?
          !ENV['FUNCTION_TARGET'].to_s.empty?
        end

        def app_engine?
          ENV['GAE_ENV'] == 'standard' || !ENV['GAE_SERVICE'].to_s.empty?
        end

        def gce?(gcp_env)
          !gcp_env.instance_machine_type.to_s.empty?
        end

        def detect_gke(gcp_env, resource_attributes)
          instance_hostname = lookup_metadata(gcp_env, 'instance', 'hostname')

          resource_attributes[RESOURCE::CLOUD_PLATFORM] = 'gcp_kubernetes_engine'
          resource_attributes[RESOURCE::CLOUD_REGION] = gcp_env.instance_attribute('cluster-location')
          resource_attributes[RESOURCE::CLOUD_AVAILABILITY_ZONE] = gcp_env.instance_zone
          resource_attributes[RESOURCE::HOST_ID] = lookup_metadata(gcp_env, 'instance', 'id')
          resource_attributes[RESOURCE::HOST_NAME] = ENV['HOSTNAME'] || instance_hostname || safe_gethostname
          resource_attributes[RESOURCE::K8S_CLUSTER_NAME] = gcp_env.instance_attribute('cluster-name')
          resource_attributes[RESOURCE::K8S_NAMESPACE_NAME] = gcp_env.kubernetes_engine_namespace_id
          resource_attributes[RESOURCE::K8S_POD_NAME] = ENV['HOSTNAME'] || safe_gethostname
          resource_attributes[RESOURCE::K8S_NODE_NAME] = instance_hostname
          resource_attributes[RESOURCE::CONTAINER_NAME] = ENV.fetch('CONTAINER_NAME', nil)
        end

        def detect_serverless(gcp_env, resource_attributes, platform)
          resource_attributes[RESOURCE::CLOUD_PLATFORM] = platform
          resource_attributes[RESOURCE::FAAS_NAME] = gcp_env.knative_service_id
          resource_attributes[RESOURCE::FAAS_VERSION] = gcp_env.knative_service_revision
          zone = gcp_env.instance_zone
          resource_attributes[RESOURCE::CLOUD_REGION] = get_region(zone)
          resource_attributes[RESOURCE::CLOUD_AVAILABILITY_ZONE] = zone
        end

        def detect_gce(gcp_env, resource_attributes)
          resource_attributes[RESOURCE::CLOUD_PLATFORM] = 'gcp_compute_engine'
          resource_attributes[RESOURCE::CLOUD_AVAILABILITY_ZONE] = gcp_env.instance_zone
          resource_attributes[RESOURCE::HOST_ID] = lookup_metadata(gcp_env, 'instance', 'id')
          resource_attributes[RESOURCE::HOST_NAME] = ENV['HOSTNAME'] ||
                                                     lookup_metadata(gcp_env, 'instance', 'hostname') ||
                                                     safe_gethostname
        end

        def lookup_metadata(gcp_env, type, entry)
          gcp_env.lookup_metadata(type, entry)
        rescue *METADATA_ERRORS
          nil
        end

        def get_region(zone)
          return if zone.nil? || zone.empty?

          split_arr = zone.split('-', 3)
          return if split_arr.length < 2

          split_arr[0].concat('-', split_arr[1])
        end

        def safe_gethostname
          Socket.gethostname
        rescue StandardError
          ''
        end
      end
    end
  end
end
