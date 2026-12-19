# Implementing the OpenAI provider

## 1. Read the JSON summary

[`OpenAIStatusProvider.swift`](../../../Sources/ServiceProviders/BuiltIn/OpenAIStatusProvider.swift) uses the [Statuspage summary reader](../../../Sources/ServiceProviders/JSON/StatuspageSummary.swift) for [OpenAI’s JSON endpoint](https://status.openai.com/api/v2/summary.json).

## 2. Validate the response

Require a recognized `status.indicator`. OpenAI can omit `incidents` when reporting the overall condition. If present, this field must contain an array. A null value fails the check. Require a string ID, name and phase for each incident.

## 3. Classify active events

Use the most severe condition among the summary, active incidents, maintenance and functional components. Keep incident titles, phases and first update bodies. A `none` notice can coexist with a degraded service.

## 4. Check fixtures

[OpenAIProviderTests.swift](../../../Tests/ServiceProvidersTests/OpenAIProviderTests.swift) exercises missing and null incident lists, monitoring, resolved incidents and notices with a fake transport.

## 5. Verify

Run the focused suite from the repository root:

```bash
xcodebuild test -quiet \
  -project StatusPageMonitor.xcodeproj \
  -scheme StatusPageMonitor \
  -configuration Debug \
  -destination 'platform=macOS' \
  -only-testing:StatusPageMonitorAppTests/OpenAIProviderTests
```

The [contract tests](../../../Tests/ServiceProvidersTests/ProviderContractTests.swift) also verify cross-provider behavior.
