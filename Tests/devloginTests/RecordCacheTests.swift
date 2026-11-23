import Security
import XCTest
@testable import devlogin

/// Never touches the real keychain: a counting in-memory store and pure functions only.
final class RecordCacheTests: XCTestCase {
    /// Counts byte reads, which on the keychain are what can make macOS ask for a password.
    private final class CountingStore: RecordStore {
        let memory = MemoryRecordStore()
        var dataReads: [String] = []
        func ids() throws -> [String] { try memory.ids() }
        func stamps() throws -> [String: RecordStamp] { try memory.stamps() }
        func data(_ id: String) throws -> Data? {
            dataReads.append(id)
            return try memory.data(id)
        }
        func save(_ data: Data, id: String) throws { try memory.save(data, id: id) }
        func delete(_ id: String) throws { try memory.delete(id) }
    }

    private var saved: RecordStore!
    private var store: CountingStore!

    override func setUp() {
        saved = Secrets.store
        store = CountingStore()
        Secrets.store = store
    }

    override func tearDown() { Secrets.store = saved }

    private func record(_ marker: UInt8) -> SecretRecord {
        SecretRecord(version: 2, policy: Data("{}".utf8), enclaveKey: Data([marker]), ephemeralPublicKey: Data([2]), sealed: Data([3]))
    }

    func testRefreshReadsBytesOnlyForNewOrChangedRecords() throws {
        try Secrets.save(record(1), id: "a")
        try Secrets.save(record(1), id: "b")
        XCTAssertEqual(try Secrets.cachedAll().map(\.id), ["a", "b"])
        XCTAssertEqual(store.dataReads.sorted(), ["a", "b"])

        store.dataReads = []
        for _ in 0..<5 { _ = try Secrets.cachedAll() }
        _ = try Secrets.cachedLoad("a")
        XCTAssertEqual(store.dataReads, [], "an unchanged record is never read again")

        // A write from another process: only the stamp tells.
        try store.memory.save(JSONEncoder().encode(record(9)), id: "a")
        XCTAssertEqual(try Secrets.cachedLoad("a"), record(9))
        XCTAssertEqual(store.dataReads, ["a"])
    }

    func testStatusLookupReadsOnlyThatRecord() throws {
        try Secrets.save(record(1), id: "a")
        try Secrets.save(record(1), id: "b")
        XCTAssertEqual(try Secrets.cachedLoad("a"), record(1))
        XCTAssertEqual(store.dataReads, ["a"])
        _ = try Secrets.cachedLoad("a")
        XCTAssertEqual(store.dataReads, ["a"])
        try store.memory.delete("a")
        XCTAssertThrowsError(try Secrets.cachedLoad("a"))
    }

    func testWritesThroughThisProcessInvalidate() throws {
        try Secrets.save(record(1), id: "a")
        _ = try Secrets.cachedAll()
        try Secrets.save(record(2), id: "a")
        XCTAssertEqual(try Secrets.cachedLoad("a"), record(2))
        try Secrets.delete("a")
        XCTAssertEqual(try Secrets.cachedAll().count, 0)
        XCTAssertThrowsError(try Secrets.cachedLoad("a"))
    }

    func testVanishedIdsAreDropped() throws {
        try Secrets.save(record(1), id: "a")
        try Secrets.save(record(1), id: "b")
        _ = try Secrets.cachedAll()
        try store.memory.delete("b")
        XCTAssertEqual(try Secrets.cachedAll().map(\.id), ["a"])
        XCTAssertEqual(Secrets.cache.count, 1)
    }

    func testLoadAlwaysReadsTheBytes() throws {
        try Secrets.save(record(1), id: "a")
        _ = try Secrets.cachedAll()
        store.dataReads = []
        _ = try Secrets.load("a")
        _ = try Secrets.load("a")
        XCTAssertEqual(store.dataReads, ["a", "a"])
    }

    func testSwappingTheStoreClearsTheCache() throws {
        try Secrets.save(record(1), id: "a")
        _ = try Secrets.cachedAll()
        let other = CountingStore()
        Secrets.store = other
        XCTAssertEqual(Secrets.cache.count, 0)
        XCTAssertEqual(try Secrets.cachedAll().count, 0)
    }

    // MARK: Logins: shadow copies and hidden originals (pure)

    private func account(_ id: String, _ name: String) -> Account { Account(id: id, name: name, meta: AccountMeta()) }

    func testOwnedCopyWinsAndHiddenOriginalsStayHidden() {
        let merged = Keychain.merged(
            owned: [account("dev", "Dev (copy)"), account("new", "New")],
            originals: [account("dev", "Dev (old)"), account("prod", "Prod"), account("gone", "Gone"), account("new", "New old")],
            hidden: ["gone", "new"])
        XCTAssertEqual(merged.map(\.id), ["dev", "new", "prod"])
        XCTAssertEqual(merged.first { $0.id == "dev" }?.name, "Dev (copy)")
        XCTAssertEqual(merged.first { $0.id == "new" }?.name, "New", "hiding the original never hides this build's copy")
    }

    func testPlainKeychainMessages() {
        for status in [errSecInteractionNotAllowed, errSecUserCanceled, errSecAuthFailed, errSecInvalidOwnerEdit] {
            let error = KeychainError(status)
            XCTAssertEqual(error.status, status)
            XCTAssertNotNil(KeychainError.plain(status))
            XCTAssertEqual(error.description, KeychainError.plain(status))
        }
        XCTAssertEqual(errSecInteractionNotAllowed, -25308)
        XCTAssertEqual(errSecUserCanceled, -128)
        XCTAssertEqual(errSecAuthFailed, -25293)
        XCTAssertEqual(errSecInvalidOwnerEdit, -25244)
        XCTAssertNil(KeychainError.plain(errSecItemNotFound))
    }

    func testLeftoverTellsWhatToDeleteByHand() {
        let error = KeychainError.leftover("dev-owner")
        XCTAssertTrue(error.removedFromKeyling)
        XCTAssertTrue(error.description.contains("\"dev-login / dev-owner\""))
        XCTAssertTrue(error.description.contains("Keychain Access"))
    }
}
