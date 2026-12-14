import Foundation
import Testing
@testable import StatusPageMonitor

@Suite struct BigCommerceProviderTests {
    private let date = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func readsOfficialSummaryAndKeepsComponentsSeparateFromIncidents() async throws {
        let result = try await checkFixture("bigcommerce-avalara-degraded")
        guard case .observed(let observation) = result else {
            Issue.record("Expected an observed BigCommerce summary, got \(result)")
            return
        }
        #expect(observation.condition == .degradedPerformance)
        #expect(observation.activeIncidents.isEmpty)
        #expect(observation.affectedComponents == [
            AffectedServiceComponent(id: "r83mb78jq1z2", name: "Avalara", condition: .degradedPerformance)
        ])
        #expect(result.displayStatus.marker == "🟠")
    }

    @Test func maintainsOperationalAndMaintenanceStates() async throws {
        for (fixture, condition) in [("bigcommerce-operational", ServiceCondition.operational),
                                     ("bigcommerce-maintenance", .maintenance)] {
            let result = try await checkFixture(fixture)
            guard case .observed(let observation) = result else {
                Issue.record("Unexpected result for \(fixture): \(result)")
                continue
            }
            #expect(observation.condition == condition)
            #expect(observation.observedAt == date)
            #expect(observation.activeIncidents.isEmpty)
        }
    }

    @Test func keepsAnOpenIncidentRedEvenWithAMinorIndicator() async throws {
        let result = try await checkFixture("bigcommerce-active-incident")
        guard case .observed(let observation) = result else {
            Issue.record("Expected an open incident, got \(result)")
            return
        }
        let incident = try #require(observation.activeIncidents.first)
        #expect(incident.title == "Storefront availability is degraded")
        #expect(incident.status == .investigating)
        #expect(incident.impact == .minor)
        #expect(incident.summary == "Some requests are slow.")
        #expect(result.displayStatus == .issue)
    }

    @Test func unknownAndMissingIndicatorsFailTheCheck() async throws {
        #expect(try await checkFixture("bigcommerce-unknown-status") == .failed(CheckFailure(
            reason: .unrecognizedStatus(field: "/status/indicator", value: "investigating"), attemptedAt: date)))
        #expect(try await checkFixture("bigcommerce-missing-status") == .failed(CheckFailure(
            reason: .missingField(name: "/status/indicator"), attemptedAt: date)))
    }

    @Test(arguments: ["partial_outage", "major_outage"])
    func anOutageOnALeafComponentStaysRedWithoutAnIncident(_ status: String) async {
        let json = """
        {"status":{"indicator":"minor"},"components":[
          {"id":"store","name":"Storefront","group":false,"status":"\(status)"}
        ],"incidents":[]}
        """
        let result = await check(Data(json.utf8))
        guard case .observed(let observation) = result else {
            Issue.record("Expected an observed outage, got \(result)")
            return
        }
        #expect(observation.condition == (status == "partial_outage" ? .partialOutage : .majorOutage))
        #expect(observation.activeIncidents.isEmpty)
        #expect(result.displayStatus == .issue)
    }

    @Test(arguments: ["resolved", "postmortem"])
    func closedIncidentsDoNotTurnDegradationRed(_ status: String) async {
        let json = """
        {"status":{"indicator":"minor"},"components":[],"incidents":[
          {"id":"past","name":"Past incident","status":"\(status)","impact":"major"}
        ]}
        """
        let result = await check(Data(json.utf8))
        #expect(result.displayStatus == .degraded)
    }

    @Test func missingEvidenceFailsTheCheck() async {
        let missingIncidents = #"{"status":{"indicator":"minor"},"components":[]}"#
        let missingComponents = #"{"status":{"indicator":"minor"},"incidents":[]}"#
        let invalidComponent = #"{"status":{"indicator":"minor"},"incidents":[],"components":[{"id":"a","name":"A","group":false,"status":"other"}]}"#
        #expect(await check(Data(missingIncidents.utf8)) == .failed(CheckFailure(reason: .missingField(name: "/incidents"), attemptedAt: date)))
        #expect(await check(Data(missingComponents.utf8)) == .failed(CheckFailure(reason: .missingField(name: "/components"), attemptedAt: date)))
        #expect(await check(Data(invalidComponent.utf8)) == .failed(CheckFailure(reason: .unrecognizedStatus(field: "/components/0/status", value: "other"), attemptedAt: date)))
    }

    private func checkFixture(_ name: String) async throws -> ProviderCheckResult {
        let bundle = Bundle(for: BigCommerceTestBundleAnchor.self)
        let url = try #require(bundle.url(forResource: name, withExtension: "json"))
        return await check(try Data(contentsOf: url))
    }

    private func check(_ data: Data) async -> ProviderCheckResult {
        await BigCommerceStatusProvider(transport: BigCommerceFixtureTransport(data: data)).check(at: date)
    }
}

private struct BigCommerceFixtureTransport: HTTPTransport {
    let data: Data

    func get(_ url: URL) async throws -> HTTPResponse {
        guard url.absoluteString == "https://status.bigcommerce.com/api/v2/summary.json" else {
            throw HTTPTransportFailure.invalidEndpoint
        }
        return HTTPResponse(statusCode: 200, finalURL: url, mimeType: "application/json", body: data)
    }
}

private final class BigCommerceTestBundleAnchor: NSObject {}
