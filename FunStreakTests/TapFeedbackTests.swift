import XCTest
@testable import FunStreak

final class TapFeedbackTests: XCTestCase {
    func testOnlyTheFirstCallerRunsUntilItEnds() {
        var g = InFlightGuard()
        XCTAssertTrue(g.begin())
        XCTAssertFalse(g.begin(), "a second tap while the first runs does nothing")
        g.end()
        XCTAssertTrue(g.begin(), "it comes back after the action ends")
    }

    func testADoubleTapOnACheckInIsIgnored() {
        var gate = TapGate()
        let t = Date(timeIntervalSince1970: 1_800_000_000)
        XCTAssertTrue(gate.accept(at: t))
        XCTAssertFalse(gate.accept(at: t.addingTimeInterval(0.2)), "a quick second tap would undo the check-in")
        XCTAssertFalse(gate.accept(at: t.addingTimeInterval(0.59)))
        XCTAssertTrue(gate.accept(at: t.addingTimeInterval(0.7)), "a later tap is a real one")
    }

    func testTheSiblingsOfARunningButtonWait() {
        let gate = ActionGate()
        XCTAssertFalse(gate.busy)
        gate.enter()
        XCTAssertTrue(gate.busy)
        gate.enter()
        gate.leave()
        XCTAssertTrue(gate.busy, "still one running")
        gate.leave(); gate.leave()
        XCTAssertFalse(gate.busy, "never below zero")
    }

    @MainActor
    func testManyTapsOnTheHeartAreOneWriteWithTheLastValue() async throws {
        let d = LastWinsDebouncer(delay: .milliseconds(80))
        var writes: [Int] = []
        for i in 1...5 { d.submit { writes.append(i) } }
        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(writes, [5], "one write, the last state")
        d.submit { writes.append(6) }
        d.cancel()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(writes, [5], "a cancelled write never runs")
    }
}
