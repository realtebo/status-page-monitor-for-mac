# Implementing the Cloudflare provider

## 1. Read the complete summary

[CloudflareStatusProvider.swift](../../../Sources/ServiceProviders/BuiltIn/CloudflareStatusProvider.swift) uses the [Statuspage summary reader](../../../Sources/ServiceProviders/JSON/StatuspageSummary.swift) for [Cloudflare’s JSON feed](https://www.cloudflarestatus.com/api/v2/summary.json). The reader gets the overall indicator, incidents, scheduled maintenance and components in a single request.

## 2. Parse active events

Keep the title, ID, impact, status and most recent update of each active incident. Maintenance in progress or under verification appears in blue. Future work and closed incidents stay out of the list. Events with missing or unknown impact appear in gray. An unrecognized lifecycle or a missing required field fails the check.

## 3. Separate services from locations

Use the highest severity among the overall indicator, active events and functional components. For example, a degraded Worker service is orange and a partial outage on a functional component is red. Children of geographic groups remain visible in the regional submenu. Skip group summaries to avoid counting the same problem twice.

## 4. Verify the provider

The [fixture tests](../../../Tests/ServiceProvidersTests/CloudflareProviderTests.swift) check the requested URL, incident titles, lifecycle states, and malformed responses. The [contract tests](../../../Tests/ServiceProvidersTests/ProviderContractTests.swift) cover geographic groups and outages during maintenance.

```bash
xcodebuild -project StatusPageMonitor.xcodeproj -scheme StatusPageMonitor \
  -configuration Debug -destination 'platform=macOS' -derivedDataPath build \
  -clonedSourcePackagesDirPath build/SourcePackages \
  -only-testing:StatusPageMonitorAppTests/CloudflareProviderTests test ONLY_ACTIVE_ARCH=YES
```
