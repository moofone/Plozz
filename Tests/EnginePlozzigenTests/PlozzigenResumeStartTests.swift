import CoreModels
import XCTest
@testable import EnginePlozzigen

final class PlozzigenResumeStartTests: XCTestCase {
    func testOnDemandResumesMayStartUpToFifteenSecondsEarlierOnAKeyframe() {
        for choice in PlaybackReadAhead.allCases {
            XCTAssertEqual(PlozzigenVideoEngine.onDemandLoadOptions(readAhead: choice).resumeSnapBackSeconds, 15)
        }
    }
}
