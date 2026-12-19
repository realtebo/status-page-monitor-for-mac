import Foundation

struct SlackStatusProvider: JSONStatusProvider {
    let requestURL = URL(string: "https://slack-status.com/api/v2.0.0/current")!

    let transport: any HTTPTransport
    var definition: ServiceDefinition { BuiltInServiceCatalog.definition(for: .slack)! }

    init(transport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    func observation(from document: SlackCurrentStatus, at date: Date) throws -> ServiceObservation {
        try document.observation(at: date)
    }
}

struct SlackCurrentStatus: Decodable {
    enum CodingKeys: String, CodingKey {
        case status
        case activeIncidents = "active_incidents"
    }

    let status: String
    let activeIncidents: [Event]

    func observation(at date: Date) throws -> ServiceObservation {
        let openEvents = activeIncidents.filter { $0.status == .active || $0.status == .scheduled }
        switch status {
        case "ok" where activeIncidents.isEmpty, "active" where !openEvents.isEmpty:
            break
        case "ok", "active":
            throw JSONProviderError(.invalidResponse(message: "Slack status and active_incidents disagree."))
        default:
            throw JSONProviderError(.unrecognizedStatus(field: "/status", value: status))
        }

        var incidents: [ServiceIncident] = []
        for event in openEvents where event.status == .active {
            let impact: IncidentImpact?
            let reported: ServiceCondition?
            switch event.type {
            case .notice:
                impact = IncidentImpact.none
                reported = nil
            case .maintenance:
                impact = .maintenance
                reported = nil
            case .incident:
                impact = nil
                reported = .partialOutage
            case .outage:
                impact = nil
                reported = .majorOutage
            }

            let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                throw JSONProviderError(.invalidResponse(message: "Slack event title is blank."))
            }
            incidents.append(ServiceIncident(
                id: event.id?.value,
                title: title,
                status: nil,
                impact: impact,
                summary: nil,
                url: nil,
                startedAt: nil,
                updatedAt: nil, reportedCondition: reported
            ))
        }

        return ServiceObservation(condition: .operational, activeIncidents: incidents, observedAt: date)
    }

    struct Event: Decodable {
        enum Kind: String, Decodable { case notice, maintenance, incident, outage }
        enum Status: String, Decodable { case active, scheduled, resolved, completed, cancelled }

        let id: EventID?
        let title: String
        let type: Kind
        let status: Status
    }

    // The live API sends numeric IDs. Slack's documented response also permits string IDs.
    struct EventID: Decodable {
        let value: String

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if let number = try? container.decode(Int64.self) {
                value = String(number)
            } else {
                value = try container.decode(String.self)
            }
        }
    }
}
