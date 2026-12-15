import Darwin
import Foundation

/// Xcode's simctl, with fixed arguments and ids checked first. Removals only ever run
/// `/usr/bin/xcrun simctl delete <udid>` or `simctl runtime delete <id>`. Tests pass a fake `run`.
struct Simctl {
    static let xcrun = "/usr/bin/xcrun"
    static let idPattern = #"\A[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}\z"#

    var run: ([String]) -> SafeGit.Result?

    static let system = Simctl { args in
        let p = Process()
        p.executableURL = URL(fileURLWithPath: xcrun)
        p.arguments = ["simctl"] + args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return nil }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        return SafeGit.Result(status: p.terminationStatus, output: String(decoding: data, as: UTF8.self))
    }

    static func isID(_ id: String) -> Bool { id.range(of: idPattern, options: .regularExpression) != nil }

    struct Failed: Error, CustomStringConvertible {
        var description: String
    }

    func devices() -> DiskSpace.SimDevices? {
        guard let r = run(["list", "-j", "devices"]), r.status == 0 else { return nil }
        return try? JSONDecoder().decode(DiskSpace.SimDevices.self, from: Data(r.output.utf8))
    }

    func runtimes() -> [DiskSpace.SimRuntime]? {
        guard let r = run(["runtime", "list", "-j"]), r.status == 0,
              let byID = try? JSONDecoder().decode([String: DiskSpace.SimRuntime].self, from: Data(r.output.utf8)) else { return nil }
        return byID.values.sorted { $0.identifier < $1.identifier }
    }

    func deleteDevice(_ udid: String) throws {
        guard Self.isID(udid) else { throw Failed(description: "not a simulator id") }
        guard run(["delete", udid])?.status == 0 else { throw Failed(description: "simctl couldn't delete it") }
    }

    func deleteRuntime(_ id: String) throws {
        guard Self.isID(id) else { throw Failed(description: "not a runtime id") }
        guard run(["runtime", "delete", id])?.status == 0 else { throw Failed(description: "simctl couldn't delete it") }
    }
}

extension DiskSpace.Removal {
    var isSimctl: Bool {
        switch self {
        case .simulator, .runtime: true
        default: false
        }
    }
}

extension DiskSpace {
    struct SimDevice: Decodable, Equatable {
        var udid: String
        var name: String
        var state: String
        var isAvailable: Bool?
        var lastUsedAt: String?
    }

    struct SimDevices: Decodable, Equatable {
        /// Keyed by runtime, e.g. "com.apple.CoreSimulator.SimRuntime.iOS-26-3".
        var devices: [String: [SimDevice]]

        func device(_ udid: String) -> SimDevice? { devices.values.lazy.flatMap { $0 }.first { $0.udid == udid } }
        /// nil when simctl doesn't say which runtime it is, so nobody can tell.
        func users(of runtime: SimRuntime) -> Int? { runtime.runtimeIdentifier.map { devices[$0]?.count ?? 0 } }
    }

    struct SimRuntime: Decodable, Equatable {
        var identifier: String
        var runtimeIdentifier: String?
        var version: String?
        var build: String?
        var deletable: Bool?
        var sizeBytes: Int64?
        var lastUsedAt: String?
        var path: String?
    }

    static let simulatorRecentAge: TimeInterval = 14 * 24 * 3600

    static func simulatorDevices(_ home: String) -> String { home + "/Library/Developer/CoreSimulator/Devices" }
    static func deviceSupport(_ home: String) -> String { home + "/Library/Developer/Xcode/iOS DeviceSupport" }
    static func avdRoot(_ home: String) -> String { home + "/.android/avd" }

    /// "com.apple.CoreSimulator.SimRuntime.iOS-26-3" → "iOS 26.3"
    static func osName(_ runtime: String) -> String {
        let parts = (runtime.split(separator: ".").last ?? "").split(separator: "-")
        guard let platform = parts.first, parts.count > 1 else { return runtime }
        return platform + " " + parts.dropFirst().joined(separator: ".")
    }

    static func date(_ iso: String?) -> Date? { iso.flatMap { ISO8601DateFormatter().date(from: $0) } }

