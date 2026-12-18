import Foundation

struct OpenAIStatusProvider: StatusProvider {
    private static let summaryURL = URL(string: "https://status.openai.com/api/v2/summary.json")!
    private let transport: any HTTPTransport
    var definition: ServiceDefinition { BuiltInServiceCatalog.definition(for: .openai)! }

    init(transport: any HTTPTransport = URLSessionHTTPTransport()) {
        self.transport = transport
    }

    func check(at date: Date) async -> ProviderCheckResult {
        do {
            let response = try await transport.get(Self.summaryURL)
            guard response.body.count <= HTTPResponseLimits.maximumBodyBytes else {
                throw JSONResponseParserError.responseTooLarge(maximumBytes: HTTPResponseLimits.maximumBodyBytes)
            }
            let decoder = JSONDecoder()
            decoder.keyDecodingStrategy = .convertFromSnakeCase
            let summary = try decoder.decode(OpenAISummary.self, from: response.body)
            return .observed(try summary.observation(at: date))
        } catch let failure as any ProviderFailure {
            return .failed(failure.checkFailure(at: date))
        } catch {
            return .failed(CheckFailure(reason: .invalidResponse(message: error.localizedDescription), attemptedAt: date))
        }
    }
}

private struct OpenAISummary: Decodable {
    struct Status: Decodable { let indicator: IncidentImpact }
    struct Incident: Decodable {
        struct Update: Decodable { let body: String }
        let id: String
        let name: String
        let status: String
        let impact: IncidentImpact
        let incidentUpdates: [Update]?
    }

    let status: Status
    let incidents: [Incident]

    private enum CodingKeys: CodingKey { case status, incidents }

    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        status = try fields.decode(Status.self, forKey: .status)
        incidents = fields.contains(.incidents) ? try fields.decode([Incident].self, forKey: .incidents) : []
    }

    func observation(at date: Date) throws -> ServiceObservation {
        let condition: ServiceCondition = switch status.indicator {
        case .none: .operational
        case .minor: .degradedPerformance
        case .major, .critical: .majorOutage
        case .maintenance: .maintenance
        }

        var active: [ServiceIncident] = []
        for (index, incident) in incidents.enumerated() {
            if ["resolved", "postmortem", "completed"].contains(incident.status) { continue }
            guard let phase = IncidentStatus(rawValue: incident.status) else {
                throw OpenAISummaryError(checkFailureReason: .unrecognizedStatus(field: "/incidents/\(index)/status", value: incident.status))
            }
            guard !incident.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw OpenAISummaryError(checkFailureReason: .missingField(name: "/incidents/\(index)/name"))
            }
            active.append(ServiceIncident(id: incident.id, title: incident.name, status: phase,
                                          impact: incident.impact, summary: incident.incidentUpdates?.first?.body,
                                          url: nil, startedAt: nil, updatedAt: nil))
        }

        let operational = condition == .operational && active.allSatisfy { $0.impact == IncidentImpact.none }
        return ServiceObservation(
            condition: condition, activeIncidents: active, observedAt: date,
            providerReportsHealthy: operational, rankIncidentsByImpact: true
        )
    }
}

private struct OpenAISummaryError: ProviderFailure {
    let checkFailureReason: CheckFailureReason
}
