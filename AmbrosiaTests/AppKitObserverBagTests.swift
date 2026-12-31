// SPDX-License-Identifier: GPL-3.0-only
import Foundation
import os
import Testing
@testable import Ambrosia

@Suite("AppKitObserverBag")
struct AppKitObserverBagTests {

    @Test("Notification observers fire while retained and stop after removeAll")
    func notificationDeliveryAndRemoveAll() {
        let center = NotificationCenter()
        let name = Notification.Name("Ambrosia.AppKitObserverBagTests.RemoveAll")
        let bag = AppKitObserverBag()
        let fireCount = OSAllocatedUnfairLock(initialState: 0)

        bag.addObserver(forName: name, center: center, queue: nil) { _ in
            fireCount.withLock { $0 += 1 }
        }
        #expect(!bag.isEmpty)

        center.post(name: name, object: nil)
        #expect(fireCount.withLock { $0 } == 1)

        bag.removeAll()
        #expect(bag.isEmpty)

        center.post(name: name, object: nil)
        #expect(fireCount.withLock { $0 } == 1)
    }

    @Test("Notification observers are automatically deregistered on deinit")
    func automaticDeregistrationOnDeinit() {
        let center = NotificationCenter()
        let name = Notification.Name("Ambrosia.AppKitObserverBagTests.Deinit")
        let fireCount = OSAllocatedUnfairLock(initialState: 0)

        do {
            let bag = AppKitObserverBag()
            bag.addObserver(forName: name, center: center, queue: nil) { _ in
                fireCount.withLock { $0 += 1 }
            }
            center.post(name: name, object: nil)
            #expect(fireCount.withLock { $0 } == 1)
        }

        center.post(name: name, object: nil)
        #expect(fireCount.withLock { $0 } == 1)
    }
}
