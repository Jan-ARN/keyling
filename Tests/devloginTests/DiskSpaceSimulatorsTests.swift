import XCTest
@testable import devlogin

/// Pure tests: a fake simctl and temp folders, no git and no sandbox-exec.
final class DiskSpaceSimulatorsTests: XCTestCase {
    private var root: String!
    private var home: String!
    private let now = ISO8601DateFormatter().date(from: "2026-12-03T12:00:00Z")!

    private let booted = "11111111-1111-1111-1111-111111111111"
    private let gone = "22222222-2222-2222-2222-222222222222"
    private let recent = "33333333-3333-3333-3333-333333333333"
    private let old = "44444444-4444-4444-4444-444444444444"
    private let usedRuntime = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
    private let unusedRuntime = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"

    override func setUpWithError() throws {
        let tmp = realpath(NSTemporaryDirectory(), nil).map { defer { free($0) }; return String(cString: $0) }!
        root = tmp + "/disk-space-sim-\(UUID().uuidString)"
        home = root + "/home"
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(atPath: root)
    }

    private var devicesJSON: String {
        """
        {"devices": {
          "com.apple.CoreSimulator.SimRuntime.iOS-26-3": [
            {"udid": "\(booted)", "name": "iPhone 17 Pro", "state": "Booted", "isAvailable": true, "lastUsedAt": "2026-12-03T10:00:00Z"},
            {"udid": "\(recent)", "name": "iPhone 17", "state": "Shutdown", "isAvailable": true, "lastUsedAt": "2026-11-25T10:00:00Z"},
            {"udid": "\(old)", "name": "iPhone Air", "state": "Shutdown", "isAvailable": true, "lastUsedAt": "2026-09-01T10:00:00Z"},
            {"udid": "55555555-5555-5555-5555-555555555555", "name": "iPad", "state": "Shutdown", "isAvailable": true},
            {"udid": "../../workspace", "name": "Forged", "state": "Shutdown", "isAvailable": false}
          ],
          "com.apple.CoreSimulator.SimRuntime.iOS-17-0": [
            {"udid": "\(gone)", "name": "iPhone 15", "state": "Shutdown", "isAvailable": false}
          ]
        }}
        """
    }

    private var runtimesJSON: String {
        """
        {"\(usedRuntime)": {"identifier": "\(usedRuntime)", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-26-3",
                             "version": "26.3.1", "build": "23D8133", "deletable": true, "sizeBytes": 8393503393},
         "\(unusedRuntime)": {"identifier": "\(unusedRuntime)", "runtimeIdentifier": "com.apple.CoreSimulator.SimRuntime.iOS-18-6",
                             "version": "18.6", "build": "22G86", "deletable": true, "sizeBytes": 7000000000}}
        """
    }

    /// Answers list calls from the fixtures and records every call.
    private func fake(devices: String? = nil) -> (Simctl, () -> [[String]]) {
        var calls: [[String]] = []
        let devices = devices ?? devicesJSON
        let runtimes = runtimesJSON
        let simctl = Simctl { args in
            calls.append(args)
            switch args {
            case ["list", "-j", "devices"]: return SafeGit.Result(status: 0, output: devices)
            case ["runtime", "list", "-j"]: return SafeGit.Result(status: 0, output: runtimes)
            default: return SafeGit.Result(status: 0, output: "")
            }
        }
        return (simctl, { calls })
    }

    private func decoded() -> DiskSpace.SimDevices { fake().0.devices()! }

    // MARK: Simulators

    func testSimulatorVerdicts() {
        let items = DiskSpace.simulatorItems(decoded(), home: home, now: now)
        func verdict(_ udid: String) -> DiskSpace.Verdict? { items.first { $0.path.hasSuffix(udid) }?.verdict }
        XCTAssertEqual(verdict(booted), .keep)
        XCTAssertEqual(items.first { $0.path.hasSuffix(booted) }?.removal, DiskSpace.Removal.none)
        XCTAssertEqual(verdict(gone), .safe)
        XCTAssertEqual(verdict(recent), .check)
        XCTAssertTrue(items.first { $0.path.hasSuffix(recent) }!.reasons[0].contains("Appium or testbench"))
        XCTAssertEqual(verdict(old), .safe)
        XCTAssertEqual(items.first { $0.path.hasSuffix(old) }?.removal, .simulator(udid: old))
        XCTAssertEqual(verdict("55555555-5555-5555-5555-555555555555"), .safe)
        XCTAssertTrue(items.first { $0.path.hasSuffix("5555") }!.reasons[0].hasPrefix("Never started"))
        XCTAssertEqual(items.count, 5, "the forged udid is not listed")
        XCTAssertEqual(items.first { $0.path.hasSuffix(gone) }?.place, "iOS 17.0 simulator, unavailable")
    }

