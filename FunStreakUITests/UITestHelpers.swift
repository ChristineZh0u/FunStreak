import XCTest

/// Waits that hold up on a busy simulator: wait for a state, never sleep for a fixed time.
extension XCUIElement {
    /// True once the element exists AND can take a tap (on screen, not covered, not mid-animation).
    @discardableResult
    func waitUntilHittable(timeout: TimeInterval = 10) -> Bool {
        let p = NSPredicate(format: "exists == true AND hittable == true")
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: p, object: self)], timeout: timeout) == .completed
    }

    /// True once the element is gone.
    @discardableResult
    func waitUntilGone(timeout: TimeInterval = 10) -> Bool {
        let p = NSPredicate(format: "exists == false")
        return XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: p, object: self)], timeout: timeout) == .completed
    }

    /// Taps once the element can be tapped, then waits for `done`. A busy simulator can drop a tap, so it tries again
    /// (up to `attempts` times) while `done` is still false. Returns whether `done` became true.
    @discardableResult
    func tapUntil(attempts: Int = 4, timeout: TimeInterval = 6, _ done: () -> Bool) -> Bool {
        for _ in 0..<attempts {
            if done() { return true }
            if waitUntilHittable(timeout: timeout) { tap() }
            let deadline = Date().addingTimeInterval(timeout)
            while Date() < deadline {
                if done() { return true }
                RunLoop.current.run(until: Date().addingTimeInterval(0.25))
            }
        }
        return done()
    }
}

extension XCTestCase {
    /// Dismisses system alerts (Screen Time, notifications) that pop up over the app. The monitor runs when the test
    /// next touches the app and an alert is in the way; it never grants access.
    func dismissSystemAlerts() {
        addUIInterruptionMonitor(withDescription: "System alert") { alert in
            for label in ["Don’t Allow", "Don't Allow", "Not Now", "Cancel", "OK"] {
                let button = alert.buttons[label]
                if button.exists { button.tap(); return true }
            }
            return false
        }
    }

    /// Waits until `element` is gone, so the next tap does not land on a closing popover or sheet.
    func waitGone(_ element: XCUIElement, timeout: TimeInterval = 10, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.waitUntilGone(timeout: timeout), "\(element) did not go away", file: file, line: line)
    }
}

extension XCUIApplication {
    /// The real back button of a navigation bar, found by its system identifier.
    func backButton(in bar: XCUIElement) -> XCUIElement { bar.buttons["BackButton"] }
}
