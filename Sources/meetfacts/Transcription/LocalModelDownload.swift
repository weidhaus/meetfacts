import Foundation
import Network

/// Settings › Models' Download button, and `meetfacts models download`:
/// fetch the files of one model at its pinned revision from Hugging Face,
/// then install them with `LocalModelStore.importModel` — the same checks
/// and the same copy as `meetfacts models import`. When HoldFn already
/// downloaded the same files, they are imported from its folder instead and
/// nothing is fetched (`reuse`).
///
/// Only ever started by the person. Nothing calls this on its own: not a
/// missing model, not a failed load, not a damaged copy — the one exception
/// is the welcome window's download, cut off by the network, which goes
/// again once when the Mac is back online (`DownloadRetry`). FluidAudio's own
/// downloader stays switched off (ModelFetch). Each file is asked for by
/// path at one revision, and the import hashes every one against the list
/// compiled into this build, so what gets installed is that revision or
/// nothing — a different file from the server, or from anything in between,
/// is refused rather than installed.
struct LocalModelDownload: Sendable {
    static let huggingFace = URL(string: "https://huggingface.co")!

    /// Where the files are asked for. Only a check points it elsewhere.
    var base = huggingFace

    /// FluidAudio's own model folder, where HoldFn keeps its Parakeet copy.
    static let fluidAudio = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/FluidAudio/Models", isDirectory: true)

    /// Where a copy of the same files may already be on this Mac. Only a
    /// check points it elsewhere or turns it off.
    var nearby: URL? = fluidAudio

    /// Install `model` from the copy already on this Mac, if every file in it
    /// is the pinned revision: the same `importModel` as a download, so a copy
    /// that differs in one byte is refused and nothing changes. Nil when there
    /// is no such copy; the download then goes ahead as before.
    func reuse(_ model: LocalModel, into store: LocalModelStore) -> LocalModelReceipt? {
        guard let nearby else { return nil }
        let folder = nearby.appendingPathComponent(model.folder, isDirectory: true)
        guard FileManager.default.fileExists(atPath: folder.path) else { return nil }
        return try? store.importModel(from: folder, as: model)
    }

    /// Hugging Face's address for one file of one repository at one revision.
    func url(of model: LocalModel, _ path: String) -> URL {
        base.appending(path: "\(model.repository)/resolve/\(model.pin.revision)/\(model.remotePath(path))")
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
        if let receipt = reuse(model, into: store) {
            progress(Self.size(of: model), Self.size(of: model))
            return receipt
        }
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
            throw DownloadTrouble.of(error).map { LocalModelProblem.cannotDownload(model, $0) }
                ?? LocalModelProblem.downloadFailed(model, error.localizedDescription)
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
                if let trouble = DownloadTrouble.of(error) { throw LocalModelProblem.cannotDownload(model, trouble) }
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

/// Why a download stopped, when it is one of the four that happen to people
/// and that they can do something about. The transfer's own words reached
/// the welcome window as they were: "…Hugging Face: Preprocessor.mlmodelc/
/// coremldata.bin: The Internet connection appears to be offline.. Nothing
/// was installed".
enum DownloadTrouble: Equatable, Sendable {
    /// This Mac has no connection: the route goes, and comes back
    /// (`DownloadRetry`).
    case offline
    /// The Mac is online and Hugging Face did not answer — down, slow, or its
    /// name not found. No route changes, so nothing waits for one.
    case noAnswer
    case diskFull, notAllowed

    /// Read off the error and the errors under it; nil for anything else,
    /// which keeps its own words. Pure.
    static func of(_ error: Error) -> DownloadTrouble? {
        for cause in causes(error) {
            switch (cause.domain, cause.code) {
            case (NSURLErrorDomain, NSURLErrorNotConnectedToInternet), (NSURLErrorDomain, NSURLErrorNetworkConnectionLost),
                (NSURLErrorDomain, NSURLErrorDataNotAllowed):
                return .offline
            case (NSURLErrorDomain, NSURLErrorTimedOut), (NSURLErrorDomain, NSURLErrorCannotConnectToHost),
                (NSURLErrorDomain, NSURLErrorCannotFindHost), (NSURLErrorDomain, NSURLErrorDNSLookupFailed),
                (NSPOSIXErrorDomain, Int(ENETDOWN)), (NSPOSIXErrorDomain, Int(ENETUNREACH)),
                (NSPOSIXErrorDomain, Int(EHOSTUNREACH)):
                return .noAnswer
            case (NSCocoaErrorDomain, NSFileWriteOutOfSpaceError), (NSPOSIXErrorDomain, Int(ENOSPC)),
                (NSPOSIXErrorDomain, Int(EDQUOT)):
                return .diskFull
            case (NSCocoaErrorDomain, NSFileWriteNoPermissionError), (NSCocoaErrorDomain, NSFileWriteVolumeReadOnlyError),
                (NSPOSIXErrorDomain, Int(EACCES)), (NSPOSIXErrorDomain, Int(EPERM)), (NSPOSIXErrorDomain, Int(EROFS)):
                return .notAllowed
            default:
                continue
            }
        }
        return nil
    }

    /// `error` and the errors under it, a few levels down.
    private static func causes(_ error: Error, depth: Int = 0) -> [NSError] {
        guard depth < 4 else { return [] }
        let ns = error as NSError
        return [ns] + ns.underlyingErrors.flatMap { causes($0, depth: depth + 1) }
    }

    /// The room a download of `model` takes while it installs: its files,
    /// then the import's copy of them beside the download, and a tenth more.
    static func room(for model: LocalModel) -> Int64 {
        LocalModelDownload.size(of: model) * 22 / 10
    }

    /// Whether that fits in `available` bytes. Pure.
    static func fits(_ model: LocalModel, available: Int64) -> Bool {
        available >= room(for: model)
    }
}

/// Back online: a return to a usable route from none. `NWPathMonitor`
/// reports every change of route — Wi-Fi roaming, a VPN coming up — and
/// only that one is news. Pure.
struct NetworkReturn {
    private var online: Bool?

    /// True when this update is the Mac coming back online.
    mutating func update(online now: Bool) -> Bool {
        defer { online = now }
        return online == false && now
    }
}

/// Calls `retry` when the Mac comes back online (`NetworkReturn`), once the
/// route has held for `settle` seconds. Lives as long as the process.
@MainActor
final class DownloadRetry {
    static let settle: TimeInterval = 3
    private let monitor = NWPathMonitor()
    private var network = NetworkReturn()
    private var pending: DispatchWorkItem?
    private var started = false

    func start(_ retry: @escaping @MainActor () -> Void) {
        guard !started else { return }
        started = true
        monitor.pathUpdateHandler = { path in
            let online = path.status == .satisfied
            MainActor.assumeIsolated { self.update(online, retry) }
        }
        monitor.start(queue: .main)
    }

    private func update(_ online: Bool, _ retry: @escaping @MainActor () -> Void) {
        guard network.update(online: online) else {
            if !online { pending?.cancel() }
            return
        }
        pending?.cancel()
        let work = DispatchWorkItem { [self] in
            MainActor.assumeIsolated {
                guard monitor.currentPath.status == .satisfied else { return }
                retry()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.settle, execute: work)
    }
}