    func testRuntimeVerdicts() {
        let (simctl, _) = fake()
        let items = DiskSpace.runtimeItems(simctl.runtimes()!, devices: decoded())
        let used = items.first { $0.title == "iOS 26.3 runtime" }!
        XCTAssertEqual(used.verdict, .keep)
        XCTAssertEqual(used.reasons, ["5 simulators use it."])
        let unused = items.first { $0.title == "iOS 18.6 runtime" }!
        XCTAssertEqual(unused.verdict, .check)
        XCTAssertEqual(unused.removal, .runtime(id: unusedRuntime))
        XCTAssertEqual(unused.bytes, 7_000_000_000)

        let managed = DiskSpace.SimRuntime(identifier: unusedRuntime, runtimeIdentifier: "x.iOS-1-0", deletable: false)
        XCTAssertEqual(DiskSpace.runtimeItems([managed], devices: decoded())[0].verdict, .keep)
        let unknown = DiskSpace.SimRuntime(identifier: unusedRuntime, deletable: true)
        XCTAssertEqual(DiskSpace.runtimeItems([unknown], devices: decoded())[0].removal, DiskSpace.Removal.none)
    }

    // MARK: Device support and Android

    func testDeviceSupportKeepsTheNewestPerMajor() throws {
        let support = DiskSpace.deviceSupport(home)
        for name in ["17.1 (21B80)", "17.4 (21E219) arm64e", "iPhone16,1 18.0 (22A3354)", "notes"] {
            try FileManager.default.createDirectory(atPath: support + "/" + name, withIntermediateDirectories: true)
        }
        let items = DiskSpace.deviceSupportItems(home: home)
        func verdict(_ name: String) -> DiskSpace.Verdict? { items.first { $0.title == name }?.verdict }
        XCTAssertEqual(verdict("17.1 (21B80)"), .safe)
        XCTAssertEqual(verdict("17.4 (21E219) arm64e"), .keep)
        XCTAssertEqual(verdict("iPhone16,1 18.0 (22A3354)"), .keep)
        XCTAssertEqual(verdict("notes"), .info)
        XCTAssertEqual(DiskSpace.deviceSupportVersion("iPhone16,1 18.0.1 (22A3370)"), [18, 0, 1])
    }

    func testOnlyAnAVDsSnapshotsAreOffered() throws {
        let avd = DiskSpace.avdRoot(home) + "/Pixel_10a.avd"
        try FileManager.default.createDirectory(atPath: avd + "/snapshots/default_boot", withIntermediateDirectories: true)
        try Data(count: 10_000).write(to: URL(fileURLWithPath: avd + "/userdata-qemu.img.qcow2"))
        try Data(count: 4_000).write(to: URL(fileURLWithPath: avd + "/snapshots/default_boot/ram.bin"))

        let idle = DiskSpace.avdSnapshotItems(home: home) { _ in false }
        XCTAssertEqual(idle.map(\.path), [avd + "/snapshots"])
        XCTAssertEqual(idle[0].verdict, .safe)
        XCTAssertTrue(idle[0].reasons[0].contains("cold boot"))
        XCTAssertNil(DiskSpace.mayRemove(idle[0], home: home, mainRepos: []))

        let running = DiskSpace.avdSnapshotItems(home: home) { _ in true }
        XCTAssertEqual(running[0].verdict, .keep)
        XCTAssertEqual(running[0].removal, DiskSpace.Removal.none)

        let whole = DiskSpace.Item(group: .simulators, title: "x", place: "", path: avd, verdict: .safe, reasons: [], removal: .delete)
        XCTAssertNotNil(DiskSpace.mayRemove(whole, home: home, mainRepos: []), "never the AVD itself")

        let kept = DiskSpace.keptItems(home: home).first { $0.path == DiskSpace.avdRoot(home) }!
        XCTAssertEqual(kept.without, [avd + "/snapshots"])
        let all = DiskSpace.measure(DiskSpace.avdRoot(home)).bytes
        XCTAssertEqual(DiskSpace.measure(kept)?.bytes, all - DiskSpace.measure(avd + "/snapshots").bytes)
    }

    func testStaleEmulatorLockDoesNotCountAsRunning() throws {
        let avd = DiskSpace.avdRoot(home) + "/Pixel.avd"
        try FileManager.default.createDirectory(atPath: avd, withIntermediateDirectories: true)
        try "999999".write(toFile: avd + "/hardware-qemu.ini.lock", atomically: false, encoding: .utf8)
        try "".write(toFile: avd + "/multiinstance.lock", atomically: false, encoding: .utf8)
        try XCTSkipIf(DiskSpace.runningProcesses().contains { $0.name.hasPrefix("qemu-system") }, "an emulator runs on this Mac")
        XCTAssertFalse(DiskSpace.avdIsRunning(avd))
    }

