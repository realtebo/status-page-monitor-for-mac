import Foundation
import Testing
@testable import StatusPageMonitor

@Test func builtInCatalogContainsAllServicesInSourceOrder() {
    #expect(BuiltInServiceCatalog.definitions.map(\.id) == [
        .aircall,
        .meilisearch,
        .bigcommerce,
        .canva,
        .cloudflare,
        .cloudways,
        .github,
        .hubspot,
        .mongodb,
        .monday,
        .ngrok,
        .openai,
        .register,
        .paypal,
        .slack,
        .stripe,
        .vercel
    ])
}

@Test func builtInCatalogUsesTheApprovedStatusPageURLs() {
    let actual = Dictionary(uniqueKeysWithValues: BuiltInServiceCatalog.definitions.map {
        ($0.id, $0.statusPageURL.absoluteString)
    })

    #expect(actual == [
        .aircall: "https://status.aircall.com/",
        .meilisearch: "https://status.meilisearch.com/en",
        .bigcommerce: "https://status.bigcommerce.com/",
        .canva: "https://www.canvastatus.com/",
        .cloudflare: "https://www.cloudflarestatus.com/",
        .cloudways: "https://status.cloudways.com/",
        .github: "https://www.githubstatus.com/",
        .hubspot: "https://status.hubspot.com/",
        .mongodb: "https://status.mongodb.com/",
        .monday: "https://status.monday.com/",
        .ngrok: "https://status.ngrok.com/",
        .openai: "https://status.openai.com/",
        .register: "https://status.register.it/",
        .paypal: "https://paypal-status.com/product/production",
        .slack: "https://slack-status.com/",
        .stripe: "https://www.stripestatus.com/",
        .vercel: "https://www.vercel-status.com/"
    ])
}

@Test func catalogDefinitionsHaveAttributionAndHTTPSStatusPages() {
    #expect(BuiltInServiceCatalog.definitions.allSatisfy { definition in
        definition.statusPageURL.scheme == "https"
            && definition.statusPageURL.host != nil
            && !definition.displayName.isEmpty
            && !definition.attribution.publisherName.isEmpty
    })
}

@Test func providerResultsKeepObservationsAndCheckFailuresSeparate() {
    let timestamp = Date(timeIntervalSince1970: 1_000)
    let observation = ServiceObservation(
        condition: .operational,
        activeIncidents: [],
        observedAt: timestamp
    )
    let observedResult = ProviderCheckResult.observed(observation)
    let failedResult = ProviderCheckResult.failed(
        CheckFailure(reason: .network(message: "DNS lookup failed"), attemptedAt: timestamp)
    )

    if case .observed(let actualObservation) = observedResult {
        #expect(actualObservation == observation)
    } else {
        Issue.record("A valid observation was represented as a failed check.")
    }

    if case .failed(let failure) = failedResult {
        #expect(failure.reason == .network(message: "DNS lookup failed"))
        #expect(failure.attemptedAt == timestamp)
    } else {
        Issue.record("A network failure was represented as a service observation.")
    }
}

@Test func observationCanCarryActiveIncidentDetails() {
    let incident = ServiceIncident(
        id: "incident-17",
        title: "API requests are delayed",
        status: .investigating,
        impact: .major,
        summary: "Some API requests are taking longer than usual.",
        url: URL(string: "https://status.example.com/incidents/17"),
        startedAt: Date(timeIntervalSince1970: 1_000),
        updatedAt: Date(timeIntervalSince1970: 1_100)
    )
    let observation = ServiceObservation(
        condition: .degradedPerformance,
        activeIncidents: [incident],
        observedAt: Date(timeIntervalSince1970: 1_200)
    )

    #expect(observation.activeIncidents == [incident])
}

@Test func missingAndUnrecognizedStatusDataHaveExplicitFailureReasons() {
    #expect(CheckFailureReason.missingField(name: "status") != .invalidResponse(message: ""))
    #expect(
        CheckFailureReason.unrecognizedStatus(field: "status", value: "purple")
            != .invalidResponse(message: "")
    )
}

@Test func providerProtocolCanBeImplementedWithoutChangingTheResultContract() async {
    guard let definition = BuiltInServiceCatalog.definition(for: .aircall) else {
        Issue.record("The built-in catalog is missing Aircall.")
        return
    }

    let provider = StubStatusProvider(definition: definition)
    let timestamp = Date(timeIntervalSince1970: 2_000)

    #expect(provider.definition.id == .aircall)

    let result = await provider.check(at: timestamp)
    if case .failed(let failure) = result {
        #expect(failure.reason == .invalidResponse(message: "Fixture response"))
        #expect(failure.attemptedAt == timestamp)
    } else {
        Issue.record("The fixture provider did not return its typed check result.")
    }
}

