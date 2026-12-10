import AVFoundation
import AppKit

/// Audio dropped on the menu-bar icon is copied into the voice-note Inbox,
/// where `VoiceNoteWatcher` picks it up like anything else put there. A copy,
/// not a move: the original stays where you dragged it from. While the drag
/// is over the icon, `VoiceNoteDropOverlay` says what letting go will do.
///
/// The status item's button cannot be subclassed, so a `VoiceNoteDropView`
/// laid over it takes the drop, and another over the overlay's card. Not the
/// menu-bar window's delegate: on the first live try that took nothing, and it
/// depended on AppKit handing a window's drags to its delegate and on nothing
/// else owning that delegate.
@MainActor
final class VoiceNoteDropTarget: NSObject, NSDraggingDestination {
    private weak var button: NSStatusBarButton?
    private let folders: VoiceNoteFolders
    private let overlay = VoiceNoteDropOverlay()
    /// The summary of the drag in progress, worked out once per drag: the
    /// overlay and the icon each send their own enter.
    private var current: (drag: Int, summary: VoiceNoteDropSummary)?
    /// Set by a drop, so the end of that drag leaves the "added" card up.
    private var dropped = false

    static let types: [NSPasteboard.PasteboardType] =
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
        if let card = overlay.panel.contentView {
            VoiceNoteDropView.cover(card, for: self)
        }
        VoiceNoteDropView.cover(button, for: self)
        Self.log("taking drops on the menu-bar icon (window: \(button.window.map { "\(type(of: $0))" } ?? "none yet"))")
    }

    /// Stop taking drops: voice notes were switched off, or moved.
    func detach() {
        if let card = overlay.panel.contentView { VoiceNoteDropView.uncover(card) }
        if let button { VoiceNoteDropView.uncover(button) }
        overlay.hide()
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
        // The Inbox may not be there yet (a first drop) or any more (moved or
        // deleted): made now, so a copy has somewhere to go. If it cannot be,
        // nothing is taken and the drop says so, rather than "Added".
        do {
            try folders.create()
        } catch {
            Self.log("Inbox not created: \(error)")
            overlay.hide()
            Self.notFiled(
                "The voice-notes Inbox, \((folders.inbox.path as NSString).abbreviatingWithTildeInPath), couldn’t be created.")
            return false
        }
        var taken = 0
        for item in items {
            if let promise = item as? NSFilePromiseReceiver {
                // An app that hands over a promise rather than a file (Mail,
                // Photos…) writes it straight into the Inbox.
                promise.receivePromisedFiles(
                    atDestination: folders.inbox, options: [:], operationQueue: Self.copying
                ) { url, error in
                    if let error {
                        Self.log("\(url.lastPathComponent) not received: \(error)")
                        Self.notFiled("\(url.lastPathComponent) couldn’t be received into the Inbox.")
                    }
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
                VoiceNoteDropTarget.notFiled("\(url.lastPathComponent) couldn’t be copied into the Inbox.")
            }
        }
    }

    private nonisolated static func isAudio(_ url: URL) -> Bool {
        VoiceNotes.accepted.contains(url.pathExtension.lowercased())
    }

    /// A drop shows "Added" as it lands; a copy that fails after that says
    /// so in a notification, or the note would just never turn up.
    nonisolated static func notFiled(_ body: String) {
        Task { @MainActor in
            notifyUser(title: "Meetfacts — Voice note not added", body: body, id: "meetfacts.voicenote.notadded")
        }
    }

    nonisolated static func log(_ message: String) {
        logError(Data("voice notes · \(message)\n".utf8))
    }
}

/// A clear view over the status item's button (or the overlay's card) that
/// takes drags and hands them to its `VoiceNoteDropTarget`. Clicks are not
/// its business: they go up the responder chain to the button underneath,
/// which opens the menu as before.
@MainActor
final class VoiceNoteDropView: NSView {
    private weak var target: VoiceNoteDropTarget?

    /// Lay a drop view over `host`, filling it as it resizes (the button
    /// grows while a recording shows its time).
    static func cover(_ host: NSView, for target: VoiceNoteDropTarget) {
        uncover(host)
        let view = VoiceNoteDropView(frame: host.bounds)
        view.target = target
        view.autoresizingMask = [.width, .height]
        view.registerForDraggedTypes(VoiceNoteDropTarget.types)
        host.addSubview(view, positioned: .above, relativeTo: nil)
    }

    static func uncover(_ host: NSView) {
        for view in host.subviews where view is VoiceNoteDropView {
            view.unregisterDraggedTypes()
            view.removeFromSuperview()
        }
    }

    // The menu-bar window is never key; a click on it must not be spent
    // making it so.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func isAccessibilityElement() -> Bool { false }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        target?.draggingEntered(sender) ?? []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        target?.draggingUpdated(sender) ?? []
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        target?.draggingExited(sender)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        target?.draggingEnded(sender)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool { target != nil }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        target?.performDragOperation(sender) ?? false
    }
}
