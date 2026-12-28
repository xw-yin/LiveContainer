import Foundation

struct LCAppGridOrder {
    enum Sort: String, CaseIterable {
        case defaultOrder = "default"
        case alphabetical
        case reverseAlphabetical = "reverse_alphabetical"
        case lastLaunched = "last_launched"
        case installationDate
        case custom
    }

    private static let sortKey = "LCAppSortType"

    var sort: Sort {
        guard let value = defaults.string(forKey: Self.sortKey) else { return .custom }
        return Sort(rawValue: value) ?? .custom
    }

    func select(_ sort: Sort) {
        guard canWrite else { return }
        defaults.set(sort.rawValue, forKey: Self.sortKey)
    }

    func ordered<T>(_ apps: [T], id: (T) -> String, name: (T) -> String,
                    launched: (T) -> Date?, installed: (T) -> Date?) -> [T] {
        let mode = sort
        switch mode {
        case .defaultOrder:
            return apps
        case .custom:
            return restore(apps, id: id)
        case .alphabetical, .reverseAlphabetical:
            let direction: ComparisonResult = mode == .alphabetical ? .orderedAscending : .orderedDescending
            return apps.sorted { name($0).localizedStandardCompare(name($1)) == direction }
        case .lastLaunched, .installationDate:
            func date(_ app: T) -> Date {
                (mode == .lastLaunched ? launched(app) : installed(app)) ?? .distantPast
            }
            return apps.sorted { date($0) > date($1) }
        }
    }

    let hidden: Bool
    let defaults: UserDefaults
    let canWrite: Bool

    private var key: String {
        hidden ? "LCHiddenAppGridOrder" : "LCAppGridOrder"
    }

    // Distinguish separate installations of the same bundle.
    static func identifier(bundleID: String, relativePath: String) -> String {
        "\(bundleID):\(relativePath)"
    }

    func saveManualOrder(_ identifiers: [String]) {
        guard canWrite else { return }
        save(identifiers)
        select(.custom)
    }

    private func restore<T>(_ apps: [T], id: (T) -> String) -> [T] {
        let saved = defaults.stringArray(forKey: key)
        // Older list builds stored visible and hidden identifiers in a single array.
        let manual = saved ?? defaults.stringArray(forKey: "LCCustomSortOrder")
        let result = manual.map { arrange(apps, id: id, order: $0) } ?? apps
        if canWrite {
            let identifiers = result.map(id)
            if identifiers != saved { save(identifiers) }
        }
        return result
    }

    // Other instances and the share extension may see only a subset of the grid.
    private func save(_ identifiers: [String]) {
        guard canWrite else { return }
        defaults.set(identifiers, forKey: key)
    }

    private func arrange<T>(_ apps: [T], id: (T) -> String, order: [String]) -> [T] {
        var remaining = Dictionary(grouping: apps, by: id)
        var result = order.flatMap { remaining.removeValue(forKey: $0) ?? [] }
        result.append(contentsOf: apps.filter { remaining[id($0)] != nil })
        return result
    }
}
