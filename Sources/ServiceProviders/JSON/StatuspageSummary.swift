import Foundation

/// Statuspage endpoints share a document format. The service selects its published fields.
protocol StatuspageProvider: JSONStatusProvider where Document == JSONValue {
    static var serviceID: ServiceID { get }
    init(transport: any HTTPTransport)
}

extension StatuspageProvider {
    init() { self.init(transport: URLSessionHTTPTransport()) }

    var definition: ServiceDefinition { BuiltInServiceCatalog.definition(for: Self.serviceID)! }
    var requestURL: URL { definition.statusPageURL.appendingPathComponent(StatuspageSummary.path) }

    func observation(from document: JSONValue, at date: Date) throws -> ServiceObservation {
        try StatuspageSummary(document: document, service: Self.serviceID).observation(at: date)
    }
}

struct StatuspageSummary {
    static let path = "/api/v2/summary.json"

    private let root: [String: JSONValue]
    private let service: ServiceID

    init(document: JSONValue, service: ServiceID) throws {
        guard case .object(let root) = document else {
            throw JSONProviderError(.invalidResponse(message: "Expected a status summary object."))
        }
        self.root = root
        self.service = service
    }

    func observation(at date: Date) throws -> ServiceObservation {
        let events = try records("incidents", required: service != .openai)
        let incidents = try events.enumerated().compactMap { try incident($0.element, index: $0.offset) }
        return try observation(condition: pageCondition(), incidents: incidents, at: date)
    }

    /// Manifest-backed summaries supply the page indicator and incident fields from their JSON pointers.
    func observation(condition: ServiceCondition, incidents: [ServiceIncident], at date: Date) throws -> ServiceObservation {
        let work = try records("scheduled_maintenances", required: requiresMaintenance, nullable: typedIncidents)
        let maintenance = try work.enumerated().compactMap { try maintenanceEvent($0.element, index: $0.offset) }
        let components = try records("components", required: service == .bigcommerce, nullable: service == .openai)
        let (services, regions) = try affectedComponents(in: components)
        return ServiceObservation(condition: condition, activeIncidents: incidents + maintenance, observedAt: date,
                                  affectedComponents: services.isEmpty && service != .bigcommerce ? nil : services,
                                  regionalComponents: regions)
    }

    private func records(_ key: String, required: Bool, nullable: Bool = false) throws -> [JSONValue] {
        guard let value = root[key] else {
            if required { throw JSONProviderError(.missingField(name: "/\(key)")) }
            return []
        }
        if nullable && value == .null { return [] }
        guard case .array(let records) = value else { throw invalid("/\(key)") }
        return records
    }

    private func pageCondition() throws -> ServiceCondition {
        guard case .object(let status) = root["status"], let indicator = status["indicator"]?.stringValue else {
            throw JSONProviderError(.missingField(name: "/status/indicator"))
        }
        switch indicator {
        case "none": return .operational
        case "maintenance": return .maintenance
        case "minor": return .degradedPerformance
        case "major", "critical":
            if usesDetailedSummary && status["description"]?.stringValue == "Partial System Outage" {
                return .partialOutage
            }
            return .majorOutage
        default: throw JSONProviderError(.unrecognizedStatus(field: "/status/indicator", value: indicator))
        }
    }

    // These pages distinguish partial outages in the description and publish incident update times.
    private var usesDetailedSummary: Bool {
        switch service {
        case .cloudways, .hubspot, .monday, .ngrok, .register, .stripe, .vercel: true
        default: false
        }
    }

    private var typedIncidents: Bool { service == .bigcommerce || service == .openai }
    private var requiresMaintenance: Bool { service == .canva || service == .github }

