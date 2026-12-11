import XCTest
@testable import Ambrosia

@MainActor
final class AnnotationPersistenceTests: XCTestCase {

    struct TestError: Error, LocalizedError {
        var errorDescription: String? { "Database locked" }
    }

    func testSaveAnnotationSuccessDoesNotTriggerRollback() async {
        let insertedExp = expectation(description: "insert handler completes")
        var rollbackCalled = false

        let persistence = AnnotationPersistence(
            metaDB: nil,
            insertHandler: { _, _ in
                insertedExp.fulfill()
            },
            deleteHandler: { _, _ in }
        )

        let annotation = Annotation(spineIndex: 0, startChar: 10, endChar: 20, selectedText: "test", colorHex: "#FFD60A")
        persistence.saveAnnotation(annotation, calibreID: 42) {
            rollbackCalled = true
        }

        await fulfillment(of: [insertedExp], timeout: 2.0)
        XCTAssertFalse(rollbackCalled)
    }

    func testSaveAnnotationFailureTriggersRollback() async {
        let rollbackExp = expectation(description: "rollback invoked on save failure")

        let persistence = AnnotationPersistence(
            metaDB: nil,
            insertHandler: { _, _ in
                throw TestError()
            },
            deleteHandler: { _, _ in }
        )

        let annotation = Annotation(spineIndex: 0, startChar: 10, endChar: 20, selectedText: "test", colorHex: "#FFD60A")
        persistence.saveAnnotation(annotation, calibreID: 42) {
            rollbackExp.fulfill()
        }

        await fulfillment(of: [rollbackExp], timeout: 2.0)
    }

    func testDeleteAnnotationFailureTriggersRollback() async {
        let rollbackExp = expectation(description: "rollback invoked on delete failure")

        let persistence = AnnotationPersistence(
            metaDB: nil,
            insertHandler: { _, _ in },
            deleteHandler: { _, _ in
                throw TestError()
            }
        )

        persistence.removeAnnotation(id: UUID(), calibreID: 42) {
            rollbackExp.fulfill()
        }

        await fulfillment(of: [rollbackExp], timeout: 2.0)
    }
}
