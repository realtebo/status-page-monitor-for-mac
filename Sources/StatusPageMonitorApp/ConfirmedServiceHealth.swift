import Foundation

enum CheckSource {
    case automatic, manual
}

enum HealthTransition {
    case incident, recovery
}

struct ServiceHealthPeriod: Equatable {
    enum State { case up, down, degraded, maintenance }
    let state: State
    let startedAt: Date
}

/// The latest attempt stays separate from the last usable observation.
struct ServiceReading {
    let result: ProviderCheckResult?
    let unconfirmedAttempt: ProviderCheckResult?

    init(attempt: ProviderCheckResult?, lastConfirmed: ServiceObservation?) {
        if case .observed(let current) = attempt, current.isConfirmed {
            result = attempt
            unconfirmedAttempt = nil
        } else if let lastConfirmed {
            result = .observed(lastConfirmed)
            unconfirmedAttempt = attempt
        } else {
            result = attempt
            unconfirmedAttempt = nil
        }
    }
}

/// A failed check cannot start or end a confirmed health period.
struct ConfirmedServiceHealth {
    private static let periodsKey = "monitor.confirmedHealthPeriods"
    private let defaults: UserDefaults
    private static let observationKey = "monitor.confirmedObservation.v1."
    private var observations: [ServiceID: ServiceObservation] = [:]
    private let legacyHealth: [String: Bool]
    // The menu uses the last KO as the recovery boundary. Store actual OK checks separately.
    private var up: [String: Date]
    private var firstOK: [String: Date]
    private var lastOK: [String: Date]
    private var firstKO: [String: Date]
    private var lastKO: [String: Date]
    private var maintenanceStart: [String: Date] = [:]
    private var degradedStart: [String: Date] = [:]

    init(defaults: UserDefaults) {
        self.defaults = defaults
        for service in BuiltInServiceCatalog.definitions {
            guard let data = defaults.data(forKey: Self.observationKey + service.id.rawValue) else { continue }
            do {
                let observation = try JSONDecoder().decode(ServiceObservation.self, from: data)
                if observation.isConfirmed { observations[service.id] = observation }
            } catch {
                NSLog("Unreadable observation for %@", service.id.rawValue)
            }
        }
        legacyHealth = defaults.dictionary(forKey: "monitor.confirmedServiceHealth") as? [String: Bool] ?? [:]
        let legacyOK = defaults.dictionary(forKey: "monitor.lastOperationalAt") as? [String: Double] ?? [:]
        lastOK = legacyOK.mapValues(Date.init(timeIntervalSince1970:))
        firstOK = [:]
        if let saved = defaults.dictionary(forKey: Self.periodsKey) as? [String: [String: Date]] {
            maintenanceStart = saved["maintenance"] ?? [:]
            degradedStart = saved["degraded"] ?? [:]
            up = saved["up"] ?? [:]
            firstKO = saved["down"] ?? [:]
            lastKO = saved["lastKO"] ?? [:]
            firstOK = saved["firstOK"] ?? [:]
            if let savedOK = saved["lastOK"] { lastOK = savedOK }
        } else {
            let legacyIssue = defaults.dictionary(forKey: "monitor.firstObservedIssueAt") as? [String: Date] ?? [:]
            up = [:]
            firstKO = [:]
            lastKO = [:]
            for (key, operational) in legacyHealth {
                let knownOK = lastOK[key]
                if operational {
                    up[key] = knownOK
                    firstOK[key] = knownOK
                } else if let issue = legacyIssue[key], knownOK.map({ $0 < issue }) != false {
                    // A recovery after this incident invalidates its old start date.
                    firstKO[key] = issue
                }
            }
        }
    }

    func reading(for id: ServiceID, attempt: ProviderCheckResult?) -> ServiceReading {
        ServiceReading(attempt: attempt, lastConfirmed: observations[id])
    }

    func isOperational(_ id: ServiceID) -> Bool? {
        if up[id.rawValue] != nil { return true }
        if firstKO[id.rawValue] != nil { return false }
        return legacyHealth[id.rawValue]
    }

    func period(for id: ServiceID, result: ProviderCheckResult) -> ServiceHealthPeriod? {
        guard case .observed(let observation) = result, observation.isConfirmed else { return nil }
        if observation.condition == .maintenance {
            guard let start = maintenanceStart[id.rawValue] else { return nil }
            return ServiceHealthPeriod(state: .maintenance, startedAt: start)
        }
        if observation.isDegraded {
            guard let start = degradedStart[id.rawValue] else { return nil }
            return ServiceHealthPeriod(state: .degraded, startedAt: start)
        }
        let operational = observation.isOperational
        guard maintenanceStart[id.rawValue] == nil, degradedStart[id.rawValue] == nil, operational == isOperational(id),
              let start = (operational ? up : firstKO)[id.rawValue] else { return nil }
        return ServiceHealthPeriod(state: operational ? .up : .down, startedAt: start)
    }

    mutating func record(_ result: ProviderCheckResult, for id: ServiceID, source: CheckSource) -> HealthTransition? {
        guard case .observed(let observation) = result, observation.isConfirmed else { return nil }
        let key = id.rawValue
        observations[id] = observation
        do {
            defaults.set(try JSONEncoder().encode(observation), forKey: Self.observationKey + key)
        } catch {
            NSLog("Could not save confirmed observation for %@", key)
        }
        let operational = observation.isOperational
        let previous = isOperational(id)
        let endedMaintenance = Self.updatePeriod(&maintenanceStart, for: key, active: observation.condition == .maintenance,
                                                 at: observation.observedAt)
        let endedDegradation = Self.updatePeriod(&degradedStart, for: key, active: observation.isDegraded,
                                                 at: observation.observedAt)
        let changedPeriod = endedMaintenance || endedDegradation

        if operational {
            if changedPeriod || up[key] == nil {
                up[key] = changedPeriod ? observation.observedAt : (lastKO[key] ?? observation.observedAt)
                firstOK[key] = observation.observedAt
            } else if firstOK[key] == nil {
                // Older builds only stored the display boundary, which could be a KO.
                firstOK[key] = observation.observedAt
            }
            lastOK[key] = observation.observedAt
        } else {
            if changedPeriod || previous != false || firstKO[key] == nil { firstKO[key] = observation.observedAt }
            up.removeValue(forKey: key)
            lastKO[key] = observation.observedAt
        }
        defaults.set(["up": up, "firstOK": firstOK, "lastOK": lastOK, "down": firstKO,
                      "lastKO": lastKO, "maintenance": maintenanceStart, "degraded": degradedStart], forKey: Self.periodsKey)
        guard source == .automatic, let previous, previous != operational else { return nil }
        return operational ? .recovery : .incident
    }

    /// Returns true if this observation ends a previously recorded period.
    private static func updatePeriod(_ starts: inout [String: Date], for key: String, active: Bool, at date: Date) -> Bool {
        guard active else { return starts.removeValue(forKey: key) != nil }
        if starts[key] == nil { starts[key] = date }
        return false
    }
}