    private func incident(_ record: JSONValue, index: Int) throws -> ServiceIncident? {
        let path = "/incidents/\(index)"
        guard case .object(let fields) = record else { throw invalid(path) }
        if typedIncidents { try validateIncidentFields(fields, at: path) }

        let status: IncidentStatus?
        if service == .mongodb {
            // A missing phase is valid here. Only a null resolved_at identifies an open record.
            guard let resolved = fields["resolved_at"] else {
                throw JSONProviderError(.missingField(name: "\(path)/resolved_at"))
            }
            if case .string = resolved { return nil }
            guard resolved == .null else { throw invalid("\(path)/resolved_at") }
            status = try fields["status"].map { try nativePhase($0, at: path) }
        } else {
            guard let raw = fields["status"] else { throw JSONProviderError(.missingField(name: "\(path)/status")) }
            guard let active = try activePhase(raw, at: path, collection: .incidents) else { return nil }
            status = active
        }

        let isWork = usesDetailedSummary && (status == .inProgress || status == .verifying)
        let impact = fields["impact"]?.stringValue.flatMap(IncidentImpact.init(rawValue:))
        let includeSummary = service != .mongodb && service != .canva
        return ServiceIncident(
            id: fields["id"]?.stringValue, title: try title(in: fields, at: path), status: status,
            impact: isWork ? .maintenance : impact,
            summary: includeSummary ? firstUpdate(in: fields) : nil, url: nil,
            startedAt: ServiceIncident.parseStart(fields["started_at"]?.stringValue),
            updatedAt: usesDetailedSummary ? ServiceIncident.parseStart(fields["updated_at"]?.stringValue) : nil
        )
    }

    private func maintenanceEvent(_ record: JSONValue, index: Int) throws -> ServiceIncident? {
        let path = "/scheduled_maintenances/\(index)"
        guard case .object(let fields) = record, let raw = fields["status"] else { throw invalid(path) }
        guard let status = try activePhase(raw, at: path, collection: .maintenance) else { return nil }
        return ServiceIncident(
            id: fields["id"]?.stringValue, title: try title(in: fields, at: path), status: status,
            impact: .maintenance, summary: service == .github ? firstUpdate(in: fields) : nil,
            url: nil, startedAt: maintenanceStart(in: fields), updatedAt: nil
        )
    }

    private enum Collection { case incidents, maintenance }

    private func activePhase(_ raw: JSONValue, at path: String, collection: Collection) throws -> IncidentStatus? {
        guard let value = raw.stringValue else { throw invalid("\(path)/status") }
        if ["resolved", "completed", "postmortem"].contains(value) { return nil }
        if collection == .incidents && typedIncidents { return try nativePhase(raw, at: path) }

        let isWork = collection == .maintenance
        let mixedPhases = service == .github || service == .canva
        switch value {
        case "scheduled": return isWork || !mixedPhases ? nil : .scheduled
        case "cancelled", "canceled":
            if isWork ? !mixedPhases : usesDetailedSummary { return nil }
        case "in_progress": return .inProgress
        case "verifying": return .verifying
        case "investigating", "identified", "monitoring":
            if !isWork || mixedPhases { return try nativePhase(raw, at: path) }
        default: break
        }
        throw JSONProviderError(.unrecognizedStatus(field: "\(path)/status", value: value))
    }

    private func nativePhase(_ raw: JSONValue, at path: String) throws -> IncidentStatus {
        guard let value = raw.stringValue else { throw invalid("\(path)/status") }
        guard let phase = IncidentStatus(rawValue: value) else {
            throw JSONProviderError(.unrecognizedStatus(field: "\(path)/status", value: value))
        }
        return phase
    }

