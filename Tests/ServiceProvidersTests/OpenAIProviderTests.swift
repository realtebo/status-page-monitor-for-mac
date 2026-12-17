import Foundation
import Testing
@testable import StatusPageMonitor

private struct OpenAISummaryTransport: HTTPTransport {
    let json: String
    func get(_ url: URL) async throws -> HTTPResponse {
        guard url.absoluteString == "https://status.openai.com/api/v2/summary.json" else {
            throw HTTPTransportFailure.invalidEndpoint
        }
        return HTTPResponse(statusCode: 200, finalURL: url, mimeType: "application/json", body: Data(json.utf8))
    }
}

@Test func openAIReadsTheReportedImpactTitleAndPhase() async throws {
    let json = """
    {"status":{"indicator":"minor"},"incidents":[
      {"id":"current","name":"Elevated error rates in ChatGPT, Codex","status":"monitoring","impact":"minor"},
      {"id":"old","name":"Earlier outage","status":"resolved","impact":"major"}
    ]}
    """
    let result = await OpenAIStatusProvider(transport: OpenAISummaryTransport(json: json)).check(at: Date())
    guard case .observed(let observation) = result else {
        Issue.record("Expected an OpenAI JSON observation")
        return
    }
    #expect(result.displayStatus == .degraded)
    #expect(observation.activeIncidents.map(\.title) == ["Elevated error rates in ChatGPT, Codex"])
    let incident = try #require(observation.activeIncidents.first)
    #expect(incident.impact == .minor)
    #expect(incident.status == .monitoring)
}

@Test func openAIReadsAnOperationalSummary() async {
    let transport = OpenAISummaryTransport(json: #"{"status":{"indicator":"none"},"incidents":[]}"#)
    let result = await OpenAIStatusProvider(transport: transport).check(at: Date())
    #expect(result.displayStatus == .operational)
}

@Test(arguments: [
    #"{"status":{"indicator":"unexpected"},"incidents":[]}"#,
    #"{"status":{"indicator":"minor"},"incidents":null}"#,
    #"{"status":{"indicator":"minor"},"incidents":[{"id":"a","name":"Issue","status":"monitoring","impact":"unknown"}]}"#
])
func openAIRejectsInvalidSummaries(_ json: String) async {
    let result = await OpenAIStatusProvider(transport: OpenAISummaryTransport(json: json)).check(at: Date())
    #expect(result.displayStatus == .failed)
}

@Test(arguments: ["none", "minor"])
func openAIUsesReportedStatusWhenIncidentsAreOmitted(_ indicator: String) async {
    let transport = OpenAISummaryTransport(json: #"{"status":{"indicator":"\#(indicator)"}}"#)
    let result = await OpenAIStatusProvider(transport: transport).check(at: Date())
    guard case .observed(let observation) = result else {
        Issue.record("Expected an observation without incidents")
        return
    }
    #expect(observation.activeIncidents.isEmpty)
    #expect(result.displayStatus == (indicator == "none" ? .operational : .degraded))
}
