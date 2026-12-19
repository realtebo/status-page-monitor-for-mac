import Foundation
import SwiftSoup

enum HTMLParsingFailure: Error, Equatable, LocalizedError, ProviderFailure, Sendable {
    case invalidSelector(String)
    case noMatchingElement(String)
    case ambiguousElement(selector: String, count: Int)
    case missingAttribute(selector: String, name: String)
    case emptyValue(String)
    case malformedDocument

    var errorDescription: String? {
        switch self {
        case .invalidSelector(let selector):
            return "The HTML selector '\(selector)' is invalid."
        case .noMatchingElement(let selector):
            return "The HTML selector '\(selector)' did not match an element."
        case .ambiguousElement(let selector, let count):
            return "The HTML selector '\(selector)' matched \(count) elements; exactly one was required."
        case .missingAttribute(let selector, let name):
            return "An element matched by '\(selector)' has no '\(name)' attribute."
        case .emptyValue(let selector):
            return "The HTML selector '\(selector)' produced an empty value."
        case .malformedDocument:
            return "The response could not be parsed as HTML."
        }
    }

    var checkFailureReason: CheckFailureReason {
        switch self {
        case .invalidSelector:
            return .invalidDefinition(message: errorDescription ?? "Invalid HTML selector.")
        case .noMatchingElement(let selector), .emptyValue(let selector):
            return .missingField(name: selector)
        case .ambiguousElement, .malformedDocument:
            return .invalidResponse(message: errorDescription ?? "Invalid HTML response.")
        case .missingAttribute(let selector, let name):
            return .missingField(name: "\(selector)[\(name)]")
        }
    }
}

enum HTMLStatusPageParser {
    static let maximumSelectorLength = 512

    static func parse(_ data: Data, baseURL: URL) throws -> Document {
        do {
            return try SwiftSoup.parseHTML(data, baseURL.absoluteString)
        } catch {
            throw HTMLParsingFailure.malformedDocument
        }
    }

    static func matchingElements(_ selector: String, in document: Document) throws -> [Element] {
        guard !selector.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              selector.count <= maximumSelectorLength else {
            throw HTMLParsingFailure.invalidSelector(selector)
        }

        do {
            return Array(try document.select(selector))
        } catch {
            throw HTMLParsingFailure.invalidSelector(selector)
        }
    }

    static func exactlyOneElement(_ selector: String, in document: Document) throws -> Element {
        let elements = try matchingElements(selector, in: document)
        guard !elements.isEmpty else {
            throw HTMLParsingFailure.noMatchingElement(selector)
        }
        guard elements.count == 1, let element = elements.first else {
            throw HTMLParsingFailure.ambiguousElement(selector: selector, count: elements.count)
        }

        return element
    }

    static func text(of element: Element, selectedBy selector: String) throws -> String {
        do {
            let value = try element.text().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else {
                throw HTMLParsingFailure.emptyValue(selector)
            }
            return value
        } catch let failure as HTMLParsingFailure {
            throw failure
        } catch {
            throw HTMLParsingFailure.malformedDocument
        }
    }

    static func attribute(
        named name: String,
        of element: Element,
        selectedBy selector: String
    ) throws -> String {
        guard element.hasAttr(name) else {
            throw HTMLParsingFailure.missingAttribute(selector: selector, name: name)
        }

        do {
            let value = try element.attr(name).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else {
                throw HTMLParsingFailure.emptyValue(selector)
            }
            return value
        } catch let failure as HTMLParsingFailure {
            throw failure
        } catch {
            throw HTMLParsingFailure.malformedDocument
        }
    }
}

extension HTMLStatusPageParser {
    static func statuspageUpdates(in document: Document, at date: Date) throws -> ServiceObservation? {
        let items = try matchingElements(".unresolved-incident", in: document)
        guard !items.isEmpty else { return nil }
        let maintenance = try items.filter {
            if $0.hasClass("impact-maintenance") { return true }
            return try $0.select(".incident-title.impact-maintenance").first() != nil
        }
        let notices = items.filter { $0.hasClass("impact-none") }
        guard !maintenance.isEmpty || notices.count == items.count else { return nil }
        let body = try exactlyOneElement("body", in: document)
        let labels = try matchingElements(".page-status .status", in: document).map { try $0.text().lowercased() }
        let condition: ServiceCondition
        if body.hasClass("status-major") || body.hasClass("status-critical") ||
            labels.contains(where: { ["major outage", "major system outage", "critical outage"].contains($0) }) {
            condition = .majorOutage
        } else if labels.contains("partial outage") || labels.contains("partial system outage") {
            condition = .partialOutage
        } else if body.hasClass("status-minor") || labels.contains("degraded performance") {
            condition = .degradedPerformance
        } else if body.hasClass("status-maintenance") || labels.contains("scheduled maintenance") {
            condition = .maintenance
        } else if body.hasClass("status-none") || labels.contains("all systems operational") {
            condition = .operational
        } else {
            return nil
        }
        let updates = try items.compactMap { item -> ServiceIncident? in
            let isMaintenance = maintenance.contains { $0 === item }
            let impact: IncidentImpact?
            if isMaintenance { impact = .maintenance }
            else if item.hasClass("impact-none") { impact = IncidentImpact.none }
            else if item.hasClass("impact-minor") { impact = .minor }
            else if item.hasClass("impact-major") { impact = .major }
            else if item.hasClass("impact-critical") { impact = .critical }
            else { impact = nil }
            let phase = try item.select(".update strong").first()?.text().lowercased()
            if isMaintenance && ["scheduled", "completed", "cancelled"].contains(phase) { return nil }
            let selector = ".incident-title .actual-title"
            guard let title = try item.select(selector).first() else {
                throw HTMLParsingFailure.noMatchingElement(selector)
            }
            let firstUpdate = try item.select(".update [data-datetime-unix]").array()
                .compactMap { try Double($0.attr("data-datetime-unix")) }.min()
            return ServiceIncident(
                id: nil, title: try text(of: title, selectedBy: selector),
                status: phase == "in progress" ? .inProgress : phase == "verifying" ? .verifying : nil,
                impact: impact, summary: nil, url: nil,
                startedAt: firstUpdate.map { Date(timeIntervalSince1970: $0 / 1000) }, updatedAt: nil
            )
        }
        return ServiceObservation(condition: condition, activeIncidents: updates, observedAt: date,
                                  rankIncidentsByImpact: true)
    }
}
