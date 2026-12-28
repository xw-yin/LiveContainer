import Foundation

@main
struct LCAppGridOrderTests {
    struct App {
        let id: String
        let name: String
        let launched: Date?
        let installed: Date?
    }

    static func main() {
        let suite = "GridTests-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let primary = LCAppGridOrder(hidden: false, defaults: defaults, canWrite: true)
        let hidden = LCAppGridOrder(hidden: true, defaults: defaults, canWrite: true)
        let reader = LCAppGridOrder(hidden: false, defaults: defaults, canWrite: false)
        let early = Date(timeIntervalSince1970: 10)
        let late = Date(timeIntervalSince1970: 20)
        let apps = [App(id: "b", name: "App 10", launched: nil, installed: early),
                    App(id: "a", name: "App 2", launched: late, installed: nil),
                    App(id: "c", name: "Z", launched: early, installed: late)]
        func ids(_ order: LCAppGridOrder, _ items: [App]) -> [String] {
            order.ordered(items, id: \.id, name: \.name, launched: \.launched, installed: \.installed).map(\.id)
        }

        defaults.set(["c", "h", "a", "b"], forKey: "LCCustomSortOrder")
        precondition(ids(primary, apps) == ["c", "a", "b"])
        hidden.saveManualOrder(["h", "i"])
        for (mode, expected): (LCAppGridOrder.Sort, [String]) in [
            (.defaultOrder, ["b", "a", "c"]), (.alphabetical, ["a", "b", "c"]),
            (.reverseAlphabetical, ["c", "b", "a"]), (.lastLaunched, ["a", "c", "b"]),
            (.installationDate, ["c", "b", "a"]), (.custom, ["c", "a", "b"])
        ] {
            primary.select(mode)
            precondition(ids(primary, apps) == expected && ids(reader, apps) == expected)
        }
        primary.select(.alphabetical)
        primary.saveManualOrder(["b", "c", "a"])
        reader.saveManualOrder(["a"])
        reader.select(.defaultOrder)
        precondition(primary.sort == .custom && ids(reader, apps) == ["b", "c", "a"])
        precondition(defaults.stringArray(forKey: "LCHiddenAppGridOrder") == ["h", "i"])
        precondition(ids(primary, [apps[0], apps[1]]) == ["b", "a"])
        precondition(ids(primary, apps) == ["b", "a", "c"])
        print("Grid sorting and manual order tests passed")
    }
}
