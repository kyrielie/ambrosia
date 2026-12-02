import Foundation
import Observation

/// Observable reader viewport and navigation state shared across `ReaderViewController` extensions.
@MainActor
@Observable
final class ReaderSessionState {
    var currentMode: ReadingMode = .scroll
    var currentColumn: Int = 0
    var totalColumns: Int = 1
    var currentHTML: String = ""
    var currentSpineIndex: Int = 0
    var isLayoutReady: Bool = false
    var pendingSpineLoad: (index: Int, restorePosition: RestorePosition)?
    var pendingRestorePosition: RestorePosition = .start
}
