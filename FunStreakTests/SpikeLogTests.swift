import XCTest
@testable import FunStreak

final class SpikeLogTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        defaults = UserDefaults(suiteName: "SpikeLogTests")
        defaults.removePersistentDomain(forName: "SpikeLogTests")
    }

    private func settle() {
        let done = expectation(description: "main")
        DispatchQueue.main.async { done.fulfill() }
        wait(for: [done], timeout: 1)
    }

    func testLinesSummaryAndText() {
        let log = SpikeLog(defaults: defaults)
        log.add(.pass, "1 account", "id abc", at: Date(timeIntervalSince1970: 0))
        log.add(.fail, "6 edit must fail", "the edit was saved", at: Date(timeIntervalSince1970: 60))
        log.add(.info, "push")
        settle()
        XCTAssertEqual(log.summary, "1 pass, 1 fail")
        XCTAssertTrue(log.text.contains("1970-01-01T00:00:00Z PASS 1 account: id abc"))
        XCTAssertTrue(log.text.contains("FAIL 6 edit must fail: the edit was saved"))
        XCTAssertTrue(log.text.hasPrefix("Fun Streak M0 spike log (1 pass, 1 fail)"))
    }

    func testLogSurvivesRelaunchAndClears() {
        let log = SpikeLog(defaults: defaults)
        log.add(.pass, "3 accept")
        settle()
        XCTAssertEqual(SpikeLog(defaults: defaults).lines.map(\.check), ["3 accept"])
        log.clear()
        XCTAssertTrue(SpikeLog(defaults: defaults).lines.isEmpty)
    }
}