    // MARK: Gate

    func testGateChecksSimulatorIdsAndPaths() {
        let devices = DiskSpace.simulatorDevices(home)
        func device(_ udid: String, _ path: String) -> DiskSpace.Item {
            DiskSpace.Item(group: .simulators, title: "x", place: "", path: path, verdict: .safe, reasons: [], removal: .simulator(udid: udid))
        }
        XCTAssertNil(DiskSpace.mayRemove(device(old, devices + "/" + old), home: home, mainRepos: []))
        XCTAssertNotNil(DiskSpace.mayRemove(device(old, home + "/workspace"), home: home, mainRepos: []))
        let lower = unusedRuntime.lowercased()
        XCTAssertNotNil(DiskSpace.mayRemove(device(lower, devices + "/" + lower), home: home, mainRepos: []))
        XCTAssertNotNil(DiskSpace.mayRemove(device(old + "\n", devices + "/" + old + "\n"), home: home, mainRepos: []))
        XCTAssertNotNil(DiskSpace.mayRemove(device("x; rm -rf ~", devices + "/x; rm -rf ~"), home: home, mainRepos: []))
        for id in ["", "all", "--help", unusedRuntime + "\n", "iOS 18.6"] {
            let runtime = DiskSpace.Item(group: .simulators, title: "x", place: "", path: "/x", verdict: .check, reasons: [], removal: .runtime(id: id))
            XCTAssertNotNil(DiskSpace.mayRemove(runtime, home: home, mainRepos: []), id)
        }
        XCTAssertTrue(DiskSpace.isSimulatorFolder(DiskSpace.deviceSupport(home) + "/17.1 (21B80)", home: home))
        for path in [DiskSpace.deviceSupport(home), DiskSpace.deviceSupport(home) + "/a/b", DiskSpace.avdRoot(home) + "/x.avd",
                     DiskSpace.avdRoot(home) + "/x.avd/data", DiskSpace.avdRoot(home) + "/.avd/snapshots", DiskSpace.avdRoot(home) + "/x/snapshots"] {
            XCTAssertFalse(DiskSpace.isSimulatorFolder(path, home: home), path)
        }
    }

    func testRemovingRunsOnlyFixedSimctlCommands() {
        let (simctl, calls) = fake()
        let devices = DiskSpace.simulatorDevices(home)
        let items = [
            DiskSpace.Item(group: .simulators, title: "old", place: "", path: devices + "/" + old, verdict: .safe, reasons: [], removal: .simulator(udid: old)),
            DiskSpace.Item(group: .simulators, title: "booted", place: "", path: devices + "/" + booted, verdict: .safe, reasons: [], removal: .simulator(udid: booted)),
            DiskSpace.Item(group: .simulators, title: "unused", place: "", path: "/x", bytes: 1, verdict: .check, reasons: [], removal: .runtime(id: unusedRuntime)),
            DiskSpace.Item(group: .simulators, title: "used", place: "", path: "/y", bytes: 1, verdict: .check, reasons: [], removal: .runtime(id: usedRuntime)),
            DiskSpace.Item(group: .simulators, title: "forged", place: "", path: devices + "/x", verdict: .safe, reasons: [], removal: .simulator(udid: "x; rm -rf ~")),
        ]
        let outcome = DiskSpace.remove(items, home: home, trash: { _ in XCTFail("nothing goes to the Trash") }, simctl: simctl, avdRunning: { _ in false })
        let deletes = calls().filter { $0.contains("delete") }
        XCTAssertEqual(deletes, [["delete", old], ["runtime", "delete", unusedRuntime]])
        XCTAssertEqual(outcome.removed, [devices + "/" + old, "/x"])
        XCTAssertEqual(outcome.problems.count, 3)
        XCTAssertTrue(outcome.problems.contains("booted: not removed, it is running."))
        XCTAssertTrue(outcome.problems.contains("used: not removed, a simulator may use it."))
    }

    func testRemovingDeviceSupportKeepsTheNewest() throws {
        let support = DiskSpace.deviceSupport(home)
        for name in ["17.1 (21B80)", "17.4 (21E219)"] {
            try FileManager.default.createDirectory(atPath: support + "/" + name, withIntermediateDirectories: true)
        }
        let forced = ["17.1 (21B80)", "17.4 (21E219)"].map {
            DiskSpace.Item(group: .simulators, title: $0, place: "", path: support + "/" + $0, verdict: .safe, reasons: [], removal: .delete)
        }
        let outcome = DiskSpace.remove(forced, home: home, simctl: fake().0, avdRunning: { _ in false })
        XCTAssertEqual(outcome.removed, [support + "/17.1 (21B80)"])
        XCTAssertEqual(outcome.problems, ["17.4 (21E219): not removed, it is the newest for its iOS version."])
        XCTAssertTrue(FileManager.default.fileExists(atPath: support + "/17.4 (21E219)"))
    }

