import Foundation

struct JSONManifestStatusProvider: JSONStatusProvider {
    private let manifest: ProviderManifest
    private let check: JSONProviderCheck
    let transport: any HTTPTransport

    var definition: ServiceDefinition { manifest.service }

    init(manifestData: Data, transport: any HTTPTransport) throws {
        try self.init(manifest: ProviderManifestDecoder.decode(manifestData), transport: transport)
    }

    init(manifest: ProviderManifest, transport: any HTTPTransport) throws {
        guard case .json(let check) = manifest.check else {
            throw JSONManifestEvaluationFailure.requiresJSONCheck
        }

        self.manifest = manifest
        self.check = check
        self.transport = transport
    }

    var requestURL: URL { check.requestURL }

    func observation(from document: JSONValue, at date: Date) throws -> ServiceObservation {
        let condition = try mappedValue(check.condition, in: document, field: "check.json.condition")
        if definition.id == .meilisearch, case .object(let root) = document, let included = root["included"] {
            return try meilisearchObservation(included, condition: condition, at: date)
        }
        let incidents = try activeIncidents(from: check.incidents, in: document)
        if requestURL.path == StatuspageSummary.path {
            let summary = try StatuspageSummary(document: document, service: definition.id)
            return try summary.observation(condition: condition, incidents: incidents, at: date)
        }
        return ServiceObservation(condition: condition, activeIncidents: incidents, observedAt: date)
    }

    // Meilisearch returns current resources and historical reports together.
    private func meilisearchObservation(_ included: JSONValue, condition: ServiceCondition, at date: Date) throws -> ServiceObservation {
        guard case .array(let records) = included else { throw JSONManifestEvaluationFailure.invalidField("/included") }
        var events: [ServiceIncident] = []
        var components: [AffectedServiceComponent] = []
        var locations: [AffectedServiceComponent] = []
        for (index, record) in records.enumerated() {
            let path = "/included/\(index)"
            guard case .object(let item) = record, let type = item["type"]?.stringValue else {
                throw JSONManifestEvaluationFailure.invalidField(path)
            }
            guard type == "status_report" || type == "status_page_resource" else { continue }
            guard case .object(let fields) = item["attributes"], let id = item["id"]?.stringValue else {
                throw JSONManifestEvaluationFailure.invalidField(path)
            }
            if type == "status_page_resource" {
                guard let name = fields["public_name"]?.stringValue, let state = fields["status"]?.stringValue,
                      let level = check.condition.values[state] else {
                    throw JSONManifestEvaluationFailure.invalidField(path)
                }
                if level == .operational { continue }
                let resource = AffectedServiceComponent(id: id, name: name, condition: level)
                if name.hasSuffix(" Cluster") { locations.append(resource) }
                else { components.append(resource) }
                continue
            }
            let state = fields["aggregate_state"]?.stringValue
            if state == "resolved" || state == "scheduled" { continue }
            guard let start = ServiceIncident.parseStart(fields["starts_at"]?.stringValue) else {
                throw JSONManifestEvaluationFailure.invalidField("\(path)/attributes/starts_at")
            }
            if start > date { continue }
            if let end = fields["ends_at"], end != .null {
                guard let endDate = ServiceIncident.parseStart(end.stringValue) else {
                    throw JSONManifestEvaluationFailure.invalidField("\(path)/attributes/ends_at")
                }
                if endDate <= date { continue }
            }
            guard let title = fields["title"]?.stringValue, !title.isEmpty else {
                throw JSONManifestEvaluationFailure.invalidField("\(path)/attributes/title")
            }
            let work = fields["report_type"]?.stringValue == "maintenance"
            let reported = state.flatMap { check.condition.values[$0] }
            events.append(ServiceIncident(id: id, title: title, status: nil,
                impact: work ? .maintenance : nil, summary: nil, url: nil, startedAt: start, updatedAt: nil,
                reportedCondition: reported))
        }
        return ServiceObservation(condition: condition, activeIncidents: events, observedAt: date,
                                  affectedComponents: components.isEmpty ? nil : components, regionalComponents: locations)
    }

    private func activeIncidents(
        from collection: JSONIncidentCollection?,
        in document: JSONValue
    ) throws -> [ServiceIncident] {
        guard let collection else { return [] }

        let field = "check.json.incidents.pointer (\(collection.pointer.rawValue))"
        guard let value = collection.pointer.value(in: document) else {
            throw JSONManifestEvaluationFailure.missingField(field)
        }
        guard case .array(let values) = value else {
            throw JSONManifestEvaluationFailure.invalidField(field)
        }

        return try values.enumerated().compactMap { index, value in
            if try isTerminalIncident(value, collection: collection, index: index) {
                return nil
            }
            return try activeIncident(from: value, collection: collection, index: index)
        }
    }

    private func isTerminalIncident(
        _ value: JSONValue,
        collection: JSONIncidentCollection,
        index: Int
    ) throws -> Bool {
        guard let statusMapping = collection.status else { return false }
        let status = try requiredString(
            at: statusMapping.pointer,
            in: value,
            field: "check.json.incidents[\(index)].status"
        )

        return ["resolved", "completed", "postmortem", "scheduled", "cancelled", "canceled"].contains(status)
    }

