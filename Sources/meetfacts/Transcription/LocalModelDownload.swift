import Foundation

/// Settings › Models' Download button, and `meetfacts models download`:
/// fetch the files of one model at its pinned revision from Hugging Face,
/// then install them with `LocalModelStore.importModel` — the same checks
/// and the same copy as `meetfacts models import`.
///
/// Only ever started by the person. Nothing calls this on its own: not a
/// missing model, not a failed load, not a damaged copy. FluidAudio's own
/// downloader stays switched off (ModelFetch). Each file is asked for by
/// path at one revision, and the import hashes every one against the list
/// compiled into this build, so what gets installed is that revision or
/// nothing — a different file from the server, or from anything in between,
/// is refused rather than installed.
struct LocalModelDownload: Sendable {
    static let huggingFace = URL(string: "https://huggingface.co")!

    /// Where the files are asked for. Only a check points it elsewhere.
    var base = huggingFace

    /// Hugging Face's address for one file of one repository at one revision.
    func url(of model: LocalModel, _ path: String) -> URL {
        base.appending(path: "\(model.repository)/resolve/\(model.pin.revision)/\(path)")
    }

    /// The bytes a download of `model` transfers.
    static func size(of model: LocalModel) -> Int64 {
        model.pin.files.reduce(0) { $0 + $1.size }
    }

    /// Download every file of `model`'s pinned revision into a folder of the
    /// store's own, import that folder, and delete it. `progress` is told the
    /// bytes received so far and the total. Cancelling the task stops the
    /// transfer, and nothing is installed or replaced unless the import at
    /// the end succeeds.
    @discardableResult
    func install(
        _ model: LocalModel, into store: LocalModelStore,
        progress: @escaping @Sendable (_ received: Int64, _ total: Int64) -> Void = { _, _ in }
    ) async throws -> LocalModelReceipt {
        let fm = FileManager.default
        // One name per model, cleared first: a download cut off by quitting
        // leaves its folder behind, and this is where it gets cleaned up.
        let folder = store.root.appendingPathComponent(".download-\(model.folder)", isDirectory: true)
        try? fm.removeItem(at: folder)
        defer { try? fm.removeItem(at: folder) }
        do {
            try fm.createDirectory(at: store.root, withIntermediateDirectories: true)
            try fm.createDirectory(
                at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        } catch {
            throw LocalModelProblem.downloadFailed(model, error.localizedDescription)
        }

        let total = Self.size(of: model)
        var received: Int64 = 0
        for file in model.pin.files {
            try Task.checkCancellation()
            let before = received
            do {
                try await fetch(
                    url(of: model, file.path), size: file.size, to: folder.appendingPathComponent(file.path)
                ) { progress(before + $0, total) }
            } catch {
                if Task.isCancelled { throw CancellationError() }
                throw LocalModelProblem.downloadFailed(
                    model, "\(file.path): \((error as? Refused)?.description ?? error.localizedDescription)")
            }
            received += file.size
        }
        do {
            return try store.importModel(from: folder, as: model)
        } catch LocalModelProblem.notThisRevision(_, let paths) {
            throw LocalModelProblem.downloadFailed(
                model, "\(paths.joined(separator: ", ")) arrived different from revision "
                    + "\(model.pin.revision.prefix(12))")
        }
    }

    /// Why one file was not accepted, in words.
    struct Refused: Error, CustomStringConvertible {
        let description: String
    }

    /// One file, written to `destination`. Anything but a 200 is refused, so
    /// is a body larger than the file is known to be, and so is a redirect
    /// from https to plain http.
    private func fetch(
        _ url: URL, size: Int64, to destination: URL, progress: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let transfer = Transfer(limit: size, destination: destination, progress: progress)
        // Ephemeral: no cookies and no cache, so nothing about this request
        // is kept anywhere once it is over.
        let session = URLSession(configuration: .ephemeral, delegate: transfer, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.downloadTask(with: url)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
                transfer.start(task, done)
            }
        } onCancel: {
            task.cancel()
        }
    }

    private final class Transfer: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let limit: Int64
        private let destination: URL
        private let progress: @Sendable (Int64) -> Void
        private let lock = NSLock()
        private var done: CheckedContinuation<Void, Error>?
        private var refusal: Error?

        init(limit: Int64, destination: URL, progress: @escaping @Sendable (Int64) -> Void) {
            self.limit = limit
            self.destination = destination
            self.progress = progress
        }

        func start(_ task: URLSessionDownloadTask, _ done: CheckedContinuation<Void, Error>) {
            lock.withLock { self.done = done }
            task.resume()
        }

        private func refuse(_ error: Error) {
            lock.withLock { if refusal == nil { refusal = error } }
        }

        func urlSession(
            _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
        ) {
            guard totalBytesWritten <= limit else {
                refuse(Refused(description: "the server sent more than the \(limit) bytes this file has"))
                downloadTask.cancel()
                return
            }
            progress(totalBytesWritten)
        }

        /// The file has to be moved before this returns; URLSession deletes it after.
        func urlSession(
            _ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL
        ) {
            let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
            guard status == 200 else {
                refuse(Refused(description: "Hugging Face answered HTTP \(status)"))
                return
            }
            // Again here: a small body can arrive whole before any progress is reported.
            let size = (try? location.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            guard Int64(size) <= limit else {
                refuse(Refused(description: "the server sent more than the \(limit) bytes this file has"))
                return
            }
            do {
                try FileManager.default.createDirectory(
                    at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
                try FileManager.default.moveItem(at: location, to: destination)
            } catch {
                refuse(error)
            }
        }

        func urlSession(
            _ session: URLSession, task: URLSessionTask,
            willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
            completionHandler: @escaping (URLRequest?) -> Void
        ) {
            // Hugging Face sends large files from a CDN on another host, so
            // the host may change. Integrity does not rest on where a file
            // comes from — the import checks its hash — but a downgrade to
            // plain http would show anyone on the network what is fetched.
            let downgrade = task.originalRequest?.url?.scheme == "https" && request.url?.scheme != "https"
            completionHandler(downgrade ? nil : request)
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (done, refusal) = lock.withLock {
                defer { self.done = nil }
                return (self.done, self.refusal)
            }
            if let failure = refusal ?? error {
                done?.resume(throwing: failure)
            } else {
                done?.resume()
            }
        }
    }
}
