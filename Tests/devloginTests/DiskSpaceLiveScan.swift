import XCTest
@testable import devlogin

/// Read-only: prints what the page would list on this Mac. Skipped unless KEYLING_SPACE_REPORT=1.
final class DiskSpaceLiveScan: XCTestCase {
    func testPrintScan() throws {
        guard ProcessInfo.processInfo.environment["KEYLING_SPACE_REPORT"] == "1" else { throw XCTSkip("set KEYLING_SPACE_REPORT=1") }
        let home = DeleteGuard.canonical(Home.path)
        let processes = DiskSpace.runningProcesses()
        let repos = DiskSpace.mainRepos(home: home)
        var items: [DiskSpace.Item] = []
        for repo in repos {
            for record in DiskSpace.worktrees(of: repo) {
                items.append(DiskSpace.worktreeItem(record, home: home, mainRepos: repos, processes: processes))
            }
        }
        for repo in repos { items += DiskSpace.buildFolders(in: repo, home: home, processes: processes) }
        items += DiskSpace.cacheItems(home: home) + DiskSpace.claudeTempItems(processes: processes) + DiskSpace.keptItems(home: home)
        for var item in items {
            item.bytes = DiskSpace.size(item.path)
            if DiskSpace.tooSmall(item) { continue }
            print("SCAN \(item.group.rawValue) | \(item.verdict) | \(DeleteGuard.size(item.bytes!)) | \(item.title) | \(item.place) | \(item.reasons.joined(separator: " "))")
        }
    }
}
