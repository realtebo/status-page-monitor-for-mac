import Foundation

struct BigCommerceStatusProvider: StatusProvider {
    private static let summaryURL = URL(string: "https://status.bigcommerce.com/api/v2/summary.json")!
    private let transport: any HTTPTransport
    var definition: ServiceDefinition { BuiltInServiceCatalog.definition(for: .bigcommerce)! }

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
            let summary = try decoder.decode(BigCommerceSummary.self, from: response.body)
            return .observed(try summary.observation(at: date))
        } catch let failure as any ProviderFailure {
            return .failed(failure.checkFailure(at: date))
        } catch DecodingError.keyNotFound(let key, let context) {
            let path = "/" + (context.codingPath + [key]).map(\.stringValue).joined(separator: "/")
            return .failed(CheckFailure(reason: .missingField(name: path), attemptedAt: date))
        } catch {
            return .failed(CheckFailure(reason: .invalidResponse(message: error.localizedDescription), attemptedAt: date))
        }
    }
}

private struct BigCommerceSummary: Decodable {
    let status: Status
    let components: [Component]
    let incidents: [Incident]

    struct Status: Decodable { let indicator: String }
    struct Component: Decodable {
        let id: String
        let name: String
        let group: Bool
        let status: String
    }
    struct Incident: Decodable {
        struct Update: Decodable { let body: String }
        let id: String
        let name: String
        let status: String
        let impact: IncidentImpact?
        let incidentUpdates: [Update]?
    }

    func observation(at date: Date) throws -> ServiceObservation {
        let overall: ServiceCondition
        switch status.indicator {
        case "none": overall = .operational
        case "maintenance": overall = .maintenance
        case "minor": overall = .degradedPerformance
        case "major", "critical": overall = .majorOutage
        default: throw BigCommerceResponseError(.unrecognizedStatus(field: "/status/indicator", value: status.indicator))
        }

        var affected: [AffectedServiceComponent] = []
        for (index, component) in components.enumerated() where !component.group {
            let condition: ServiceCondition
            switch component.status {
            case "operational": continue
            case "under_maintenance": condition = .maintenance
            case "degraded_performance": condition = .degradedPerformance
            case "partial_outage": condition = .partialOutage
            case "major_outage": condition = .majorOutage
            default:
                throw BigCommerceResponseError(.unrecognizedStatus(field: "/components/\(index)/status", value: component.status))
            }
            guard !component.id.isEmpty, !component.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BigCommerceResponseError(.invalidResponse(message: "Empty BigCommerce component ID or name at /components/\(index)."))
            }
            affected.append(AffectedServiceComponent(id: component.id, name: component.name, condition: condition))
        }

        var open: [ServiceIncident] = []
        for (index, incident) in incidents.enumerated() {
            if incident.status == "resolved" || incident.status == "postmortem" { continue }
            guard let lifecycle = IncidentStatus(rawValue: incident.status) else {
                throw BigCommerceResponseError(.unrecognizedStatus(field: "/incidents/\(index)/status", value: incident.status))
            }
            guard !incident.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw BigCommerceResponseError(.invalidResponse(message: "Empty BigCommerce incident name at /incidents/\(index)/name."))
            }
            open.append(ServiceIncident(id: incident.id, title: incident.name, status: lifecycle, impact: incident.impact,
                                        summary: incident.incidentUpdates?.first?.body, url: nil, startedAt: nil, updatedAt: nil))
        }

        let reported = Set(affected.map(\.condition) + [overall])
        let condition: ServiceCondition
        if reported.contains(.majorOutage) { condition = .majorOutage }
        else if reported.contains(.partialOutage) { condition = .partialOutage }
        else if reported.contains(.degradedPerformance) { condition = .degradedPerformance }
        else if reported.contains(.maintenance) { condition = .maintenance }
        else { condition = overall }

        return ServiceObservation(condition: condition, activeIncidents: open, observedAt: date, affectedComponents: affected)
    }
}

private struct BigCommerceResponseError: ProviderFailure {
    let checkFailureReason: CheckFailureReason
    init(_ reason: CheckFailureReason) { checkFailureReason = reason }
}
