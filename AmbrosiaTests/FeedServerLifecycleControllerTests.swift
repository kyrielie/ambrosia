import XCTest
@testable import Ambrosia

@MainActor
final class FeedServerLifecycleControllerTests: XCTestCase {

    func testStartWithNilDependenciesDoesNotAllocateServer() {
        let controller = FeedServerLifecycleController()
        controller.start(library: nil, metaDB: nil, collectionStore: nil, activePath: nil)
        XCTAssertNil(controller.feedServer)
    }

    func testStartAndWaitWithNilDependenciesReturnsFalse() async {
        let controller = FeedServerLifecycleController()
        let started = await controller.startAndWaitUntilListening(
            library: nil,
            metaDB: nil,
            collectionStore: nil,
            activePath: nil,
            timeout: 0.1
        )
        XCTAssertFalse(started)
        XCTAssertNil(controller.feedServer)
    }

    func testDetachForTeardownClearsReference() {
        let controller = FeedServerLifecycleController()
        XCTAssertNil(controller.detachForTeardown())
        XCTAssertNil(controller.feedServer)
    }
}
