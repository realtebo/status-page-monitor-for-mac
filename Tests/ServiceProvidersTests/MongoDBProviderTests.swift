import Foundation
import Testing
@testable import StatusPageMonitor

@Test func mongodbMapsAnOperationalSummary() async {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let provider = MongoDBStatusProvider(transport: MongoDBFixtureTransport(response: fixture("mongodb-operational")))
    #expect(await provider.check(at: date) == .observed(ServiceObservation(condition: .operational, activeIncidents: [], observedAt: date)))
}

@Test func mongodbTreatsOnlyNullResolvedAtAsActive() async {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let active = MongoDBStatusProvider(transport: MongoDBFixtureTransport(response: fixture("mongodb-active-incident")))
    let resolved = MongoDBStatusProvider(transport: MongoDBFixtureTransport(response: fixture("mongodb-resolved-incident")))
    let activeResult = await active.check(at: date)
    guard case .observed(let observation) = activeResult, let incident = observation.activeIncidents.first else {
        Issue.record("The active MongoDB incident was not returned.")
        return
    }
    #expect(activeResult.displayStatus == .information)
    #expect(!observation.isConfirmed)
    #expect(incident.title == "Atlas connectivity delays")
    #expect(await resolved.check(at: date) == .observed(ServiceObservation(condition: .operational, activeIncidents: [], observedAt: date)))
}

@Test func mongodbRejectsMissingResolutionField() async {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let provider = MongoDBStatusProvider(transport: MongoDBFixtureTransport(response: fixture("mongodb-missing-resolution")))
    #expect(await provider.check(at: date) == .failed(CheckFailure(reason: .missingField(name: "/incidents/0/resolved_at"), attemptedAt: date)))
}

@Test func mongodbRejectsUnknownIndicatorAndMalformedJSON() async {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let unknown = MongoDBStatusProvider(transport: MongoDBFixtureTransport(response: fixture("mongodb-unknown-indicator")))
    let malformed = MongoDBStatusProvider(transport: MongoDBFixtureTransport(response: fixture("mongodb-malformed")))
    #expect(await unknown.check(at: date) == .failed(CheckFailure(reason: .unrecognizedStatus(field: "/status/indicator", value: "maintenance-mode"), attemptedAt: date)))
    #expect(await malformed.check(at: date) == .failed(CheckFailure(reason: .invalidResponse(message: "The endpoint did not return valid JSON."), attemptedAt: date)))
}

@Test func mongodbUsesTheWorstOpenImpactAndKeepsEachIncidentPhase() async {
    let endpoint = URL(string: "https://status.mongodb.com/api/v2/summary.json")!
    let body = """
    {"status":{"indicator":"minor"},"incidents":[
      {"name":"Azure","impact":"minor","status":"identified","resolved_at":null},
      {"name":"AWS","impact":"major","status":"monitoring","resolved_at":null}
    ]}
    """
    for awsResolved in [false, true] {
        let json = awsResolved ? body.replacingOccurrences(of: #""monitoring","resolved_at":null"#,
                                                           with: #""resolved","resolved_at":"2026-12-14""#) : body
        let response = HTTPResponse(statusCode: 200, finalURL: endpoint, mimeType: "application/json", body: Data(json.utf8))
        let provider = MongoDBStatusProvider(transport: MongoDBFixtureTransport(response: response))
        let result = await provider.check(at: Date())
        guard case .observed(let observation) = result else {
            Issue.record("Expected an observation")
            return
        }
        #expect(result.displayStatus == (awsResolved ? .degraded : .issue))
        #expect(observation.activeIncidents.compactMap(\.impact) == (awsResolved ? [.minor] : [.major, .minor]))
        #expect(observation.activeIncidents.compactMap(\.status) == (awsResolved ? [.identified] : [.monitoring, .identified]))
        var counts = ServiceStatusCounts()
        counts.record(result)
        #expect(counts.degraded == (awsResolved ? 1 : 0))
        #expect(counts.issues == (awsResolved ? 0 : 1))
    }
}

private func fixture(_ name: String) -> HTTPResponse {
    let bundle = Bundle(for: MongoDBTestBundleAnchor.self)
    let url = bundle.url(forResource: name, withExtension: "json")!
    let endpoint = URL(string: "https://status.mongodb.com/api/v2/summary.json")!
    return HTTPResponse(statusCode: 200, finalURL: endpoint, mimeType: "application/json", body: try! Data(contentsOf: url))
}

private struct MongoDBFixtureTransport: HTTPTransport {
    let response: HTTPResponse
    func get(_ url: URL) async throws -> HTTPResponse {
        guard url == response.finalURL else { throw HTTPTransportFailure.invalidEndpoint }
        return response
    }
}

private final class MongoDBTestBundleAnchor: NSObject {}

@Test func mongodbKeepsInformationalNoticesOperational() async {
    let endpoint = URL(string: "https://status.mongodb.com/api/v2/summary.json")!
    let body = """
    {"status":{"indicator":"none"},"incidents":[
      {"name":"Patch","status":"identified","impact":"none","resolved_at":null,"started_at":"2026-12-17T09:33:13.000Z"}
    ]}
    """
    let response = HTTPResponse(statusCode: 200, finalURL: endpoint, mimeType: "application/json", body: Data(body.utf8))
    let result = await MongoDBStatusProvider(transport: MongoDBFixtureTransport(response: response)).check(at: Date())
    #expect(result.displayStatus == .operational)
    guard case .observed(let observation) = result else { Issue.record("Missing observation"); return }
    #expect(observation.activeIncidents.first?.startedAt == Date(timeIntervalSince1970: 1797499993))
}

@Test func noticesCannotHideAnIssueOrUnknownImpact() {
    func incident(_ impact: IncidentImpact?) -> ServiceIncident {
        ServiceIncident(id: nil, title: "Update", status: .identified, impact: impact,
                        summary: nil, url: nil, startedAt: nil, updatedAt: nil)
    }
    for ranked in [true, false] {
        func status(_ condition: ServiceCondition, _ impact: IncidentImpact?) -> ServiceDisplayStatus {
            let observation = ServiceObservation(condition: condition,
                activeIncidents: [incident(IncidentImpact.none), incident(impact)],
                observedAt: Date(), rankIncidentsByImpact: ranked)
            return ProviderCheckResult.observed(observation).displayStatus
        }
        #expect(status(.operational, IncidentImpact.none) == .operational)
        #expect(status(.operational, nil) == .information)
        #expect(status(.operational, .major) == .issue)
        #expect(status(.degradedPerformance, IncidentImpact.none) == .degraded)
        #expect(status(.majorOutage, IncidentImpact.none) == .issue)
        #expect(status(.maintenance, IncidentImpact.none) == .maintenance)
    }
}
