import Foundation

/// A file source follows an inode. The directory source catches replacement
/// saves and watches the nearest existing ancestor before the first save.
@MainActor
final class ConfigurationWatcher {
    private final class Watch {
        let source: DispatchSourceFileSystemObject
        let url: URL

        init?(_ url: URL, directory: Bool, changed: @escaping @MainActor () -> Void) {
            let fd = open(url.path, O_EVTONLY | O_CLOEXEC | (directory ? O_DIRECTORY : 0))
            guard fd >= 0 else { return nil }
            self.url = url
            source = DispatchSource.makeFileSystemObjectSource(
                fileDescriptor: fd, eventMask: [.write, .extend, .attrib, .rename, .delete, .revoke],
                queue: .main)
            source.setCancelHandler { close(fd) }
            source.setEventHandler { MainActor.assumeIsolated { changed() } }
            source.resume()
        }

        func matches(_ path: URL) -> Bool {
            var watched = stat(), current = stat()
            return fstat(source.handle, &watched) == 0 && stat(path.path, &current) == 0
                && watched.st_dev == current.st_dev && watched.st_ino == current.st_ino
        }

        deinit { source.cancel() }
    }

    private let url: URL
    private var file: Watch?
    private var directory: Watch?
    private var pending: Task<Void, Never>?
    private let receive: (Result<String, Error>) -> Void

    init(url: URL, receive: @escaping (Result<String, Error>) -> Void) {
        self.url = url
        self.receive = receive
        refreshSources()
    }

    @discardableResult
    private func refreshSources() -> Bool {
        let parent = url.deletingLastPathComponent()
        if directory?.url != parent || directory?.matches(parent) != true {
            var candidate = parent
            while directory?.matches(candidate) != true {
                if let watch = Watch(candidate, directory: true, changed: { [weak self] in
                    guard let self, self.refreshSources() else { return }
                    self.schedule()
                }) {
                    directory = watch
                    break
                }
                guard candidate.path != "/" else { break }
                candidate.deleteLastPathComponent()
            }
        }
        if file?.matches(url) == true { return false }
        let existed = file != nil
        file = Watch(url, directory: false) { [weak self] in
            self?.refreshSources()
            self?.schedule()
        }
        return existed || file != nil
    }

    func cancelPending() {
        pending?.cancel()
        pending = nil
    }

    func schedule() {
        cancelPending()
        let path = url
        pending = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
            let result = await Task.detached(priority: .utility) {
                Result { try HarfConfiguration.readText(at: path) }
            }.value
            guard !Task.isCancelled, let self else { return }
            self.pending = nil
            self.receive(result)
        }
    }

    deinit { pending?.cancel() }
}
