# Implementing the BigCommerce provider

BigCommerce publishes the page indicator, component states and open incidents in one [public JSON summary](https://status.bigcommerce.com/api/v2/summary.json). The [Swift provider](../../../Sources/ServiceProviders/BuiltIn/BigCommerceStatusProvider.swift) uses the [Statuspage summary reader](../../../Sources/ServiceProviders/JSON/StatuspageSummary.swift). BigCommerce requires the components array and string incident IDs.

## Read the service condition

| JSON field | Values | App condition |
| --- | --- | --- |
| `status.indicator` | `none`, `maintenance`, `minor`, `major` or `critical` | Operational, maintenance, degraded performance, or major outage for the last two |
| `components[].status` | `operational`, `under_maintenance`, `degraded_performance`, `partial_outage`, `major_outage` | Operational, maintenance, degraded performance, partial outage, major outage |

Skip entries with `group: true`, which summarize their children. Keep the ID, name and state of each affected component. Use the most severe condition reported by the page or an individual component. A partial outage on one component therefore stays red even when the summary indicator is `minor` and the incident list is empty.

## Read the incidents

Use the `incidents` array for incident details. Keep the incident ID, title, lifecycle, published impact and first update body when available. Skip resolved incidents and postmortems. A missing required array or an unrecognized status produces a failed check.

For example, BigCommerce can publish a `minor` indicator with `Avalara` and its parent group `3rd Party Services` both marked `degraded_performance`. With an empty incident list, the app shows an orange service, lists Avalara once and measures the duration from the first check that observed the degradation.

## Verify the provider

The [provider tests](../../../Tests/ServiceProvidersTests/BigCommerceProviderTests.swift) use a transport that accepts only the summary endpoint. The [JSON fixtures](../../../Tests/ServiceProvidersTests/Fixtures) cover the Avalara case, an active incident, operational service, maintenance and invalid indicators.

```bash
xcodebuild -project StatusPageMonitor.xcodeproj -scheme StatusPageMonitor \
  -configuration Debug -destination 'platform=macOS' test \
  -only-testing:StatusPageMonitorAppTests/BigCommerceProviderTests
```
