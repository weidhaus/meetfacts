import Foundation

/// One writer at a time of the voice file and a session's speaker files,
/// across processes: the app and `meetfacts speakers` (meetfacts#75). Each
/// reads a file whole and writes it back, so two at once lost one's change:
/// a rename gone, or written over a newer one. In the app every writer runs
/// on the main actor; the CLI is another process, so the lock is a file's
/// (`flock`), `speakers.json.lock` beside the voice file, kept with it.
enum SpeakerStoreLock {
    static var url: URL { SpeakerRegistry.url.appendingPathExtension("lock") }

    /// Held by the other process for longer than anyone should wait.
    struct Busy: Error, CustomStringConvertible {
        var description: String { "Meetfacts is changing the voice profiles right now — try again in a moment" }
    }

    /// `body` with the lock held, waited for up to `wait` seconds. Where the
    /// lock file can't be made or locked (a volume without `flock`), `body`
    /// runs as it did before there was a lock.
    static func with<T>(at url: URL = url, wait: TimeInterval = 5, _ body: () throws -> T) throws -> T {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return try body() }
        defer { close(fd) }
        let deadline = Date().addingTimeInterval(wait)
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            let error = errno
            guard error == EWOULDBLOCK else { return try body() }
            guard Date() < deadline else { throw Busy() }
            usleep(20_000)
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
