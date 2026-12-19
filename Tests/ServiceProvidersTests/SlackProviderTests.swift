import Foundation
import Testing
@testable import StatusPageMonitor

@Suite struct SlackProviderTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func activeEncryptionNoticeIsOperational() async throws {
        let bundle = Bundle(for: SlackTestBundleAnchor.self)
        let fixture = try #require(bundle.url(forResource: "slack-active-notice", withExtension: "json"))
        let response = try String(contentsOf: fixture, encoding: .utf8)
        let observation = try await observed(response)
        #expect(observation.condition == .operational)
        #expect(observation.isOperational)
        #expect(observation.activeIncidents.map(\.impact) == [IncidentImpact.none])
    }

    @Test func okWithNoEventsIsOperational() async throws {
        let observation = try await observed(#"{"status":"ok","active_incidents":[]}"#)
        #expect(observation.condition == .operational)
        #expect(observation.activeIncidents.isEmpty)
    }

    @Test func activeIncidentAlongsideNoticeIsAPartialOutage() async throws {
        let observation = try await observed("""
            {"status":"active","active_incidents":[
                {"type":"notice","status":"active","title":"Encryption rollout"},
                {"id":1585,"type":"incident","status":"active","title":"Messages delayed"}
            ]}
            """)
        #expect(observation.condition == .partialOutage)
        #expect(!observation.isOperational)
        #expect(observation.activeIncidents.map(\.title) == ["Messages delayed", "Encryption rollout"])
        #expect(observation.activeIncidents.first?.id == "1585")
    }

    @Test(arguments: [true, false]) func outageTakesPrecedenceInEitherOrder(outageFirst: Bool) async throws {
        let outage = #"{"id":"1586","type":"outage","status":"active","title":"Login unavailable"}"#
        let maintenance = #"{"type":"maintenance","status":"active","title":"Database upgrade"}"#
        let events = outageFirst ? [outage, maintenance] : [maintenance, outage]
        let observation = try await observed("""
            {"status":"active","active_incidents":[\(events.joined(separator: ","))]}
            """)
        #expect(observation.condition == .majorOutage)
        #expect(!observation.isOperational)
        #expect(observation.activeIncidents.count == 2)
        #expect(observation.activeIncidents.contains { $0.id == "1586" })
    }

    @Test(arguments: ["active", "scheduled"]) func maintenanceHasItsOwnState(status: String) async throws {
        let observation = try await observed("""
            {"status":"active","active_incidents":[
                {"type":"maintenance","status":"\(status)","title":"Planned work"}
            ]}
            """)
        #expect(observation.isOperational)
        if status == "active" {
            #expect(observation.condition == .maintenance)
            #expect(observation.activeIncidents.first?.impact == .maintenance)
        } else {
            #expect(observation.condition == .operational)
            #expect(observation.activeIncidents.isEmpty)
        }
    }

    @Test func closedEventsDoNotHideAnActiveNotice() async throws {
        let observation = try await observed("""
            {"status":"active","active_incidents":[
                {"type":"incident","status":"resolved","title":"Old incident"},
                {"type":"maintenance","status":"completed","title":"Finished work"},
                {"type":"maintenance","status":"cancelled","title":"Cancelled work"},
                {"type":"notice","status":"active","title":"Encryption rollout"}
            ]}
            """)
        #expect(observation.condition == .operational)
        #expect(observation.activeIncidents.map(\.title) == ["Encryption rollout"])
    }

    @Test(arguments: [
        "<html>Slack is up and running</html>",
        #"{"status":"ok"}"#,
        #"{"status":"unknown","active_incidents":[]}"#,
        #"{"status":"active","active_incidents":[]}"#,
        #"{"status":"ok","active_incidents":[{"type":"outage","status":"active","title":"Login"}]}"#,
        #"{"status":"active","active_incidents":[{"status":"active","title":"Login"}]}"#,
        #"{"status":"active","active_incidents":[{"type":"new","status":"active","title":"Login"}]}"#,
        #"{"status":"active","active_incidents":[{"type":"notice","status":"new","title":"Login"}]}"#,
        #"{"status":"active","active_incidents":[{"type":"incident","status":"active","title":" "}]}"#
    ]) func unreadableOrUnknownStatusFailsTheCheck(_ response: String) async {
        guard case .failed = await check(response) else {
            Issue.record("Expected a failed check for \(response)")
            return
        }
    }

    private func observed(_ response: String) async throws -> ServiceObservation {
        let result = await check(response)
        guard case .observed(let observation) = result else {
            throw SlackTestError.expectedObservation(result)
        }
        return observation
    }

    private func check(_ response: String) async -> ProviderCheckResult {
        await SlackStatusProvider(transport: SlackFixtureTransport(body: Data(response.utf8))).check(at: date)
    }
}

private struct SlackFixtureTransport: HTTPTransport {
    let body: Data

    func get(_ url: URL) async throws -> HTTPResponse {
        guard url.absoluteString == "https://slack-status.com/api/v2.0.0/current" else {
            throw HTTPTransportFailure.invalidEndpoint
        }
        return HTTPResponse(statusCode: 200, finalURL: url, mimeType: "application/json", body: body)
    }
}

private enum SlackTestError: Error {
    case expectedObservation(ProviderCheckResult)
}

private final class SlackTestBundleAnchor: NSObject {}
