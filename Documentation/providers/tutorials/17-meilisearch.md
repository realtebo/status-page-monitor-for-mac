# Meilisearch Cloud

1. Open [the public JSON feed](https://status.meilisearch.com/index.json) for the [status page](https://status.meilisearch.com/en).
2. In `Resources/ProviderManifests/meilisearch.json`, read `/data/attributes/aggregate_state`. Map operational, degraded, downtime and maintenance to operational, degradedPerformance, majorOutage and maintenance respectively. Downtime can affect a single resource. Missing or unknown states fail the check.
3. Bundle the manifest in both targets. Run `meilisearchAggregateState` to verify the mappings with inline fixtures.
4. Enable Meilisearch in settings and refresh. The [shared JSON reader](../../../Sources/ServiceProviders/JSON/JSONResponseParser.swift) supplies the document to the manifest provider. It combines aggregate health with active reports and functional resources in `included`. Regional clusters appear separately in the details.