    func testRunningEmulatorSnapshotsAreNotRemoved() throws {
        let snapshots = DiskSpace.avdRoot(home) + "/Pixel.avd/snapshots"
        try FileManager.default.createDirectory(atPath: snapshots, withIntermediateDirectories: true)
        let item = DiskSpace.Item(group: .simulators, title: "Pixel snapshots", place: "", path: snapshots, verdict: .safe, reasons: [], removal: .delete)
        let outcome = DiskSpace.remove([item], home: home, simctl: fake().0, avdRunning: { _ in true })
        XCTAssertEqual(outcome.problems, ["Pixel snapshots: not removed, the emulator is running."])
        XCTAssertTrue(FileManager.default.fileExists(atPath: snapshots))
    }

    // MARK: Finished worktrees

    func testMergedNeedsAPushedBranch() {
        XCTAssertTrue(DiskSpace.isMerged(upstream: "refs/remotes/origin/fix", gone: true, tipInMain: false))
        XCTAssertTrue(DiskSpace.isMerged(upstream: "refs/remotes/origin/fix", gone: false, tipInMain: true))
        XCTAssertFalse(DiskSpace.isMerged(upstream: "refs/remotes/origin/fix", gone: false, tipInMain: false))
        XCTAssertFalse(DiskSpace.isMerged(upstream: "", gone: false, tipInMain: true), "a new branch with no commits is not finished")
    }

    func testOnlySafeMergedWorktreesAreFinished() {
        func worktree(_ name: String, _ verdict: DiskSpace.Verdict, merged: Bool, removal: DiskSpace.Removal = .worktree(main: "/m", admin: "/m/.git/worktrees/x")) -> DiskSpace.Item {
            var item = DiskSpace.Item(group: .worktrees, title: name, place: "", path: "/w/" + name, bytes: 2_000_000, verdict: verdict, reasons: [], removal: removal)
            item.merged = merged
            return item
        }
        let items = [worktree("done", .safe, merged: true), worktree("draft", .check, merged: true), worktree("busy", .keep, merged: true),
                     worktree("open", .safe, merged: false), worktree("forged", .safe, merged: true, removal: .none)]
        XCTAssertEqual(DiskSpace.finished(items).map(\.title), ["done"])
        let section = DiskSpaceSnapshot(items).sections.first { $0.group == .worktrees }!
        XCTAssertEqual(section.bulk.map(\.title), ["done"])
    }

    func testNudgeAtMostWeekly() {
        let path = root + "/nudge.json"
        let finished = [DiskSpace.Item(group: .worktrees, title: "a", place: "", path: "/a", bytes: 3_000_000_000, verdict: .safe, reasons: [], removal: .none)]
        var posted: [String] = []
        var scans = 0
        func check(_ at: Date, _ found: [DiskSpace.Item]) {
            DiskSpaceNudge.check(path: path, now: at, find: { scans += 1; return found }, post: { posted.append($1) })
        }
        check(now, [])
        XCTAssertEqual(posted, [], "nothing finished, no nudge")
        check(now, finished)
        XCTAssertEqual(posted, [DiskSpaceNudge.message(count: 1, bytes: 3_000_000_000)])
        XCTAssertTrue(posted[0].hasSuffix("Review them in Disk space."))
        scans = 0
        check(now.addingTimeInterval(6 * 24 * 3600), finished)
        XCTAssertEqual(scans, 0, "no scan before the week is over")
        check(now.addingTimeInterval(7 * 24 * 3600), finished)
        XCTAssertEqual(posted.count, 2)
    }
}

/// Read-only: decodes this Mac's real simctl output and prints the rows. Skipped unless KEYLING_SPACE_REPORT=1.
final class DiskSpaceSimulatorsLiveScan: XCTestCase {
    func testPrintSimulators() throws {
        guard ProcessInfo.processInfo.environment["KEYLING_SPACE_REPORT"] == "1" else { throw XCTSkip("set KEYLING_SPACE_REPORT=1") }
        let home = DeleteGuard.canonical(Home.path)
        XCTAssertFalse(try XCTUnwrap(Simctl.system.devices()).devices.isEmpty)
        XCTAssertNotNil(Simctl.system.runtimes())
        let items = DiskSpace.simulatorGroupItems(home: home)
        XCTAssertFalse(items.isEmpty)
        for var item in items {
            if let m = DiskSpace.measure(item) { item.bytes = m.bytes }
            print("SIM \(item.verdict) | \(DeleteGuard.size(item.bytes ?? 0)) | \(item.title) | \(item.place) | \(item.reasons.joined(separator: " "))")
        }
    }
}
