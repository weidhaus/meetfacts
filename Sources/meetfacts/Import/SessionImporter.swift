import AppKit
import Foundation

/// Files on their way into the library, one at a time: each is made into a
/// session (`MediaImport`), then handed to the transcription queue that
/// recordings use, so it is transcribed, told apart by speaker and summed
/// up like one.
///
/// One at a time because reading a two-hour video's audio is work, and the
/// queue behind it transcribes one at a time anyway. The first file of a
/// drop is shown in the window, when it is open, as soon as it is there.
@MainActor
final class SessionImporter {
    /// Where new sessions go: the recordings folder, read at each import.
    private let root: () -> URL
    /// The transcription queue's `enqueue`.
    private let enqueue: (URL) -> Void
    private var waiting: [(file: URL, owned: Bool, reveal: Bool)] = []
    private var busy = false

    init(root: @escaping () -> URL, enqueue: @escaping (URL) -> Void) {
        self.root = root
        self.enqueue = enqueue
    }

    /// Queue `files` for import, and say so when none of them can be.
    /// `owned`: copies made for this import (an app's file promise), removed
    /// once read. Returns how many were taken.
    @discardableResult
    func add(_ files: [URL], owned: Bool = false) -> Int {
        let taken = files.filter(MediaImport.accepts)
        let refused = files.count - taken.count
        if refused > 0 {
            Self.log("\(refused) file(s) not imported: not audio or video")
            if taken.isEmpty {
                notifyUser(
                    title: "Meetfacts — Nothing to transcribe",
                    body: files.count == 1
                        ? "\(files[0].lastPathComponent) isn’t audio or video Meetfacts can read."
                        : "None of the \(files.count) files is audio or video Meetfacts can read.",
                    id: "meetfacts.import.refused")
            }
        }
        for (i, file) in taken.enumerated() {
            waiting.append((file, owned, i == 0))
        }
        next()
        return taken.count
    }

    private func next() {
        guard !busy, !waiting.isEmpty else { return }
        busy = true
        let job = waiting.removeFirst()
        let root = root()
        Self.log("importing \(job.file.lastPathComponent)")
        Task.detached(priority: .userInitiated) { [weak self] in
            let outcome: Result<MediaImport.Imported, Error>
            do {
                outcome = .success(try await MediaImport.makeSession(from: job.file, in: root))
            } catch {
                outcome = .failure(error)
            }
            if job.owned { try? FileManager.default.removeItem(at: job.file) }
            await self?.finished(job.file, outcome, reveal: job.reveal)
        }
    }

    private func finished(_ file: URL, _ outcome: Result<MediaImport.Imported, Error>, reveal: Bool) {
        busy = false
        switch outcome {
        case .success(let imported):
            Self.log("\(file.lastPathComponent) → \(imported.dir.lastPathComponent)")
            enqueue(imported.dir)
            // A window that is closed reads the library afresh when it opens.
            let library = SessionsWindowController.shared
            if library.isShowing {
                library.model.reload { [weak library] in
                    guard reveal, let library else { return }
                    library.model.reveal(imported.dir.lastPathComponent)
                }
            }
        case .failure(let error):
            Self.log("\(file.lastPathComponent) not imported: \(error)")
            let why = "\(error)"
            notifyUser(
                title: "Meetfacts — Couldn’t transcribe \(file.lastPathComponent)",
                body: why.prefix(1).uppercased() + String(why.dropFirst()) + ". The file is unchanged.",
                id: "meetfacts.import.failed.\(file.lastPathComponent)")
        }
        next()
    }

    nonisolated static func log(_ message: String) {
        logError(Data("import · \(message)\n".utf8))
    }
}
