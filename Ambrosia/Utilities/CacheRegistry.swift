import Darwin
import Foundation

/// Central coordinator for memory-pressure and background-idle cache trimming across
/// `LibrarySession`, `CalibreLibrary`, `AmbrosiaMetaDB`, `LocalFeedServer`,
/// `LibraryDisplayController`, and semantic search pools.
@MainActor
final class CacheRegistry {
    enum MemoryPressureLevel: Sendable, Equatable {
        case backgroundIdle
        case warning
        case critical
    }

    static let shared = CacheRegistry()

    private var handlers: [UUID: (name: String, handler: (MemoryPressureLevel) async -> Void)] = [:]
    private var pressureSource: DispatchSourceMemoryPressure?
    private var idleTrimTask: Task<Void, Never>?

    var hasScheduledIdleTrim: Bool {
        idleTrimTask != nil
    }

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

    /// Schedules a debounced `.backgroundIdle` trim after the app resigns active or hides.
    /// Cancelled automatically if the app becomes active again before `delay` elapses.
    func scheduleBackgroundIdleTrim(after delay: Duration = .seconds(45)) {
        idleTrimTask?.cancel()
        idleTrimTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: delay)
            guard !Task.isCancelled, let self else { return }
            self.idleTrimTask = nil
            await self.handleMemoryPressure(.backgroundIdle)
        }
    }

    func cancelBackgroundIdleTrim() {
        idleTrimTask?.cancel()
        idleTrimTask = nil
    }

    func handleMemoryPressure(_ level: MemoryPressureLevel) async {
        let snapshot = Array(handlers.values)
        for entry in snapshot {
            await entry.handler(level)
        }
        // Prompt libmalloc to return empty large slabs (e.g. MALLOC_LARGE empty regions)
        // and unused magazine pages back to the OS after caches are dropped.
        _ = malloc_zone_pressure_relief(nil, 0)
    }
}