    private func activeIncident(
        from value: JSONValue,
        collection: JSONIncidentCollection,
        index: Int
    ) throws -> ServiceIncident {
        let prefix = "check.json.incidents[\(index)]"
        let id = try optionalString(
            at: collection.idPointer,
            in: value,
            field: "\(prefix).idPointer"
        )
        let title = try requiredString(
            at: collection.titlePointer,
            in: value,
            field: "\(prefix).titlePointer"
        )
        let status = try optionalMappedValue(
            collection.status,
            in: value,
            field: "\(prefix).status"
        )
        let impact = collection.impact?.mappedValue(in: value)
        let summary = try optionalString(
            at: collection.summaryPointer,
            in: value,
            field: "\(prefix).summaryPointer"
        )
        let url = try incidentURL(
            at: collection.urlPointer,
            in: value,
            field: "\(prefix).urlPointer"
        )
        let startedAt = try incidentDate(
            at: collection.startedAtPointer,
            in: value,
            field: "\(prefix).startedAtPointer"
        )
        let updatedAt = try incidentDate(
            at: collection.updatedAtPointer,
            in: value,
            field: "\(prefix).updatedAtPointer"
        )

        return ServiceIncident(
            id: id,
            title: title,
            status: status,
            impact: impact,
            summary: summary,
            url: url,
            startedAt: startedAt,
            updatedAt: updatedAt
        )
    }

    private func mappedValue<Value: Equatable & Sendable>(
        _ mapping: JSONValueMapping<Value>,
        in document: JSONValue,
        field: String
    ) throws -> Value {
        let sourceValue = try requiredString(
            at: mapping.pointer,
            in: document,
            field: "\(field).pointer (\(mapping.pointer.rawValue))"
        )
        guard let mappedValue = mapping.values[sourceValue] else {
            throw JSONManifestEvaluationFailure.unrecognizedStatus(
                field: mapping.pointer.rawValue,
                value: sourceValue
            )
        }

        return mappedValue
    }

    private func optionalMappedValue<Value: Equatable & Sendable>(
        _ mapping: JSONValueMapping<Value>?,
        in document: JSONValue,
        field: String
    ) throws -> Value? {
        guard let mapping else { return nil }
        return try mappedValue(mapping, in: document, field: field)
    }

    private func requiredString(
        at pointer: JSONPointer,
        in document: JSONValue,
        field: String
    ) throws -> String {
        guard let value = pointer.value(in: document) else {
            throw JSONManifestEvaluationFailure.missingField(field)
        }
        guard let string = value.stringValue else {
            throw JSONManifestEvaluationFailure.invalidField(field)
        }
        guard !string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw JSONManifestEvaluationFailure.invalidField(field)
        }

        return string
    }

    private func optionalString(
        at pointer: JSONPointer?,
        in document: JSONValue,
        field: String
    ) throws -> String? {
        guard let pointer else { return nil }
        return try requiredString(at: pointer, in: document, field: field)
    }

    private func incidentURL(
        at pointer: JSONPointer?,
        in document: JSONValue,
        field: String
    ) throws -> URL? {
        guard let rawURL = try optionalString(at: pointer, in: document, field: field) else { return nil }
        guard let url = URL(string: rawURL), ProviderURLPolicy.isAllowedHTTPSURL(url) else {
            throw JSONManifestEvaluationFailure.invalidField(field)
        }

        return url
    }

    private func incidentDate(
        at pointer: JSONPointer?,
        in document: JSONValue,
        field: String
    ) throws -> Date? {
        guard let rawDate = try optionalString(at: pointer, in: document, field: field) else { return nil }

        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: rawDate) {
            return date
        }

        formatter.formatOptions = [.withInternetDateTime]
        guard let date = formatter.date(from: rawDate) else {
            throw JSONManifestEvaluationFailure.invalidField(field)
        }

        return date
    }
}

private enum JSONManifestEvaluationFailure: Error, Equatable, LocalizedError, ProviderFailure, Sendable {
    case requiresJSONCheck
    case missingField(String)
    case invalidField(String)
    case unrecognizedStatus(field: String, value: String)

    var errorDescription: String? {
        switch self {
        case .requiresJSONCheck:
            return "This provider requires a JSON manifest check."
        case .missingField(let field):
            return "The response is missing required field '\(field)'."
        case .invalidField(let field):
            return "The response field '\(field)' has an invalid value or type."
        case .unrecognizedStatus(let field, let value):
            return "The status value '\(value)' at '\(field)' is not mapped by the manifest."
        }
    }

    var checkFailureReason: CheckFailureReason {
        switch self {
        case .requiresJSONCheck:
            return .invalidDefinition(message: errorDescription ?? "A JSON check is required.")
        case .missingField(let field):
            return .missingField(name: field)
        case .invalidField(let field):
            return .invalidResponse(message: errorDescription ?? "Invalid response field '\(field)'.")
        case .unrecognizedStatus(let field, let value):
            return .unrecognizedStatus(field: field, value: value)
        }
    }
}
