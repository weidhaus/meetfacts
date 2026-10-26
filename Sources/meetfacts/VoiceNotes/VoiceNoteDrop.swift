import AppKit

/// Audio dropped on the menu-bar icon is copied into the voice-note Inbox,
/// where `VoiceNoteWatcher` picks it up like anything else put there. A copy,
/// not a move: the original stays where you dragged it from.
///
/// The status item's button cannot be subclassed, so the drop is taken by the
/// delegate of the window the button sits in. AppKit's drag-and-drop guide:
/// "Either a window object or its delegate may implement these methods."
@MainActor
final class VoiceNoteDropTarget: NSObject, NSWindowDelegate, NSDraggingDestination {
    private weak var button: NSStatusBarButton?
    private let inbox: URL
    private var detached = false

    /// One copy at a time, off the main thread so a large file cannot stall
    /// the menu bar.
    private static let copying: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(button: NSStatusBarButton, inbox: URL) {
        self.button = button
        self.inbox = inbox
        super.init()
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
        guard window.delegate == nil else {
            Self.log("the menu-bar window already has a delegate — not taking drops")
            return
        }
        window.delegate = self
        window.registerForDraggedTypes(
            [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) })
    }

    /// Stop taking drops: voice notes were switched off, or moved.
    func detach() {
        detached = true
        guard let window = button?.window, window.delegate === self else { return }
        window.unregisterDraggedTypes()
        window.delegate = nil
    }

    func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepted = accepts(sender)
        button?.highlight(accepted)
        return accepted ? .copy : []
    }

    func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        accepts(sender) ? .copy : []
    }

    func draggingExited(_ sender: (any NSDraggingInfo)?) {
        button?.highlight(false)
    }

    func draggingEnded(_ sender: any NSDraggingInfo) {
        button?.highlight(false)
    }

    func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        button?.highlight(false)
        let items = sender.draggingPasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self, NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) ?? []
        var took = false
        for item in items {
            if let promise = item as? NSFilePromiseReceiver {
                // An app that hands over a promise rather than a file (Mail,
                // Photos…) writes it straight into the Inbox.
                promise.receivePromisedFiles(
                    atDestination: inbox, options: [:], operationQueue: Self.copying
                ) { url, error in
                    if let error { Self.log("\(url.lastPathComponent) not received: \(error)") }
                }
                took = true
            } else if let url = item as? URL, Self.isAudio(url) {
                copy(url)
                took = true
            }
        }
        return took
    }

    /// Audio files of an accepted type, or a promise whose type is only known
    /// once it is kept; anything else is refused before it is let go.
    private func accepts(_ sender: any NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        let urls = pasteboard.readObjects(
            forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if urls.contains(where: Self.isAudio) { return true }
        return pasteboard.canReadObject(forClasses: [NSFilePromiseReceiver.self], options: nil)
    }

    private func copy(_ url: URL) {
        let inbox = self.inbox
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