    static func simulatorItems(_ list: SimDevices, home: String, now: Date = Date()) -> [Item] {
        // Older Xcode has no lastUsedAt at all; this one leaves it out only for a device never started.
        let knowsLastUse = list.devices.values.contains { $0.contains { $0.lastUsedAt != nil } }
        var items: [Item] = []
        for (runtime, devices) in list.devices.sorted(by: { $0.key < $1.key }) {
            for device in devices where Simctl.isID(device.udid) {
                let path = simulatorDevices(home) + "/" + device.udid
                let available = device.isAvailable != false
                var item = Item(group: .simulators, title: device.name, place: osName(runtime) + (available ? " simulator" : " simulator, unavailable"),
                                path: path, verdict: .safe, reasons: [], removal: .simulator(udid: device.udid),
                                lastUsed: knowsLastUse ? date(device.lastUsedAt) : modified(path))
                if device.state != "Shutdown" {
                    item.verdict = .keep
                    item.reasons = ["It is running right now (\(device.state.lowercased()))."]
                    item.removal = .none
                } else if !available {
                    item.reasons = ["Xcode can no longer run it: its iOS version is gone."]
                } else if item.lastUsed == nil {
                    item.reasons = ["Never started. You can add it again in Xcode's Devices and Simulators window."]
                } else if let used = item.lastUsed, now.timeIntervalSince(used) < simulatorRecentAge {
                    item.verdict = .check
                    item.reasons = ["Used in the last 14 days, maybe by Appium or testbench."]
                } else {
                    item.reasons = ["Not used for 14 days or more. Removing it deletes its apps and data. You can add it again in Xcode's Devices and Simulators window."]
                }
                items.append(item)
            }
        }
        return items
    }

    static func runtimeItems(_ runtimes: [SimRuntime], devices: SimDevices) -> [Item] {
        runtimes.filter { Simctl.isID($0.identifier) }.map { runtime in
            let name = runtime.runtimeIdentifier.map(osName) ?? runtime.version.map { "iOS " + $0 } ?? "Runtime"
            var item = Item(group: .simulators, title: name + " runtime", place: "simulator runtime" + (runtime.build.map { " " + $0 } ?? ""),
                            path: runtime.path ?? "simruntime:" + runtime.identifier, bytes: runtime.sizeBytes ?? 0,
                            verdict: .check, reasons: [], removal: .runtime(id: runtime.identifier), lastUsed: date(runtime.lastUsedAt))
            guard let users = devices.users(of: runtime) else {
                item.verdict = .keep
                item.reasons = ["simctl doesn't say which runtime this is, so Keyling can't tell whether a simulator uses it."]
                item.removal = .none
                return item
            }
            if users > 0 {
                item.verdict = .keep
                item.reasons = ["\(users) simulator\(users == 1 ? " uses" : "s use") it."]
                item.removal = .none
            } else if runtime.deletable == false {
                item.verdict = .keep
                item.reasons = ["macOS manages this runtime; simctl can't remove it."]
                item.removal = .none
            } else {
                item.reasons = ["No simulator uses it. Xcode downloads it again if you need it, which takes a while."]
            }
            return item
        }
    }

