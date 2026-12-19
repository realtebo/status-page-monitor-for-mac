# Implementing the Slack provider

## 1. Read the current status

Fetch `https://slack-status.com/api/v2.0.0/current` with the [shared JSON reader](../../../Sources/ServiceProviders/JSON/JSONResponseParser.swift). Decode the top-level `status` and `active_incidents` array. The dashboard link still opens the public status page. [Slack Status API reference](https://docs.slack.dev/reference/slack-status-api/)

## 2. Classify open events

An `ok` response with an empty array is operational. An `active` response requires an open event. Ignore resolved, completed, and cancelled events. Scheduled events represent planned maintenance. For active events, use the following mapping.

| Event type | Monitor condition |
| --- | --- |
| `notice` | Operational. Display the notice with a gray indicator. |
| `maintenance` | Maintenance |
| `incident` | Partial outage |
| `outage` | Major outage |

An outage takes precedence over an incident, and an incident takes precedence over maintenance. Maintenance appears separately in the app and counts as healthy for outage notifications. Malformed JSON, unknown states, or an inconsistent status and event list produce a failed check. [Slack provider implementation](../../../Sources/ServiceProviders/BuiltIn/SlackStatusProvider.swift)

## 3. Verify

Run the focused suite on macOS.

```bash
xcodebuild test -quiet \
  -project StatusPageMonitor.xcodeproj \
  -scheme StatusPageMonitor \
  -destination 'platform=macOS' \
  -only-testing:StatusPageMonitorAppTests/SlackProviderTests
```

The encryption rollout fixture reproduces an active notice. It should produce an operational observation with a visible notice. Mixed-event tests verify that an accompanying incident or outage still surfaces. [Regression fixture](../../../Tests/ServiceProvidersTests/Fixtures/slack-active-notice.json)