private struct StubStatusProvider: StatusProvider {
    let definition: ServiceDefinition

    func check(at date: Date) async -> ProviderCheckResult {
        .failed(
            CheckFailure(reason: .invalidResponse(message: "Fixture response"), attemptedAt: date)
        )
    }
}

@Test func serviceIDsAcceptValidatedCommunitySlugs() {
    #expect(ServiceID(rawValue: "community-status")?.rawValue == "community-status")
    #expect(ServiceID(rawValue: "aircall") == .aircall)
}

@Test func serviceIDsRejectMalformedValuesDuringConstructionAndDecoding() {
    let invalidIDs = ["", "Uppercase", "two words", "-leading", "trailing-"]

    #expect(invalidIDs.allSatisfy { ServiceID(rawValue: $0) == nil })

    let data = Data(#""Uppercase""#.utf8)
    let decodedID = try? JSONDecoder().decode(ServiceID.self, from: data)
    #expect(decodedID == nil)
}

private struct MaintenanceTransport: HTTPTransport {
    let payload: String
    var endpoint: URL? = nil
    func get(_ url: URL) async throws -> HTTPResponse {
        if let endpoint, url != endpoint { throw HTTPTransportFailure.invalidEndpoint }
        return HTTPResponse(statusCode: 200, finalURL: url, mimeType: "application/json",
                     body: Data(payload.utf8))
    }
}

private final class MaintenanceBundleAnchor: NSObject {}

private func manifest(_ name: String, _ transport: any HTTPTransport) throws -> JSONManifestStatusProvider {
    let url = try #require(Bundle(for: MaintenanceBundleAnchor.self).url(forResource: name, withExtension: "json"))
    return try JSONManifestStatusProvider(manifestData: Data(contentsOf: url), transport: transport)
}

private func summaryProviders(_ json: any HTTPTransport) throws -> [any JSONStatusProvider] {
    return [
        try manifest("aircall", json),
        BigCommerceStatusProvider(transport: json),
        CanvaStatusProvider(transport: json),
        CloudflareStatusProvider(transport: json),
        CloudwaysStatusProvider(transport: json),
        GitHubStatusProvider(transport: json),
        HubSpotStatusProvider(transport: json),
        MongoDBStatusProvider(transport: json),
        MondayStatusProvider(transport: json),
        NgrokStatusProvider(transport: json),
        OpenAIStatusProvider(transport: json),
        RegisterStatusProvider(transport: json),
        StripeStatusProvider(transport: json),
        VercelStatusProvider(transport: json)
    ]
}

@Test func everyBuiltInProviderReportsActiveMaintenanceInBlue() async throws {
    let json = MaintenanceTransport(payload: """
    {"status":{"indicator":"none"},"components":[],"incidents":[],"scheduled_maintenances":[
    {"id":"next","name":"Future work","status":"scheduled","impact":"maintenance"},
    {"id":"now","name":"Current work","status":"in_progress","impact":"maintenance"}]}
    """)
    let providers: [any JSONStatusProvider] = try summaryProviders(json) + [
        try manifest("meilisearch", MaintenanceTransport(payload: #"{"data":{"attributes":{"aggregate_state":"maintenance"}}}"#)),
        PayPalStatusProvider(transport: MaintenanceTransport(payload: #"{"result":[{"environment":"production","state":"open","type":"Maintenance","summary":"Current work"}]}"#)),
        SlackStatusProvider(transport: MaintenanceTransport(payload: #"{"status":"active","active_incidents":[{"type":"maintenance","status":"active","title":"Current work"}]}"#))
    ]
    #expect(Set(providers.map { $0.definition.id }) == Set(BuiltInServiceCatalog.definitions.map(\.id)))
    for provider in providers {
        let result = await provider.check(at: Date())
        let name = provider.definition.displayName
        #expect(result.displayStatus == .maintenance, "\(name)")
        guard case .observed(let observation) = result else { continue }
        #expect(observation.isOperational, "\(name)")
        if provider.definition.id != .meilisearch {
            #expect(observation.activeIncidents.map(\.impact) == [.maintenance], "\(name)")
            #expect(observation.activeIncidents.first?.title != "Future work", "\(name)")
        }
    }
}

@Test(arguments: ["none", "minor", "major", "critical", "unmapped"])
func summariesUseEveryEventEvenWhenThePageIsGreen(_ impact: String) async throws {
    let json = MaintenanceTransport(payload: """
    {"status":{"indicator":"none"},"components":[],"incidents":[
      {"id":"a","name":"Info","created_at":"2026-12-19T07:00:00Z","updated_at":"2026-12-19T07:01:00Z",
       "shortlink":"https://status.aircall.com/incidents/Info","incident_updates":[{"body":"Update"}],"status":"monitoring","resolved_at":null,"impact":"none"},
      {"id":"b","name":"Event","created_at":"2026-12-19T07:00:00Z","updated_at":"2026-12-19T07:01:00Z",
       "shortlink":"https://status.aircall.com/incidents/Event","incident_updates":[{"body":"Update"}],"status":"identified","resolved_at":null,"impact":"\(impact)"}],
      "scheduled_maintenances":[]}
    """)
    let providers = try summaryProviders(json)
    for provider in providers {
        let result = await provider.check(at: Date())
        let expected: ServiceDisplayStatus = switch impact {
        case "none": .operational
        case "minor": .degraded
        case "unmapped": .information
        default: .issue
        }
        #expect(result.displayStatus == expected, "\(provider.definition.displayName)")
        guard case .observed(let observation) = result else { Issue.record("Lost events"); continue }
        #expect(observation.activeIncidents.count == 2)
        if expected == .issue || expected == .degraded {
            #expect(observation.activeIncidents.first?.title == "Event")
        }
    }
}

@Test func summaryProvidersKeepFunctionalOutagesAboveActiveMaintenance() async throws {
    let json = MaintenanceTransport(payload: """
    {"status":{"indicator":"none"},"incidents":[],
     "components":[{"id":"api","name":"API","status":"partial_outage","group":false}],
     "scheduled_maintenances":[
       {"name":"Future","status":"scheduled"},
       {"name":"Work","status":"verifying","incident_updates":[
         {"status":"verifying","display_at":"2026-12-19T10:00:00Z"},
         {"status":"in_progress","display_at":"2026-12-19T09:00:00Z"}]}]}
    """)
    for provider in try summaryProviders(json) {
        let result = await provider.check(at: Date())
        guard case .observed(let observation) = result else {
            Issue.record("Missing \(provider.definition.displayName) observation")
            continue
        }
        #expect(observation.condition == .partialOutage)
        #expect(observation.affectedComponents?.map(\.name) == ["API"])
        #expect(observation.activeIncidents.map(\.title) == ["Work"])
        #expect(observation.activeIncidents.first?.impact == .maintenance)
        #expect(observation.activeIncidents.first?.startedAt == ServiceIncident.parseStart("2026-12-19T09:00:00Z"))
    }
}

@Test func requiredSummaryFieldsRemainProviderSpecific() async throws {
    let missingWork = MaintenanceTransport(payload: #"{"status":{"indicator":"none"},"incidents":[],"components":[]}"#)
    for provider in try summaryProviders(missingWork) {
        let id = provider.definition.id
        let result = await provider.check(at: Date())
        #expect(result.displayStatus == (id == .github || id == .canva ? .failed : .operational),
                "\(provider.definition.displayName)")
    }
    let missingID = MaintenanceTransport(payload: """
    {"status":{"indicator":"none"},"incidents":[{"status":"identified","name":"API","impact":"major"}],
     "components":[],"scheduled_maintenances":[]}
    """)
    let requireID: [any JSONStatusProvider] = [
        BigCommerceStatusProvider(transport: missingID), OpenAIStatusProvider(transport: missingID)
    ]
    for provider in requireID {
        #expect(await provider.check(at: Date()).displayStatus == .failed)
    }
}

private actor FailingJSONTransport: HTTPTransport {
    private(set) var requests: [URL] = []
    func get(_ url: URL) async throws -> HTTPResponse {
        requests.append(url)
        throw HTTPTransportFailure.httpStatus(code: 503)
    }
}

@Test func failedJSONChecksPreserveTheErrorAndDoNotRequestAnotherSource() async throws {
    let transport = FailingJSONTransport()
    let providers: [any JSONStatusProvider] = try summaryProviders(transport) + [
        try manifest("meilisearch", transport), PayPalStatusProvider(transport: transport),
        SlackStatusProvider(transport: transport)
    ]
    let date = Date(timeIntervalSince1970: 1_800_000_000)
    #expect(providers.count == BuiltInServiceCatalog.definitions.count)
    for provider in providers {
        let result = await provider.check(at: date)
        #expect(result == .failed(CheckFailure(reason: .httpStatus(code: 503), attemptedAt: date)))
    }
    #expect(await transport.requests == providers.map(\.requestURL))
}

private func migratedProviders(_ payload: String) -> [any StatusProvider] {
    func transport(_ host: String) -> MaintenanceTransport {
        MaintenanceTransport(payload: payload, endpoint: URL(string: "https://\(host)/api/v2/summary.json")!)
    }
    return [
        StripeStatusProvider(transport: transport("www.stripestatus.com")),
        NgrokStatusProvider(transport: transport("status.ngrok.com")),
        CloudwaysStatusProvider(transport: transport("status.cloudways.com")),
        HubSpotStatusProvider(transport: transport("status.hubspot.com")),
        MondayStatusProvider(transport: transport("status.monday.com")),
        RegisterStatusProvider(transport: transport("status.register.it")),
        VercelStatusProvider(transport: transport("www.vercel-status.com"))
    ]
}

@Test func everyMigratedProviderUsesJSONAndShowsEveryActiveEventInSeverityOrder() async {
    let payload = """
    {"status":{"indicator":"none","description":"All Systems Operational"},
     "incidents":[
       {"name":"Missing impact","status":"identified"},
       {"name":"PHP","status":"identified","impact":"none","started_at":"2026-12-17T09:33:13.072Z"},
       {"name":"Latency","status":"monitoring","impact":"minor"},
       {"name":"Outage","status":"investigating","impact":"major"},
       {"name":"Closed","status":"resolved","impact":"critical"}],
     "scheduled_maintenances":[
       {"name":"TWINT","status":"in_progress","started_at":"2026-12-14T19:20:38.812Z",
        "incident_updates":[{"status":"in_progress","display_at":"2026-12-19T07:00:08.566Z"}]},
       {"name":"Later","status":"scheduled"},{"name":"Done","status":"completed"}]}
    """
    for provider in migratedProviders(payload) {
        let result = await provider.check(at: Date())
        guard case .observed(let observation) = result else { Issue.record("Missing \(provider.definition.displayName) summary"); continue }
        #expect(result.displayStatus == .issue)
        #expect(observation.activeIncidents.map(\.title) == ["Outage", "Latency", "TWINT", "Missing impact", "PHP"])
        #expect(observation.activeIncidents.map(\.marker) == ["🔴", "🟠", "🔵", "⚪", "⚪"])
        #expect(observation.activeIncidents[2].startedAt == ServiceIncident.parseStart("2026-12-19T07:00:08.566Z"))
    }
}

@Test(arguments: [
    "<html>All Systems Operational</html>",
    #"{"status":{"indicator":"none"}}"#,
    #"{"status":{"indicator":"unmapped"},"incidents":[]}"#,
    #"{"status":{"indicator":"none"},"incidents":[{"status":"unexpected","name":"API"}]}"#
])
func migratedProvidersDoNotSubstituteAnOperationalResultForInvalidJSON(_ payload: String) async {
    for provider in migratedProviders(payload) {
        guard case .failed = await provider.check(at: Date()) else {
            Issue.record("Invalid summary accepted for \(provider.definition.displayName)")
            continue
        }
    }
}

@Test func cloudflareSeparatesLocationsFromServices() async {
    let payload = """
    {"status":{"indicator":"none"},"incidents":[{"name":"Notice","status":"monitoring","impact":"none"}],
     "components":[
      {"id":"abq","name":"Albuquerque","status":"partial_outage","group_id":"na"},
      {"id":"na","name":"North America","status":"partial_outage","group":true},
      {"id":"workers","name":"Workers","status":"degraded_performance"},
      {"id":"queues","name":"Queues","status":"under_maintenance"}]}
    """
    let provider = CloudflareStatusProvider(transport: MaintenanceTransport(payload: payload))
    let result = await provider.check(at: Date())
    guard case .observed(let observation) = result else { Issue.record("Missing Cloudflare observation"); return }
    #expect(result.displayStatus == .degraded)
    #expect(observation.affectedComponents?.map(\.name) == ["Workers", "Queues"])
    #expect(observation.regionalComponents.map(\.name) == ["Albuquerque"])
}

@Test func eventResolutionStepsThroughTheRemainingSeverities() {
    func item(_ impact: IncidentImpact) -> ServiceIncident {
        ServiceIncident(id: nil, title: impact.rawValue, status: nil, impact: impact,
                        summary: nil, url: nil, startedAt: nil, updatedAt: nil)
    }
    var events = [item(.none), item(.maintenance), item(.minor), item(.critical)]
    for expected in [ServiceDisplayStatus.issue, .degraded, .maintenance, .operational] {
        let observation = ServiceObservation(condition: .operational, activeIncidents: events, observedAt: Date())
        #expect(ProviderCheckResult.observed(observation).displayStatus == expected)
        events.removeLast()
    }
}

@Test func paypalUsesTheDeclaredSeverityAndDoesNotMaskItWithMaintenance() async {
    let transport = MaintenanceTransport(payload: """
    {"result":[
        {"environment":"production","state":"open","type":"Maintenance","summary":"Work"},
        {"environment":"production","state":"open","type":"Incident","severity":"Degraded Performance","summary":"Slower processing"}
    ]}
    """)
    let result = await PayPalStatusProvider(transport: transport).check(at: Date())
    guard case .observed(let observation) = result else { Issue.record("Missing PayPal events"); return }
    #expect(result.displayStatus == .degraded)
    #expect(observation.activeIncidents.map(\.marker) == ["🟠", "🔵"])
}
