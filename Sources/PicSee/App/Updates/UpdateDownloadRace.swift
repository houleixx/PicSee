import Foundation

enum UpdateDownloadRace {
    typealias Report = @Sendable (Int64, Int64) -> Void
    typealias Transfer = @Sendable (URL, URL, @escaping Report) async throws -> Void

    private enum Event: Sendable {
        case received(Int, Int64, Int64)
        case finished(Int, Result<Void, Error>)
        case tick
    }

    static func run(
        from source: URL,
        progress: @MainActor @Sendable (Double) -> Void,
        interval: Duration = .seconds(8),
        transfer: @escaping Transfer,
        prepare: (URL) async throws -> URL
    ) async throws -> URL {
        try Task.checkCancellation()
        var urls = [source]
        if source.absoluteString.hasPrefix("https://github.com/houleixx/PicSee/releases/download/"),
           let proxy = URL(string: "https://picsee.pages.dev/download/" + source.lastPathComponent) {
            urls.append(proxy)
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let (events, sender) = AsyncStream<Event>.makeStream()
        var timer: Task<Void, Error>?
        defer { timer?.cancel(); sender.finish() }

        // Attempt IDs are unique, even if a stopped route is started again.
        // Late callbacks cannot replace the new file or retire the new attempt.
        var tasks: [Int: Task<Void, Never>] = [:]
        var active: [Int: URL] = [:]
        var received: [Int: Int64] = [:]
        var standby: URL?
        var sampling = true
        var baseline: Int64?
        var lastProgress = 0.0
        func file(_ id: Int) -> URL { directory.appendingPathComponent("\(id).dmg") }
        func start(_ url: URL) {
            let id = tasks.count
            let output = file(id)
            active[id] = url
            tasks[id] = Task {
                do {
                    try await transfer(url, output) { count, total in
                        sender.yield(.received(id, count, total))
                    }
                    sender.yield(.finished(id, .success(())))
                } catch {
                    sender.yield(.finished(id, .failure(error)))
                }
            }
        }
        for url in urls { start(url) }
        // Join canceled writers before removing their temporary directory.
        func stop() async {
            for task in tasks.values { task.cancel() }
            for task in tasks.values { await task.value }
        }
        do {
            for await event in events {
                try Task.checkCancellation()
                switch event {
                case let .received(id, count, total):
                    guard active[id] != nil else { continue }
                    received[id] = count
                    if total > 0 {
                        let fraction = Double(count) / Double(total)
                        if fraction - lastProgress >= 0.01 {
                            lastProgress = fraction
                            await progress(fraction)
                        }
                    }
                    if sampling, count >= 512 * 1024, let other = active.keys.first(where: { $0 != id }) {
                        sampling = false
                        standby = active.removeValue(forKey: other)
                        received.removeValue(forKey: other)
                        tasks[other]?.cancel()
                        baseline = count
                        timer = Task {
                            while !Task.isCancelled {
                                try await Task.sleep(for: interval)
                                sender.yield(.tick)
                            }
                        }
                    }
                case .tick:
                    guard let backup = standby, let count = received.values.max() else { continue }
                    if let baseline, count - baseline < 8 * 128 * 1024 {
                        // Keep the leading transfer alive while the backup catches up.
                        standby = nil
                        timer?.cancel()
                        start(backup)
                    }
                    baseline = count
                case let .finished(id, result):
                    guard active.removeValue(forKey: id) != nil else { continue }
                    received.removeValue(forKey: id)
                    do {
                        try result.get()
                        try Task.checkCancellation()
                        let stage = try await prepare(file(id))
                        await stop()
                        return stage
                    } catch is CancellationError {
                        throw CancellationError()
                    } catch let error as URLError where error.code == .cancelled {
                        throw error
                    } catch UpdateInstaller.Failure.unsupportedInstalledSignature {
                        throw UpdateInstaller.Failure.unsupportedInstalledSignature
                    } catch {
                        try Task.checkCancellation()
                        // Never retry a failed route, including HTTP 403 and 429.
                        if let backup = standby {
                            standby = nil
                            start(backup)
                        }
                        if active.isEmpty { throw error }
                        lastProgress = 0
                        await progress(0)
                    }
                }
            }
            throw CancellationError()
        } catch {
            await stop()
            throw error
        }
    }
}
