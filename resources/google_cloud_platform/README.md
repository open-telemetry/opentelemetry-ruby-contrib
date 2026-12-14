# OpenTelemetry::Resource::Detector::GoogleCloudPlatform

The `opentelemetry-resource-detector-google_cloud_platform` gem provides a Google Cloud Platform resource detector for OpenTelemetry.

## What is OpenTelemetry?

OpenTelemetry is an open source observability framework, providing a general-purpose API, SDK, and related tools required for the instrumentation of cloud-native software, frameworks, and libraries.

OpenTelemetry provides a single set of APIs, libraries, agents, and collector services to capture distributed traces and metrics from your application. You can analyze them using Prometheus, Jaeger, and other observability tools.

## How does this gem fit in?

The `opentelemetry-resource-detector-google_cloud_platform` gem provides a means of retrieving a resource for supported environments following the resource semantic conventions.

## How do I get started?

Install the gem using:

```console
gem install opentelemetry-sdk
gem install opentelemetry-resource-detector-google_cloud_platform
```

Or, if you use Bundler, include `opentelemetry-sdk` and `opentelemetry-resource-detector-google_cloud_platform` in your `Gemfile`.

```rb
require 'opentelemetry/sdk'
require 'opentelemetry/resource/detector'

OpenTelemetry::SDK.configure do |c|
  c.resource = OpenTelemetry::Resource::Detector::GoogleCloudPlatform.detect
end
```

This will populate the following resource attributes for compute running on Google Cloud Platform:

- Compute Engine:
  - `cloud.provider`
  - `cloud.account.id`
  - `cloud.platform`
  - `cloud.availability_zone`
  - `host.id`
  - `host.name`

- Google Kubernetes Engine:
  - `cloud.provider`
  - `cloud.account.id`
  - `cloud.platform`
  - `cloud.region`
  - `cloud.availability_zone`
  - `host.id`
  - `host.name`
  - `k8s.cluster.name`
  - `k8s.namespace.name`
  - `k8s.pod.name`
  - `k8s.node.name`
  - `container.name`

- Google Cloud Run:
  - `cloud.provider`
  - `cloud.account.id`
  - `cloud.platform`
  - `cloud.region`
  - `cloud.availability_zone`
  - `faas.name`
  - `faas.version`

- Google Cloud Functions:
  - `cloud.provider`
  - `cloud.account.id`
  - `cloud.platform`
  - `cloud.region`
  - `cloud.availability_zone`
  - `faas.name`
  - `faas.version`

- Google App Engine:
  - `cloud.provider`
  - `cloud.account.id`
  - `cloud.platform`

## How can I get involved?

The `opentelemetry-resource-detector-google_cloud_platform` gem source is on GitHub, along with related gems.

The OpenTelemetry Ruby gems are maintained by the OpenTelemetry Ruby Special Interest Group (SIG). You can find details on our weekly meeting times, GitHub Discussions, and CNCF Slack channels on the [Ruby SDK SIG page][ruby-sig].

## License

The `opentelemetry-resource-detector-google_cloud_platform` gem is distributed under the Apache 2.0 license. See LICENSE for more information.

[ruby-sig]: https://github.com/open-telemetry/community/blob/main/sigs.md#ruby-sdk
