import XCTest
@testable import MeepleUI
@testable import MeepleCore

final class GazeTests: XCTestCase {
    let bodies = MeepleIcon.Body.allCases

    func testSameSeedSameMotionDifferentSeedDiffers() {
        for body in bodies {
            XCTAssertEqual(Gaze.sample(for: body, at: 12.3, seed: 5), Gaze.sample(for: body, at: 12.3, seed: 5))
            XCTAssertEqual(Gaze.sample(for: body, at: 12.3, seed: 5, energy: Gaze.busy), Gaze.sample(for: body, at: 12.3, seed: 5, energy: Gaze.busy))
        }
        let a = (0..<200).map { Gaze.sample(for: .flower, at: Double($0) * 0.1, seed: 1).tilt }
        let b = (0..<200).map { Gaze.sample(for: .flower, at: Double($0) * 0.1, seed: 2).tilt }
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
            for energy in [Gaze.idle, Gaze.busy] {
                var maxTilt = 0.0, maxLook = 0.0, maxSway = 0.0, maxLift = 0.0, minOpen: CGFloat = 1
                var minSquash: CGFloat = 1, maxSquash: CGFloat = 1
                for i in 0..<6000 {
                    let g = Gaze.sample(for: body, at: 1000 + Double(i) * 0.05, seed: 3, energy: energy)
                    maxTilt = max(maxTilt, abs(g.tilt)); maxLook = max(maxLook, abs(Double(g.offset.width)))
                    maxSway = max(maxSway, abs(Double(g.sway.width))); maxLift = max(maxLift, Double(-g.sway.height))
                    minOpen = min(minOpen, g.openness)
                    minSquash = min(minSquash, g.squash); maxSquash = max(maxSquash, g.squash)
                    XCTAssertLessThanOrEqual(abs(g.tilt), Gaze.maxTilt)
                    XCTAssertLessThanOrEqual(abs(g.offset.width), MeepleGeometry.maxLook.width)
                    XCTAssertLessThanOrEqual(abs(g.offset.height), MeepleGeometry.maxLook.height)
                    XCTAssertLessThanOrEqual(abs(g.sway.width), Gaze.maxSway.width)
                    XCTAssertLessThanOrEqual(-g.sway.height, Gaze.maxSway.height)
                    XCTAssertTrue(g.openness >= 0 && g.openness <= 1)
                    XCTAssertTrue(Gaze.squashRange.contains(g.squash))
                }
                XCTAssertGreaterThan(maxTilt, 14, "\(body) barely tilts")
                XCTAssertGreaterThan(maxLook, 5, "\(body) barely looks around")
                XCTAssertGreaterThan(maxSway, 2.5, "\(body) barely sways")
                XCTAssertGreaterThan(maxLift, 4, "\(body) barely hops")
                XCTAssertGreaterThan(maxSquash - minSquash, 0.1, "\(body) barely squashes")
                XCTAssertLessThan(minOpen, 0.2, "\(body) never blinks")
            }
        }
    }

    /// While active, between two big moves the head still moves: no half-second stretch is ever still.
    func testAlwaysAlive() {
        for body in bodies {
            for start in stride(from: 300.0, to: 360, by: 0.5) {
                let a = BotAvatar.pose(for: body, at: start, seed: 6, busy: 1)
                let b = BotAvatar.pose(for: body, at: start + 0.5, seed: 6, busy: 1)
                let moved = abs(a.tilt - b.tilt) + abs(Double(a.squash - b.squash)) * 100
                    + abs(Double(a.offset.width - b.offset.width)) + abs(Double(a.sway.width - b.sway.width)) + abs(Double(a.sway.height - b.sway.height))
                XCTAssertGreaterThan(moved, 0.3, "\(body) froze at \(start)")
            }
        }
    }

    /// Working bots move more than idle ones.
    func testBusyIsLivelier() {
        for body in bodies {
            func travel(_ e: Double) -> Double {
                var sum = 0.0, prev = Gaze.sample(for: body, at: 200, seed: 8, energy: e)
                for i in 1..<3000 {
                    let g = Gaze.sample(for: body, at: 200 + Double(i) / 60, seed: 8, energy: e)
                    sum += abs(g.tilt - prev.tilt) + abs(Double(g.sway.height - prev.sway.height)) * 3
                    prev = g
                }
                return sum
            }
            XCTAssertGreaterThan(travel(Gaze.busy), travel(Gaze.idle) * 1.2, "\(body) busy not livelier")
        }
    }

    /// No teleporting: at 60 fps nothing jumps far between two frames (under 10 degrees, and about 5% of the avatar).
    func testMotionIsSmooth() {
        for body in bodies {
            for energy in [Gaze.idle, Gaze.busy] {
                var prev = Gaze.sample(for: body, at: 500, seed: 4, energy: energy)
                for i in 1..<6000 {
                    let g = Gaze.sample(for: body, at: 500 + Double(i) / 60, seed: 4, energy: energy)
                    XCTAssertLessThan(abs(g.tilt - prev.tilt), 10, "\(body) tilt jumps")
                    XCTAssertLessThan(abs(g.offset.width - prev.offset.width), 2.5, "\(body) face jumps")
                    XCTAssertLessThan(abs(g.offset.height - prev.offset.height), 2.5, "\(body) face jumps")
                    XCTAssertLessThan(abs(g.sway.width - prev.sway.width), 2.5, "\(body) body jumps")
                    XCTAssertLessThan(abs(g.sway.height - prev.sway.height), 2.5, "\(body) body jumps")
                    prev = g
                }
            }
        }
    }

    func testReduceMotionIsNearlyStill() {
        for i in 0..<2000 {
            let r = BotAvatar.pose(for: .ghost, at: 50 + Double(i) * 0.05, seed: 2, busy: 1, reduceMotion: true)
            XCTAssertLessThan(abs(r.tilt), 4); XCTAssertLessThan(abs(r.sway.height), 1)
        }
    }

    /// Idle bots do not move at all: the rest pose at any time, eyes open.
    func testIdleIsTheRestPose() {
        for body in bodies {
            for i in 0..<500 {
                let t = Double(i) * 0.37
                XCTAssertEqual(BotAvatar.pose(for: body, at: t, seed: 7, busy: 0), GazePose())
                XCTAssertEqual(BotAvatar.pose(for: body, at: t, seed: 7, busy: 0, reduceMotion: true), GazePose())
            }
        }
    }

    /// While active (and mid-ramp) the avatar moves; it eases from rest to full motion.
    func testActiveMovesAndRampsFromRest() {
        for body in bodies {
            var maxTilt = 0.0
            for i in 0..<2000 { maxTilt = max(maxTilt, abs(BotAvatar.pose(for: body, at: 900 + Double(i) * 0.05, seed: 7, busy: 1).tilt)) }
            XCTAssertGreaterThan(maxTilt, 14, "\(body) barely moves while active")
            let full = BotAvatar.pose(for: body, at: 901, seed: 7, busy: 1)
            let half = BotAvatar.pose(for: body, at: 901, seed: 7, busy: 0.5)
            XCTAssertEqual(half.tilt, full.tilt * 0.5, accuracy: 1e-9)
        }
    }

    /// Prints the biggest values reached, to compare amplitudes (not an assertion).
    func testPrintAmplitudes() {
        for energy in [Gaze.idle, Gaze.busy] {
            var mt = 0.0, ml = 0.0, ms = 0.0, mh = 0.0, lo: CGFloat = 1, hi: CGFloat = 1
            for body in bodies { for i in 0..<6000 {
                let g = Gaze.sample(for: body, at: Double(i) * 0.05, seed: 11, energy: energy)
                mt = max(mt, abs(g.tilt)); ml = max(ml, abs(g.offset.width)); ms = max(ms, abs(g.sway.width)); mh = max(mh, -g.sway.height)
                lo = min(lo, g.squash); hi = max(hi, g.squash)
            } }
            print("AMP energy=\(energy) tilt=\(mt) look=\(ml) sway=\(ms) lift=\(mh) squash=\(lo)...\(hi)")
        }
    }
}
