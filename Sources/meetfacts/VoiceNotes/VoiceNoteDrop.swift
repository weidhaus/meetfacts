import AVFoundation
import AppKit

/// Audio dropped on the menu-bar icon is copied into the voice-note Inbox,
/// where `VoiceNoteWatcher` picks it up like anything else put there. A copy,
/// not a move: the original stays where you dragged it from. While the drag
/// is over the icon, `VoiceNoteDropOverlay` says what letting go will do.
///
/// The status item's button cannot be subclassed, so the drop is taken by the
/// delegate of the window the button sits in. AppKit's drag-and-drop guide:
/// "Either a window object or its delegate may implement these methods." The
/// overlay's panel has this as its delegate too, so it takes drops as well.
@MainActor
final class VoiceNoteDropTarget: NSObject, NSWindowDelegate, NSDraggingDestination {
    private weak var button: NSStatusBarButton?
    private let folders: VoiceNoteFolders
    private let overlay = VoiceNoteDropOverlay()
    private var detached = false
    /// The summary of the drag in progress, worked out once per drag: the
    /// overlay and the icon each send their own enter.
    private var current: (drag: Int, summary: VoiceNoteDropSummary)?
    /// Set by a drop, so the end of that drag leaves the "added" card up.
    private var dropped = false

    private static let types: [NSPasteboard.PasteboardType] =
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    /// One copy at a time, off the main thread so a large file cannot stall
    /// the menu bar.
    private static let copying: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(button: NSStatusBarButton, folders: VoiceNoteFolders) {
        self.button = button
        self.folders = folders
        super.init()
        overlay.panel.delegate = self
        overlay.panel.registerForDraggedTypes(Self.types)
        attach(retry: true)
    }

    /// The button may not be in its window yet while the app is starting, so
    /// one more try on the next turn of the run loop.
    private func attach(retry: Bool) {
        guard !detached else { return }
        guard let window = button?.window else {
            if retry {
                DispatchQueue.main.async { [weak self] in
                    MainActor.assumeIsolated { self?.attach(retry: false) }
                }
            } else {
                Self.log("no menu-bar window to take drops")
            }
            return
        }
        // Someone else's delegate is not ours to replace: no drops, said once.
        if let other = window.delegate {
            Self.log("the menu-bar window already has a delegate (\(type(of: other))) — not taking drops")
            return
        }
        window.delegate = self
        window.registerForDraggedTypes(Self.types)
        Self.log("taking drops on the menu-bar icon (\(type(of: window)))")
    }

    /// Stop taking drops: voice notes were switched off, or moved.
    func detach() {
        detached = true
        overlay.panel.unregisterDraggedTypes()
        overlay.panel.delegate = nil
        overlay.hide()
        guard let window = button?.window, window.delegate === self else { return }
        window.unregisterDraggedTypes()
        window.delegate = nil
    }

    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        dropped = false
        let summary = summary(of: sender)
        Self.log("drag over the icon: \(summary.count) to transcribe, \(summary.skipped) skipped")
        button?.highlight(summary.count > 0)
        overlay.show(summary, below: button?.window)
        return summary.count > 0 ? .copy : []
    }

    func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        summary(of: sender).count > 0 ? .copy : []
    }

    /// Leaving the icon for the overlay, or the overlay for the icon, is an
    /// exit and an enter: the short delay lets the enter cancel the hide.
    func draggingExited(_ sender: (any NSDraggingInfo)?) {
        button?.highlight(false)
        overlay.hide(after: 0.3)
    }

    func draggingEnded(_ sender: any NSDraggingInfo) {
        button?.highlight(false)
        if !dropped { overlay.hide() }
        current = nil
    }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        button?.highlight(false)
        let items = sender.draggingPasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self, NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) ?? []
        var taken = 0
        for item in items {
            if let promise = item as? NSFilePromiseReceiver {
                // An app that hands over a promise rather than a file (Mail,
                // Photos…) writes it straight into the Inbox.
                promise.receivePromisedFiles(
                    atDestination: folders.inbox, options: [:], operationQueue: Self.copying
                ) { url, error in
                    if let error { Self.log("\(url.lastPathComponent) not received: \(error)") }
                }
                taken += 1
            } else if let url = item as? URL, Self.isAudio(url) {
                copy(url)
                taken += 1
            }
        }
        guard taken > 0 else { return false }
        dropped = true
        overlay.showAdded(taken, below: button?.window)
        return true
    }

    /// What is being dragged, as the overlay will describe it. Lengths are
    /// read from the files' headers, which is quick, for the first twenty.
    private func summary(of sender: any NSDraggingInfo) -> VoiceNoteDropSummary {
        if let current, current.drag == sender.draggingSequenceNumber { return current.summary }
        var summary = VoiceNoteDropSummary(
            output: (folders.output.path as NSString).abbreviatingWithTildeInPath,
            markdown: Config.voiceNotesMarkdown())
        let items = sender.draggingPasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self, NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) ?? []
        var seconds: Double? = 0
        for item in items {
            if item is NSFilePromiseReceiver {
                summary.promised += 1
                seconds = nil
            } else if let url = item as? URL, Self.isAudio(url) {
                summary.audio.append(url.lastPathComponent)
                if summary.audio.count <= 20, let file = try? AVAudioFile(forReading: url) {
                    seconds = seconds.map { $0 + Double(file.length) / file.fileFormat.sampleRate }
                } else {
                    seconds = nil
                }
            } else {
                summary.skipped += 1
            }
        }
        summary.seconds = summary.audio.isEmpty ? nil : seconds
        current = (sender.draggingSequenceNumber, summary)
        return summary
    }

    private func copy(_ url: URL) {
        let inbox = folders.inbox
        Self.copying.addOperation {
            let target = VoiceNotes.freeURL(
                in: inbox, base: url.deletingPathExtension().lastPathComponent, ext: url.pathExtension)
            do {
                try FileManager.default.copyItem(at: url, to: target)
            } catch {
                VoiceNoteDropTarget.log("\(url.lastPathComponent) not copied into the Inbox: \(error)")
            }
        }
    }

    private nonisolated static func isAudio(_ url: URL) -> Bool {
        VoiceNotes.accepted.contains(url.pathExtension.lowercased())
    }

    private nonisolated static func log(_ message: String) {
        FileHandle.standardError.write(Data("voice notes · \(message)\n".utf8))
    }
}