    private func title(in fields: [String: JSONValue], at path: String) throws -> String {
        guard let title = fields["name"]?.stringValue,
              !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw JSONProviderError(.missingField(name: "\(path)/name"))
        }
        return title
    }

    // BigCommerce and OpenAI require string incident IDs and typed update bodies.
    private func validateIncidentFields(_ fields: [String: JSONValue], at path: String) throws {
        for key in ["id", "name", "status"] where fields[key]?.stringValue == nil {
            throw JSONProviderError(.missingField(name: "\(path)/\(key)"))
        }
        for key in ["impact", "started_at"] {
            if let value = fields[key], value != .null, value.stringValue == nil { throw invalid("\(path)/\(key)") }
        }
        if let updates = fields["incident_updates"], updates != .null {
            guard case .array(let items) = updates else { throw invalid("\(path)/incident_updates") }
            for (index, item) in items.enumerated() {
                guard case .object(let update) = item, update["body"]?.stringValue != nil else {
                    throw invalid("\(path)/incident_updates/\(index)/body")
                }
            }
        }
    }

    private func firstUpdate(in fields: [String: JSONValue]) -> String? {
        guard case .array(let updates) = fields["incident_updates"], case .object(let first) = updates.first else { return nil }
        return first["body"]?.stringValue
    }

    private func invalid(_ path: String) -> JSONProviderError {
        JSONProviderError(.invalidResponse(message: "Invalid status summary field at \(path)."))
    }

    // started_at may be the publication of a scheduled event, not the start of work.
    private func maintenanceStart(in fields: [String: JSONValue]) -> Date? {
        guard case .array(let updates) = fields["incident_updates"] else { return nil }
        return updates.compactMap { update -> Date? in
            guard case .object(let values) = update, values["status"]?.stringValue == "in_progress" else { return nil }
            return ServiceIncident.parseStart(values["display_at"]?.stringValue)
        }.min()
    }

    /// Aggregate only functional components. Keep individual regions available for inspection.
    private func affectedComponents(in records: [JSONValue]) throws -> ([AffectedServiceComponent], [AffectedServiceComponent]) {
        let geographicGroups: Set<String> = ["Africa", "Asia", "Europe", "Latin America & the Caribbean",
                                              "Middle East", "North America", "Oceania"]
        let regionalIDs = Set(records.compactMap { record -> String? in
            guard service == .cloudflare, case .object(let fields) = record, fields["group"] == .boolean(true),
                  let name = fields["name"]?.stringValue, geographicGroups.contains(name) else { return nil }
            return fields["id"]?.stringValue
        })
        var services: [AffectedServiceComponent] = []
        var regions: [AffectedServiceComponent] = []
        for (index, record) in records.enumerated() {
            let path = "/components/\(index)"
            guard case .object(let fields) = record, let state = fields["status"]?.stringValue else {
                throw JSONProviderError(.missingField(name: "\(path)/status"))
            }
            if service == .bigcommerce {
                guard case .boolean = fields["group"], fields["id"]?.stringValue != nil,
                      fields["name"]?.stringValue != nil else { throw invalid(path) }
            }
            if fields["group"] == .boolean(true) || state == "operational" { continue }
            let componentCondition: ServiceCondition
            switch state {
            case "degraded_performance": componentCondition = .degradedPerformance
            case "partial_outage": componentCondition = .partialOutage
            case "major_outage": componentCondition = .majorOutage
            case "under_maintenance": componentCondition = .maintenance
            default: throw JSONProviderError(.unrecognizedStatus(field: "\(path)/status", value: state))
            }
            guard let id = fields["id"]?.stringValue, !id.isEmpty,
                  let name = fields["name"]?.stringValue, !name.isEmpty,
                  service != .bigcommerce || !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                throw JSONProviderError(.invalidResponse(message: "Invalid component at \(path)."))
            }
            let component = AffectedServiceComponent(id: id, name: name, condition: componentCondition)
            if fields["group_id"]?.stringValue.map(regionalIDs.contains) == true ||
                (service == .ngrok && name.hasPrefix("Region - ")) {
                regions.append(component)
            } else {
                services.append(component)
            }
        }
        return (services, regions)
    }
}

struct StripeStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.stripe
    let transport: any HTTPTransport
}

struct NgrokStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.ngrok
    let transport: any HTTPTransport
}

struct CloudwaysStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.cloudways
    let transport: any HTTPTransport
}

struct MondayStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.monday
    let transport: any HTTPTransport
}

struct HubSpotStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.hubspot
    let transport: any HTTPTransport
}

struct RegisterStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.register
    let transport: any HTTPTransport
}

struct VercelStatusProvider: StatuspageProvider {
    static let serviceID = ServiceID.vercel
    let transport: any HTTPTransport
}
