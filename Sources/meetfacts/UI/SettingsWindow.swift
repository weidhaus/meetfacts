import AppKit
import SwiftUI

/// Settings as a Mac settings window (HIG, Settings): a toolbar of panes
/// that always shows which one is open, the window titled after it, no
/// minimize or zoom, and the last pane again when it reopens.
///
/// A window of its own rather than a sheet on the library. As a sheet it
/// blocked the sessions behind it, and it could not open at all while the
/// Speakers or Action Items sheet was up — so a deep link from the menu to
/// Settings › Models depended on what the library happened to be showing.
@MainActor
final class SettingsWindowController: NSObject, NSWindowDelegate {
    private let model: SessionsModel
    private let onClose: (NSWindow) -> Void
    private(set) var window: NSWindow?
    private var tabs: SettingsTabs?
    /// The window's screen, which caps every pane's height.
    private let screen = SettingsScreen()

    nonisolated static let lastTabKey = "meetfacts.settings.pane"

    init(model: SessionsModel, onClose: @escaping (NSWindow) -> Void) {
        self.model = model
        self.onClose = onClose
    }

    /// The pane that was open last, which ⌘, reopens.
    var lastTab: SettingsSheet.Tab { Self.reopening(nil) }

    /// The pane asked for; with none — ⌘, or the library's gear — the one
    /// that was open last.
    nonisolated static func reopening(
        _ requested: SettingsSheet.Tab?, _ defaults: UserDefaults = .standard
    ) -> SettingsSheet.Tab {
        requested
            ?? SettingsSheet.Tab(rawValue: defaults.string(forKey: lastTabKey) ?? "")
            ?? .general
    }

    func show(_ tab: SettingsSheet.Tab) {
        prepare(tab).makeKeyAndOrderFront(nil)
    }

    /// The window, built if need be, on `tab` — everything `show` does
    /// short of putting it on screen.
    @discardableResult
    func prepare(_ tab: SettingsSheet.Tab) -> NSWindow {
        let window = self.window ?? makeWindow()
        measureScreen()
        tabs?.select(tab)
        window.title = tab.rawValue
        applyAppearance()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        if let window { onClose(window) }
    }

    /// Moved to another display: the panes' height cap is that screen's.
    func windowDidChangeScreen(_ notification: Notification) {
        measureScreen()
    }

    /// The height cap from the window's own screen, and the window fitted
    /// to it: on opening, on another display, and when the display's
    /// resolution or the Dock changes.
    private func measureScreen() {
        screen.height = (window?.screen ?? NSScreen.main)?.visibleFrame.height
        tabs?.fit()
    }

    private func makeWindow() -> NSWindow {
        let tabs = SettingsTabs()
        tabs.tabStyle = .toolbar
        for tab in SettingsSheet.Tab.allCases {
            let host = NSHostingController(rootView: SettingsSheet(tab: tab, screen: screen).environment(model))
            host.title = tab.rawValue
            // The pane's own size, so the window fits it rather than
            // clipping it to whatever size the window last had.
            host.sizingOptions = .preferredContentSize
            let item = NSTabViewItem(viewController: host)
            item.label = tab.rawValue
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
            item.identifier = tab.rawValue
            tabs.addTabViewItem(item)
        }
        tabs.onSelect = { tab in
            UserDefaults.standard.set(tab.rawValue, forKey: Self.lastTabKey)
        }
        let window = NSWindow(contentViewController: tabs)
        // Closable only: a settings window is quick to reopen with ⌘, and
        // sizes itself to its pane, so minimize and zoom are dimmed.
        window.styleMask = [.titled, .closable]
        window.toolbarStyle = .preference
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setFrameAutosaveName("meetfacts.settings")
        if !window.setFrameUsingName("meetfacts.settings") { window.center() }
        self.window = window
        self.tabs = tabs
        followAppearance()
        NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.measureScreen() }
        }
        return window
    }

    /// Light or dark as chosen in General, applied to the window itself so
    /// the toolbar follows along with the pane.
    private func applyAppearance() {
        window?.appearance = model.appearance.colorScheme.map {
            NSAppearance(named: $0 == .dark ? .darkAqua : .aqua)
        } ?? nil
    }

    private func followAppearance() {
        withObservationTracking {
            _ = model.appearance
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.applyAppearance()
                    self?.followAppearance()
                }
            }
        }
    }
}

/// The panes, as a toolbar. Remembers the pane chosen, and titles the
/// window after it.
final class SettingsTabs: NSTabViewController {
    var onSelect: (SettingsSheet.Tab) -> Void = { _ in }

    func select(_ tab: SettingsSheet.Tab) {
        guard let index = tabViewItems.firstIndex(where: { $0.identifier as? String == tab.rawValue })
        else { return }
        selectedTabViewItemIndex = index
    }

    override func tabView(_ tabView: NSTabView, didSelect item: NSTabViewItem?) {
        super.tabView(tabView, didSelect: item)
        guard let raw = item?.identifier as? String, let tab = SettingsSheet.Tab(rawValue: raw) else { return }
        view.window?.title = tab.rawValue
        onSelect(tab)
        fit()
    }

    /// A pane that grew or shrank — Advanced opened, a section appeared.
    override func preferredContentSizeDidChange(for viewController: NSViewController) {
        super.preferredContentSizeDidChange(for: viewController)
        if tabViewItems.indices.contains(selectedTabViewItemIndex),
            tabViewItems[selectedTabViewItemIndex].viewController === viewController
        {
            fit()
        }
    }

    /// The window to the pane in front, its top edge kept where it is, as a
    /// Mac settings window changes size between panes. Animated only on
    /// screen and without Reduce Motion; otherwise it is simply that size.
    func fit() {
        guard let window = view.window, tabViewItems.indices.contains(selectedTabViewItemIndex),
            let pane = tabViewItems[selectedTabViewItemIndex].viewController
        else { return }
        let wanted = pane.preferredContentSize
        let current = view.frame.size
        guard wanted.width > 0, wanted.height > 0, wanted != current else { return }
        var frame = window.frame
        frame.size.width += wanted.width - current.width
        frame.size.height += wanted.height - current.height
        frame.origin.y -= wanted.height - current.height
        frame = Self.kept(frame, within: window.screen?.visibleFrame)
        let animate = window.isVisible && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        window.setFrame(frame, display: true, animate: animate)
    }

    /// A window grown downward is lifted until its bottom edge clears the
    /// Dock, never past the top of the screen: a tall pane opened in a
    /// window that sat low otherwise ended below the visible area.
    nonisolated static func kept(_ frame: NSRect, within visible: NSRect?) -> NSRect {
        guard let visible, frame.minY < visible.minY else { return frame }
        var frame = frame
        frame.origin.y = min(visible.minY, visible.maxY - frame.height)
        return frame
    }
}
