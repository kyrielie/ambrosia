import Foundation

/// Central coordinator for memory-pressure cache trimming across `LibrarySession`,
/// `CalibreLibrary`, `AmbrosiaMetaDB`, `LocalFeedServer`, and semantic search pools.
@MainActor
final class CacheRegistry {
    enum MemoryPressureLevel: Sendable {
        case warning
        case critical
    }

    static let shared = CacheRegistry()

    private var handlers: [UUID: (name: String, handler: (MemoryPressureLevel) async -> Void)] = [:]
    private var pressureSource: DispatchSourceMemoryPressure?

    private init() {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            guard let self, let activeSource = self.pressureSource else { return }
            let event = activeSource.data
            let level: MemoryPressureLevel = event.contains(.critical) ? .critical : .warning
            Task { @MainActor in
                await self.handleMemoryPressure(level)
            }
        }
        source.resume()
        self.pressureSource = source
    }

    @discardableResult
    func register(name: String, handler: @escaping (MemoryPressureLevel) async -> Void) -> UUID {
        let id = UUID()
        handlers[id] = (name, handler)
        return id
    }

    func unregister(_ id: UUID) {
        handlers.removeValue(forKey: id)
    }

    func handleMemoryPressure(_ level: MemoryPressureLevel) async {
        let snapshot = Array(handlers.values)
        for entry in snapshot {
            await entry.handler(level)
        }
    }
}
