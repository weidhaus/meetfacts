import AVFoundation
import AppKit

/// Audio or video dropped on the menu-bar icon becomes sessions in the
/// library (`SessionImporter`): transcribed, speakers told apart, summed up,
/// like a recording. The originals stay where they were dragged from. While
/// the drag is over the icon, `VoiceNoteDropOverlay` says what letting go
/// will do. (The ~/Transcribe Inbox is the other way in, for automation: a
/// folder other apps can write into, with text files out.)
///
/// The status item's button cannot be subclassed, so a `VoiceNoteDropView`
/// laid over it takes the drop, and another over the overlay's card. Not the
/// menu-bar window's delegate: on the first live try that took nothing, and it
/// depended on AppKit handing a window's drags to its delegate and on nothing
/// else owning that delegate.
@MainActor
final class VoiceNoteDropTarget: NSObject, NSDraggingDestination {
    private weak var button: NSStatusBarButton?
    private let importer: SessionImporter
    private let overlay = VoiceNoteDropOverlay()
    /// The summary of the drag in progress, worked out once per drag: the
    /// overlay and the icon each send their own enter.
    private var current: (drag: Int, summary: VoiceNoteDropSummary)?
    /// Set by a drop, so the end of that drag leaves the "added" card up.
    private var dropped = false

    static let types: [NSPasteboard.PasteboardType] =
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) }

    /// File promises are received one at a time, off the main thread so a
    /// large file cannot stall the menu bar.
    private static let copying: OperationQueue = {
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.qualityOfService = .userInitiated
        return queue
    }()

    init(button: NSStatusBarButton, importer: SessionImporter) {
        self.button = button
        self.importer = importer
        super.init()
        if let card = overlay.panel.contentView {
            VoiceNoteDropView.cover(card, for: self)
        }
        VoiceNoteDropView.cover(button, for: self)
        Self.log("taking audio and video on the menu-bar icon (window: \(button.window.map { "\(type(of: $0))" } ?? "none yet"))")
    }

    /// Stop taking drops.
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
        var files: [URL] = []
        var promised = 0
        for item in items {
            if let promise = item as? NSFilePromiseReceiver {
                // An app that hands over a promise rather than a file (Mail,
                // Photos…) writes it into a folder of its own, imported from
                // there and removed once read.
                guard let landing = Self.promiseFolder() else { continue }
                let importer = importer
                promise.receivePromisedFiles(
                    atDestination: landing, options: [:], operationQueue: Self.copying
                ) { url, error in
                    if let error {
                        Self.log("\(url.lastPathComponent) not received: \(error)")
                        Self.notFiled("\(url.lastPathComponent) couldn’t be received from the app it came from.")
                        return
                    }
                    Task { @MainActor in importer.add([url], owned: true) }
                }
                promised += 1
            } else if let url = item as? URL, MediaImport.accepts(url) {
                files.append(url)
            }
        }
        let taken = importer.add(files) + promised
        guard taken > 0 else { return false }
        dropped = true
        overlay.showAdded(taken, below: button?.window)
        return true
    }

    /// What is being dragged, as the overlay will describe it. Lengths are
    /// read from the files' headers, which is quick, for the first twenty.
    private func summary(of sender: any NSDraggingInfo) -> VoiceNoteDropSummary {
        if let current, current.drag == sender.draggingSequenceNumber { return current.summary }
        var summary = VoiceNoteDropSummary()
        let items = sender.draggingPasteboard.readObjects(
            forClasses: [NSFilePromiseReceiver.self, NSURL.self],
            options: [.urlReadingFileURLsOnly: true]) ?? []
        var seconds: Double? = 0
        for item in items {
            if item is NSFilePromiseReceiver {
                summary.promised += 1
                seconds = nil
            } else if let url = item as? URL, MediaImport.accepts(url) {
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

    /// A new folder for one promised file, beside the app's other
    /// temporary files.
    private nonisolated static func promiseFolder() -> URL? {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("meetfacts-drop-\(UUID().uuidString)", isDirectory: true)
        return (try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)) != nil ? dir : nil
    }

    /// A drop shows "Added" as it lands; a promised file that never arrives
    /// says so in a notification, or it would just never turn up.
    nonisolated static func notFiled(_ body: String) {
        Task { @MainActor in
            notifyUser(title: "Meetfacts — File not added", body: body, id: "meetfacts.drop.notadded")
        }
    }

    nonisolated static func log(_ message: String) {
        logError(Data("drop · \(message)\n".utf8))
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
