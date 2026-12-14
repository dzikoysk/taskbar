import Foundation
import Combine

// Editors often replace the file on save. Reopen descriptors before reloading
// so a second edit during the read is observed on the replacement file.
@MainActor
final class FileChanges {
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
        var missing: [URL] = []
        for url in paths.prefix(96) {
            let fd = open(url.path, O_EVTONLY | O_NOFOLLOW)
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
                guard let self, now >= deadline || paths.count > 96 ||
                    missing.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return }
                self.install(paths, changed: changed)
                changed()
            }
    }

    func stop() {
        watched = nil
        pending?.cancel()
        pending = nil
        fallback = nil
        sources.forEach { $0.cancel() }
        sources.removeAll()
    }
}
