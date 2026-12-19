import XCTest
@testable import CoreSecureStore

final class RemovedBetterVersionCleanupTests: XCTestCase {
    private struct Boom: Error {}

    private func makeDefaults() -> UserDefaults {
        let name = "RemovedBetterVersionCleanupTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        addTeardownBlock { defaults.removePersistentDomain(forName: name) }
        return defaults
    }

    func testRemovesOnlyResumeKeysAndKeychainOnce() {
        let defaults = makeDefaults()
        let base = RemovedBetterVersionCleanup.resumeKeyBase
        defaults.set(Data([1]), forKey: base)
        defaults.set(Data([2]), forKey: base + ".profile-a")
        defaults.set("keep", forKey: "com.plozz.betterVersionResumeHandoffOther")
        defaults.set("keep", forKey: "com.plozz.unrelated")
        var keychainCalls = 0

        XCTAssertTrue(RemovedBetterVersionCleanup.runOnce(defaults: defaults) { keychainCalls += 1 })

        XCTAssertNil(defaults.object(forKey: base))
        XCTAssertNil(defaults.object(forKey: base + ".profile-a"))
        XCTAssertEqual(defaults.string(forKey: "com.plozz.betterVersionResumeHandoffOther"), "keep")
        XCTAssertEqual(defaults.string(forKey: "com.plozz.unrelated"), "keep")
        XCTAssertEqual(keychainCalls, 1)

        XCTAssertFalse(RemovedBetterVersionCleanup.runOnce(defaults: defaults) { keychainCalls += 1 })
        XCTAssertEqual(keychainCalls, 1)
    }

    func testKeychainFailureIsRetriedNextLaunch() {
        let defaults = makeDefaults()
        XCTAssertFalse(RemovedBetterVersionCleanup.runOnce(defaults: defaults) { throw Boom() })
        XCTAssertFalse(defaults.bool(forKey: RemovedBetterVersionCleanup.completionKey))

        var calls = 0
        XCTAssertTrue(RemovedBetterVersionCleanup.runOnce(defaults: defaults) { calls += 1 })
        XCTAssertEqual(calls, 1)
    }

    func testTargetsOnlyTheRetiredKeychainService() {
        XCTAssertEqual(RemovedBetterVersionCleanup.keychainService, "com.plozz.app.arr-upgrades")
    }
}
