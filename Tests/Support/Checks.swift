import Foundation

// One failing assertion must not prevent unrelated cases from running.
final class Checks {
    private var passed = 0
    private var failures = [String]()
    private var group = ""

    func run(_ name: String, _ body: () throws -> Void) {
        group = name
        do { try body() }
        catch { failures.append("\(name) — \(error)") }
    }

    func check(_ condition: Bool, _ name: String, file: String = #fileID, line: Int = #line) {
        if condition { passed += 1 }
        else { failures.append("\(group) — \(name) (\(file):\(line))") }
    }

    // Stop only the current case if a prerequisite for the next checks is missing.
    struct Missing: Error, CustomStringConvertible { let description: String }

    func require<T>(_ value: T?, _ description: String, file: String = #fileID, line: Int = #line) throws -> T {
        guard let value else { throw Missing(description: "\(description) (\(file):\(line))") }
        return value
    }

    func withStore(_ body: (UserDefaults) throws -> Void) throws {
        let domain = "Mori.Tests." + UUID().uuidString
        let store = try require(UserDefaults(suiteName: domain), "isolated defaults")
        defer { store.removePersistentDomain(forName: domain) }
        try body(store)
    }

    func finish(_ name: String) -> Never {
        for failure in failures { print("FAIL", failure) }
        print("\(name) — \(passed) passed, \(failures.count) failed")
        exit(failures.isEmpty ? 0 : 1)
    }
}