    /// "iPhone16,1 18.1 (22B83) arm64e" → [18, 1, 0]
    static func deviceSupportVersion(_ name: String) -> [Int]? {
        guard let range = name.range(of: #"(^|\s)\d+\.\d+(\.\d+)?\s+\("#, options: .regularExpression) else { return nil }
        let numbers = name[range].trimmingCharacters(in: CharacterSet(charactersIn: " (")).split(separator: ".").compactMap { Int($0) }
        return numbers + Array(repeating: 0, count: max(0, 3 - numbers.count))
    }

    /// The newest entry per major iOS version; Xcode needs it to debug an iPhone on that version.
    static func newestDeviceSupport(_ names: [String]) -> Set<String> {
        var newest: [Int: (String, [Int])] = [:]
        for name in names {
            guard let version = deviceSupportVersion(name) else { continue }
            if let current = newest[version[0]], !current.1.lexicographicallyPrecedes(version) { continue }
            newest[version[0]] = (name, version)
        }
        return Set(newest.values.map(\.0))
    }

    static func directories(in dir: String) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: dir)) ?? []).sorted().filter { name in
            var st = stat()
            return !name.hasPrefix(".") && lstat(dir + "/" + name, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
        }
    }

    static func deviceSupportItems(home: String) -> [Item] {
        let root = deviceSupport(home)
        let names = directories(in: root)
        let newest = newestDeviceSupport(names)
        return names.map { name in
            let path = root + "/" + name
            var item = Item(group: .simulators, title: name, place: "iPhone debug symbols", path: path,
                            verdict: .safe, reasons: [], removal: .delete, lastUsed: modified(path))
            if let version = deviceSupportVersion(name), newest.contains(name) {
                item.verdict = .keep
                item.reasons = ["The newest symbols for iOS \(version[0]): kept for debugging an iPhone on it."]
                item.removal = .none
            } else if deviceSupportVersion(name) == nil {
                item.verdict = .info
                item.reasons = ["Keyling can't tell which iOS version this is, so it leaves it."]
                item.removal = .none
            } else {
                item.reasons = ["Older symbols. Xcode copies them again from an iPhone on this version."]
            }
            return item
        }
    }

    static func avdSnapshotFolders(home: String) -> [String] {
        let root = avdRoot(home)
        return directories(in: root).filter { $0.hasSuffix(".avd") }.map { root + "/" + $0 + "/snapshots" }.filter { path in
            var st = stat()
            return lstat(path, &st) == 0 && (st.st_mode & S_IFMT) == S_IFDIR
        }
    }

    /// Only an AVD's quick-boot snapshots; the AVD itself is the user's only Android device.
    static func avdSnapshotItems(home: String, running: (String) -> Bool = avdIsRunning) -> [Item] {
        avdSnapshotFolders(home: home).map { path in
            let avd = (path as NSString).deletingLastPathComponent
            let name = ((avd as NSString).lastPathComponent as NSString).deletingPathExtension.replacingOccurrences(of: "_", with: " ")
            var item = Item(group: .simulators, title: name + " snapshots", place: "Android emulator quick boot", path: path,
                            verdict: .safe, reasons: ["Quick-boot snapshots. The next start is a cold boot, which push testing needs anyway."],
                            removal: .delete, lastUsed: modified(path))
            if running(avd) {
                item.verdict = .keep
                item.reasons = ["The emulator is running right now."]
                item.removal = .none
            }
            return item
        }
    }

    /// The emulator leaves its `*.lock` files behind when it crashes, so a lock counts only while the
    /// pid in it is a live emulator. qemu's name doesn't say which AVD it runs, so any running qemu
    /// counts for every AVD.
    static func avdIsRunning(_ avd: String) -> Bool {
        func isEmulator(_ pid: pid_t) -> Bool {
            guard let name = ProcessName.of(pid) else { return false }
            return name.hasPrefix("qemu-system") || name.hasPrefix("emulator")
        }
        if runningProcesses().contains(where: { $0.name.hasPrefix("qemu-system") }) { return true }
        for name in (try? FileManager.default.contentsOfDirectory(atPath: avd)) ?? [] where name.hasSuffix(".lock") {
            let text = (try? String(contentsOfFile: avd + "/" + name, encoding: .utf8)) ?? ""
            if let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), pid > 1, isEmulator(pid) { return true }
        }
        return false
    }

    /// `~/Library/Developer/Xcode/iOS DeviceSupport/<entry>` or `~/.android/avd/<name>.avd/snapshots`.
    static func isSimulatorFolder(_ path: String, home: String) -> Bool {
        let support = deviceSupport(home) + "/"
        if path.hasPrefix(support) {
            let rest = path.dropFirst(support.count)
            return !rest.isEmpty && !rest.contains("/") && !rest.hasPrefix(".")
        }
        let avd = avdRoot(home) + "/"
        guard path.hasPrefix(avd) else { return false }
        let parts = path.dropFirst(avd.count).split(separator: "/", omittingEmptySubsequences: false)
        return parts.count == 2 && parts[0].hasSuffix(".avd") && parts[0].count > 4 && !parts[0].hasPrefix(".") && parts[1] == "snapshots"
    }

    /// Checked again right before removing, against what simctl and the folders say now.
    static func simulatorRefusal(_ item: Item, home: String, simctl: Simctl, avdRunning: (String) -> Bool) -> String? {
        switch item.removal {
        case .simulator(let udid):
            guard let device = simctl.devices()?.device(udid) else { return "simctl doesn't list it any more" }
            return device.state == "Shutdown" ? nil : "it is running"
        case .runtime(let id):
            guard let devices = simctl.devices(), let runtime = simctl.runtimes()?.first(where: { $0.identifier == id }) else {
                return "simctl doesn't list it any more"
            }
            if runtime.deletable == false { return "macOS manages it" }
            return devices.users(of: runtime) == 0 ? nil : "a simulator may use it"
        case .delete:
            if item.path.hasPrefix(deviceSupport(home) + "/") {
                let name = (item.path as NSString).lastPathComponent
                guard deviceSupportVersion(name) != nil else { return "its iOS version is unknown" }
                return newestDeviceSupport(directories(in: deviceSupport(home))).contains(name) ? "it is the newest for its iOS version" : nil
            }
            return avdRunning((item.path as NSString).deletingLastPathComponent) ? "the emulator is running" : nil
        default:
            return "it is not a simulator"
        }
    }

    /// simctl unavailable (no Xcode) means no simulator rows, not an error.
    static func simulatorGroupItems(home: String, simctl: Simctl = .system) -> [Item] {
        var items: [Item] = []
        if let devices = simctl.devices() {
            items += simulatorItems(devices, home: home)
            items += runtimeItems(simctl.runtimes() ?? [], devices: devices)
        }
        return items + deviceSupportItems(home: home) + avdSnapshotItems(home: home)
    }
}
