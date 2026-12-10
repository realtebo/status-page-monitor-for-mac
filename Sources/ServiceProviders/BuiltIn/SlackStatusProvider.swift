import Foundation

struct SlackStatusProvider: StatusProvider {
    private static let currentURL = URL(string: "https://slack-status.com/api/v2.0.0/current")!

    private let transport: any HTTPTransport
    var definition: ServiceDefinition { BuiltInServiceCatalog.definition(for: .slack)! }

    init(transport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    func check(at date: Date) async -> ProviderCheckResult {
        do {
            let response = try await transport.get(Self.currentURL)
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let current = try decoder.decode(SlackCurrentStatus.self, from: response.body)
            return current.result(at: date)
        } catch let failure as any ProviderFailure {
            return .failed(failure.checkFailure(at: date))
        } catch DecodingError.dataCorrupted(let context) {
            return .failed(CheckFailure(reason: .invalidResponse(message: context.debugDescription), attemptedAt: date))
        } catch {
            return .failed(CheckFailure(reason: .invalidResponse(message: error.localizedDescription), attemptedAt: date))
        }
    }
}

private struct SlackCurrentStatus: Decodable {
    let status: String
    let activeIncidents: [Event]

    func result(at date: Date) -> ProviderCheckResult {
        let openEvents = activeIncidents.filter { $0.status == .active || $0.status == .scheduled }
        switch status {
        case "ok" where activeIncidents.isEmpty, "active" where !openEvents.isEmpty:
            break
        case "ok", "active":
            return .failed(CheckFailure(reason: .invalidResponse(message: "Slack status and active_incidents disagree."), attemptedAt: date))
        default:
            return .failed(CheckFailure(reason: .unrecognizedStatus(field: "/status", value: status), attemptedAt: date))
        }

        var incidents: [ServiceIncident] = []
        var condition = ServiceCondition.operational
        for event in openEvents {
            let kind = event.status == .scheduled ? .maintenance : event.type
            switch kind {
            case .notice:
                continue
            case .maintenance:
                if condition == .operational { condition = .maintenance }
            case .incident:
                if condition != .majorOutage { condition = .partialOutage }
            case .outage:
                condition = .majorOutage
            }

            let title = event.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                return .failed(CheckFailure(reason: .invalidResponse(message: "Slack event title is blank."), attemptedAt: date))
            }
            incidents.append(ServiceIncident(
                id: event.id?.value,
                title: title,
                status: event.status == .scheduled ? .scheduled : nil,
                impact: kind == .maintenance ? .maintenance : nil,
                summary: nil,
                url: nil,
                startedAt: nil,
                updatedAt: nil
            ))
        }

        return .observed(ServiceObservation(
            condition: condition,
            activeIncidents: incidents,
            observedAt: date,
            providerReportsHealthy: condition == .operational || condition == .maintenance
        ))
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
