import Foundation
import Testing
@testable import StatusPageMonitor

@Test func registerMapsOperationalStatusClass() async {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let provider = LegacyRegisterStatusProvider(transport: RegisterFixtureTransport(response: fixture("register-operational")))
    let expected = ServiceObservation(
        condition: .operational,
        activeIncidents: [],
        observedAt: date,
        providerReportsHealthy: true
    )
    #expect(await provider.check(at: date) == .observed(expected))
}

@Test func registerUsesStatusTextWhenBodyIndicatorIsAbsent() async {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let provider = LegacyRegisterStatusProvider(transport: RegisterFixtureTransport(response: fixture("register-text-fallback")))
    let expected = ServiceObservation(
        condition: .operational,
        activeIncidents: [],
        observedAt: date,
        providerReportsHealthy: true
    )
    #expect(await provider.check(at: date) == .observed(expected))
}

@Test func registerMapsScheduledMaintenanceAndKeepsItsIncident() async {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let classProvider = LegacyRegisterStatusProvider(transport: RegisterFixtureTransport(response: fixture("register-class-maintenance")))
    let incidentProvider = LegacyRegisterStatusProvider(transport: RegisterFixtureTransport(response: fixture("register-maintenance-incident")))
    let expected = ServiceObservation(
        condition: .maintenance,
        activeIncidents: [],
        observedAt: date,
        providerReportsHealthy: true
    )
    #expect(await classProvider.check(at: date) == .observed(expected))

    let result = await incidentProvider.check(at: date)
    guard case .observed(let observation) = result, let incident = observation.activeIncidents.first else {
        Issue.record("The scheduled Register.it maintenance was not returned.")
        return
    }
    #expect(observation.condition == .maintenance)
    #expect(incident.title == "Network maintenance window")
    #expect(incident.impact == .maintenance)
}

@Test func legacyRegisterRetainsTheUnclassifiedEventAlongsideMaintenance() async {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let provider = LegacyRegisterStatusProvider(transport: RegisterFixtureTransport(response: fixture("register-active-incident")))
    let result = await provider.check(at: date)
    guard case .observed(let observation) = result, let incident = observation.activeIncidents.first(where: { $0.impact != .maintenance }) else {
        Issue.record("The Register.it service incident was not returned.")
        return
    }
    #expect(observation.condition == .maintenance)
    #expect(incident.marker == "⚪")
    #expect(incident.title == "Email delivery is delayed")
    #expect(observation.activeIncidents.count == 2)
}

@Test func registerFailsForUnknownIndicatorTextAndMissingStatus() async {
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    let unknownIndicator = LegacyRegisterStatusProvider(transport: RegisterFixtureTransport(response: fixture("register-unknown-indicator")))
    let unknownText = LegacyRegisterStatusProvider(transport: RegisterFixtureTransport(response: fixture("register-unknown-text")))
    let missing = LegacyRegisterStatusProvider(transport: RegisterFixtureTransport(response: fixture("register-missing-status")))
    #expect(await unknownIndicator.check(at: date) == .failed(CheckFailure(reason: .unrecognizedStatus(field: "body.status-*", value: "warming-up"), attemptedAt: date)))
    #expect(await unknownText.check(at: date) == .failed(CheckFailure(reason: .unrecognizedStatus(field: ".page-status .status", value: "Systems are being checked"), attemptedAt: date)))
    #expect(await missing.check(at: date) == .failed(CheckFailure(reason: .missingField(name: "body.status-* or .page-status .status"), attemptedAt: date)))
}

private func fixture(_ name: String) -> HTTPResponse {
    let bundle = Bundle(for: RegisterTestBundleAnchor.self)
    let url = bundle.url(forResource: name, withExtension: "html")!
    let endpoint = URL(string: "https://status.register.it/")!
    return HTTPResponse(statusCode: 200, finalURL: endpoint, mimeType: "text/html", body: try! Data(contentsOf: url))
}

private struct RegisterFixtureTransport: HTTPTransport {
    let response: HTTPResponse

    func get(_ url: URL) async throws -> HTTPResponse {
        guard url == response.finalURL else { throw HTTPTransportFailure.invalidEndpoint }
        return response
    }
}

private final class RegisterTestBundleAnchor: NSObject {}
