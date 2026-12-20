import Foundation
import Combine

// Editors often replace the file on save. Reopen descriptors before reloading
// so a second edit during the read is observed on the replacement file.
@MainActor
final class FileChanges {
    private let background: Bool
    private var opening: Task<Void, Never>?

    init(background: Bool = false) { self.background = background }

    private var watched: Set<URL>?
    private var sources: [DispatchSourceFileSystemObject] = []
    private var pending: Task<Void, Never>?
    private var fallback: AnyCancellable?

    @discardableResult
    func watch(_ paths: Set<URL>, changed: @escaping @MainActor () -> Void) -> Bool {
        guard paths != watched else { return false }
        install(paths, changed: changed)
        return true
    }

    private func install(_ paths: Set<URL>, changed: @escaping @MainActor () -> Void) {
        stop()
        watched = paths
        if background {
            opening = Task { [weak self] in
                let handles = await Task.detached(priority: .utility) { Self.openFiles(paths) }.value
                guard !Task.isCancelled, let self else {
                    for (_, fd) in handles where fd >= 0 { close(fd) }
                    return
                }
                attach(handles, paths: paths, changed: changed)
            }
        } else {
            attach(Self.openFiles(paths), paths: paths, changed: changed)
        }
    }

    private nonisolated static func openFiles(_ paths: Set<URL>) -> [(URL, Int32)] {
        paths.prefix(96).map { ($0, open($0.path, O_EVTONLY | O_NOFOLLOW)) }
    }

    private func attach(_ handles: [(URL, Int32)], paths: Set<URL>, changed: @escaping @MainActor () -> Void) {
        opening = nil
        var missing: [URL] = []
        for (url, fd) in handles {
            guard fd >= 0 else { missing.append(url); continue }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
                eventMask: [.write, .rename, .delete, .revoke], queue: .main)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { [weak self] in
                guard self?.pending == nil else { return }
                self?.pending = Task { [weak self] in
                    try? await Task.sleep(for: .milliseconds(120))
                    guard !Task.isCancelled, let self else { return }
                    self.install(paths, changed: changed)
                    changed()
                }
            }
            source.resume()
            sources.append(source)
        }
        let interval: TimeInterval = missing.isEmpty && paths.count <= 96 ? 60 : 5
        let deadline = Date().addingTimeInterval(60)
        fallback = Timer.publish(every: interval, on: .main, in: .common)
            .autoconnect().sink { [weak self, missing] now in
                guard let self, self.opening == nil else { return }
                self.opening = Task { [weak self] in
                    let appeared = await Task.detached(priority: .utility) {
                        missing.contains { FileManager.default.fileExists(atPath: $0.path) }
                    }.value
                    guard !Task.isCancelled, let self else { return }
                    self.opening = nil
                    guard now >= deadline || paths.count > 96 || appeared else { return }
                    self.install(paths, changed: changed)
                    changed()
                }
            }
    }

    func stop() {
        opening?.cancel()
        opening = nil
        watched = nil
        pending?.cancel()
        pending = nil
        fallback = nil
        sources.forEach { $0.cancel() }
        sources.removeAll()
    }
}
