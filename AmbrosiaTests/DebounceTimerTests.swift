import os
import XCTest
@testable import Ambrosia

/// Coverage for `DebounceTimer` (`Ambrosia/Utilities/DebounceTimer.swift`).
/// Timing-based (`DispatchWorkItem`/`queue.asyncAfter`), so these use
/// `XCTestExpectation` rather than synchronous assertions, with a short
/// configured delay and an explicit background queue (the `queue:` init
/// param defaults to `.main`, which would need extra ceremony to test from
/// a synchronous XCTest method).
@MainActor
final class DebounceTimerTests: XCTestCase {

    private let delay: TimeInterval = 0.05
    private let queue = DispatchQueue.main

    func testSingleScheduleFiresOnce() {
        let timer = DebounceTimer(delay: delay, queue: queue)
        let fireCount = OSAllocatedUnfairLock(initialState: 0)
        let expectation = expectation(description: "fires once")

        timer.schedule {
            fireCount.withLock { $0 += 1 }
            expectation.fulfill()
        }

        waitForExpectations(timeout: 1.0)
        XCTAssertEqual(fireCount.withLock { $0 }, 1)
    }

    func testRescheduleBeforeFirstFiresCancelsFirst() {
        let timer = DebounceTimer(delay: delay, queue: queue)
        let firstCount = OSAllocatedUnfairLock(initialState: 0)
        let secondCount = OSAllocatedUnfairLock(initialState: 0)
        let expectation = expectation(description: "second action fires")

        timer.schedule { firstCount.withLock { $0 += 1 } }
        // Reschedule well before `delay` elapses so the first work item is
        // cancelled before it ever runs.
        queue.asyncAfter(deadline: .now() + delay / 4) {
            timer.schedule {
                secondCount.withLock { $0 += 1 }
                expectation.fulfill()
            }
        }

        waitForExpectations(timeout: 1.0)
        XCTAssertEqual(firstCount.withLock { $0 }, 0, "the superseded action must never fire")
        XCTAssertEqual(secondCount.withLock { $0 }, 1)
    }

    func testCancelBeforeDelayElapsedPreventsAction() {
        let timer = DebounceTimer(delay: delay, queue: queue)
        let fired = OSAllocatedUnfairLock(initialState: false)

        timer.schedule { fired.withLock { $0 = true } }
        timer.cancel()

        // Wait past the original delay on the same queue to confirm the
        // action never runs, rather than asserting immediately.
        let waited = expectation(description: "waited past original delay")
        queue.asyncAfter(deadline: .now() + delay * 3) {
            waited.fulfill()
        }
        waitForExpectations(timeout: 1.0)

        XCTAssertFalse(fired.withLock { $0 }, "cancel() must prevent the scheduled action from firing")
    }
}
