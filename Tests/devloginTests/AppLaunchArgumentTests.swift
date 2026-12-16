@testable import devlogin
import XCTest

final class AppLaunchArgumentTests: XCTestCase {
    func testOnlyArgumentsMacOSPassesOpenTheApp() {
        for argument in ["-psn_0_12345", "-NSDocumentRevisionsDebugMode", "-AppleLanguages"] {
            XCTAssertTrue(isAppLaunchArgument(argument), argument)
        }
        for argument in ["--hepl", "--bogus", "-x", "-", "--", "--NSFoo", "psn_0_1", "lsit"] {
            XCTAssertFalse(isAppLaunchArgument(argument), argument)
        }
    }
}
