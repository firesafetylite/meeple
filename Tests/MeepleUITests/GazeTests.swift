import XCTest
@testable import MeepleUI
@testable import MeepleCore

final class GazeTests: XCTestCase {
    let bodies: [MeepleIcon.Body] = [.flower, .blob, .cloud, .star, .ghost, .bean]

    func testSameSeedSameMotionDifferentSeedDiffers() {
        for body in bodies {
            XCTAssertEqual(Gaze.sample(for: body, at: 12.3, seed: 5), Gaze.sample(for: body, at: 12.3, seed: 5))
        }
        let a = (0..<200).map { Gaze.sample(for: .star, at: Double($0) * 0.1, seed: 1).tilt }
        let b = (0..<200).map { Gaze.sample(for: .star, at: Double($0) * 0.1, seed: 2).tilt }
        XCTAssertNotEqual(a, b)
    }

    func testMotionDoesNotRepeatOnAShortLoop() {
        for body in bodies {
            let first = (0..<100).map { Gaze.sample(for: body, at: 800 + Double($0) * 0.1, seed: 9).offset.width }
            let later = (0..<100).map { Gaze.sample(for: body, at: 830 + Double($0) * 0.1, seed: 9).offset.width }
            XCTAssertNotEqual(first, later, "\(body) repeated")
        }
    }

    func testHeadMovesProminentlyAndStaysBounded() {
        for body in bodies {
            var maxTilt = 0.0, maxLook = 0.0, minOpen: CGFloat = 1
            for i in 0..<6000 {
                let g = Gaze.sample(for: body, at: 1000 + Double(i) * 0.05, seed: 3)
                maxTilt = max(maxTilt, abs(g.tilt)); maxLook = max(maxLook, abs(Double(g.offset.width)))
                minOpen = min(minOpen, g.openness)
                XCTAssertLessThan(abs(g.tilt), 40); XCTAssertLessThan(abs(g.offset.width), 8)
                XCTAssertTrue(g.openness >= 0 && g.openness <= 1)
                XCTAssertTrue(g.squash > 0.9 && g.squash < 1.12)
            }
            XCTAssertGreaterThan(maxTilt, 8, "\(body) barely tilts")
            XCTAssertGreaterThan(maxLook, 3, "\(body) barely looks around")
            XCTAssertLessThan(minOpen, 0.2, "\(body) never blinks")
        }
    }

    func testMotionIsSmooth() {
        for body in bodies {
            var prev = Gaze.sample(for: body, at: 500, seed: 4)
            for i in 1..<4000 {
                let g = Gaze.sample(for: body, at: 500 + Double(i) * 0.01, seed: 4)
                XCTAssertLessThan(abs(g.tilt - prev.tilt), 3, "\(body) tilt jumps")
                XCTAssertLessThan(abs(g.offset.width - prev.offset.width), 1.2, "\(body) face jumps")
                prev = g
            }
        }
    }
}
