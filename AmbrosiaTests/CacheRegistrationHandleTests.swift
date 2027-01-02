// SPDX-License-Identifier: GPL-3.0-only
import XCTest
@testable import Ambrosia

@MainActor
final class CacheRegistrationHandleTests: XCTestCase {
    func testHandleReceivesPressureUntilInvalidated() async {
        var levels: [CacheRegistry.MemoryPressureLevel] = []
        let handle = CacheRegistry.shared.registerHandle(name: "CacheRegistrationHandleTests.invalidate") { level in
            levels.append(level)
        }

        await CacheRegistry.shared.handleMemoryPressure(.warning)
        XCTAssertEqual(levels, [.warning])

        handle.invalidate()
        handle.invalidate()
        await Task.yield()

        await CacheRegistry.shared.handleMemoryPressure(.critical)
        XCTAssertEqual(levels, [.warning])
    }

    func testHandleAutoUnregistersOnDeinit() async {
        var callCount = 0
        var handle: CacheRegistrationHandle? = CacheRegistry.shared.registerHandle(
            name: "CacheRegistrationHandleTests.deinit"
        ) { _ in
            callCount += 1
        }
        XCTAssertNotNil(handle)

        await CacheRegistry.shared.handleMemoryPressure(.backgroundIdle)
        XCTAssertEqual(callCount, 1)

        handle = nil
        await Task.yield()

        await CacheRegistry.shared.handleMemoryPressure(.warning)
        XCTAssertEqual(callCount, 1)
    }
}
