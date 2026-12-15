import AppKit
import SwiftUI

/// Settings as a wide window: a sidebar of pages on the left and the page on
/// the right, with Home first, as HoldFn's window and System Settings are.
/// Sized for a laptop's wide screen rather than a tall column of tabs, and
/// the last page again when it reopens.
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
    private(set) var tabs: SettingsTabs?
    /// The page open now, which the sidebar shows as selected.
    let navigation = SettingsNavigation()
    /// The panes in place of the real ones, for a snapshot.
    private let panes: ((SettingsSheet.Tab) -> NSViewController)?
    private let frameName: String?

    nonisolated static let lastTabKey = "meetfacts.settings.pane"
    /// Wide, and short enough for a 13-inch MacBook Air with the Dock showing.
    static let defaultSize = NSSize(width: 1080, height: 700)
    static let minimumSize = NSSize(width: SettingsSidebar.width + SettingsSheet.minWidth, height: 480)

    init(
        model: SessionsModel, frameName: String? = "meetfacts.settings.window",
        panes: ((SettingsSheet.Tab) -> NSViewController)? = nil, onClose: @escaping (NSWindow) -> Void
    ) {
        self.model = model
        self.onClose = onClose
        self.panes = panes
        self.frameName = frameName
        super.init()
        navigation.choose = { [weak self] tab in self?.tabs?.select(tab) }
    }

    /// The page that was open last, which ⌘, reopens.
    var lastTab: SettingsSheet.Tab { Self.reopening(nil) }

    /// The page asked for; with none — ⌘, or the library's gear — the one
    /// that was open last, and Home the first time.
    nonisolated static func reopening(
        _ requested: SettingsSheet.Tab?, _ defaults: UserDefaults = .standard
    ) -> SettingsSheet.Tab {
        requested
            ?? SettingsSheet.Tab(rawValue: defaults.string(forKey: lastTabKey) ?? "")
            ?? .home
    }

    func show(_ tab: SettingsSheet.Tab) {
        prepare(tab).makeKeyAndOrderFront(nil)
    }

    /// The window, built if need be, on `tab` — everything `show` does
    /// short of putting it on screen.
    @discardableResult
    func prepare(_ tab: SettingsSheet.Tab) -> NSWindow {
        let window = self.window ?? makeWindow()
        navigation.tab = tab
        tabs?.select(tab)
        window.title = tab.rawValue
        applyAppearance()
        return window
    }

    func windowWillClose(_ notification: Notification) {
        if let window { onClose(window) }
    }

    private func makeWindow() -> NSWindow {
        let tabs = SettingsTabs()
        // The sidebar is the way between pages: no tabs of their own.
        tabs.tabStyle = .unspecified
        tabs.transitionOptions = []
        for tab in SettingsSheet.Tab.allCases {
            let host = panes?(tab) ?? hosting(tab)
            host.title = tab.rawValue
            let item = NSTabViewItem(viewController: host)
            item.label = tab.rawValue
            item.image = NSImage(systemSymbolName: tab.symbol, accessibilityDescription: nil)
            item.identifier = tab.rawValue
            tabs.addTabViewItem(item)
        }
        let sidebar = NSHostingController(
            rootView: SettingsSidebar(navigation: navigation).environment(model))
        sidebar.sizingOptions = []
        let split = NSSplitViewController()
        // A plain item, not a sidebar one: that puts the system's material
        // (Liquid Glass on macOS 26) under the library's sidebar colour, and
        // drew blank in snapshots.
        let side = NSSplitViewItem(viewController: sidebar)
        side.minimumThickness = SettingsSidebar.width
        side.maximumThickness = SettingsSidebar.width
        side.canCollapse = false
        let page = NSSplitViewItem(viewController: tabs)
        page.minimumThickness = SettingsSheet.minWidth
        split.addSplitViewItem(side)
        split.addSplitViewItem(page)

        let window = NSWindow(
            contentRect: NSRect(origin: .zero, size: Self.defaultSize),
            styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
            backing: .buffered, defer: false)
        window.contentViewController = split
        // The sidebar runs up under the traffic lights, and each page draws
        // its own title, as System Settings does.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.backgroundColor = Studio.Tokens.surface.nsColor
        window.minSize = Self.minimumSize
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.setContentSize(Self.defaultSize)
        // A new name: the tall toolbar window's saved frame would open this
        // one 600 wide.
        if let frameName {
            window.setFrameAutosaveName(frameName)
            if !window.setFrameUsingName(frameName) { window.center() }
        } else {
            window.center()
        }
        tabs.onSelect = { [weak self] tab in
            guard let self else { return }
            UserDefaults.standard.set(tab.rawValue, forKey: Self.lastTabKey)
            window.title = tab.rawValue
            navigation.tab = tab
        }
        self.window = window
        self.tabs = tabs
        followAppearance()
        return window
    }

    private func hosting(_ tab: SettingsSheet.Tab) -> NSViewController {
        let host = NSHostingController(
            rootView: SettingsSheet(tab: tab, choose: navigation.choose).environment(model))
        // The window's size is the person's; the page fills it and scrolls.
        host.sizingOptions = []
        return host
    }

    /// Light or dark as chosen in General, applied to the window itself so
    /// the sidebar follows along with the page.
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

/// The page open now, shared by the sidebar and Home's tiles.
@MainActor
@Observable
final class SettingsNavigation {
    var tab: SettingsSheet.Tab = .home
    /// Opens a page, as a click in the sidebar does. Set by the window.
    @ObservationIgnored var choose: (SettingsSheet.Tab) -> Void = { _ in }
}

/// The pages, one at a time, with no tabs of their own: the sidebar picks
/// them. Says which one was chosen.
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
        onSelect(tab)
    }
}

/// The window's sidebar: the lockup, Home, then the pages in their groups,
/// on the library's sidebar colour. Drawn by hand rather than as a List, so
/// the selection wears Meetfacts' accent, as every other control in the
/// window does, and not the system's blue beside it.
struct SettingsSidebar: View {
    @Bindable var navigation: SettingsNavigation
    @Environment(SessionsModel.self) private var model

    static let width: CGFloat = 230
    private static let icon = AppIcon.image(points: 22)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 2) {
                lockup
                row(.home)
                ForEach(SettingsSheet.Tab.Group.allCases, id: \.self) { group in
                    Text(group.rawValue)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Studio.textSecondary)
                        .padding(.horizontal, Studio.Space.s)
                        .padding(.top, Studio.Space.l)
                        .padding(.bottom, Studio.Space.xs)
                        .accessibilityAddTraits(.isHeader)
                    ForEach(SettingsSheet.Tab.allCases.filter { $0.group == group }) { row($0) }
                }
            }
            .padding(.horizontal, Studio.Space.s)
            .padding(.top, 28)
            .padding(.bottom, Studio.Space.l)
        }
        .scrollIndicators(.never)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Studio.sidebar)
        .tint(Studio.accentInk)
        .preferredColorScheme(model.appearance.colorScheme)
        .id(model.themeGeneration)
    }

    private func row(_ tab: SettingsSheet.Tab) -> some View {
        SettingsSidebarRow(tab: tab, selected: navigation.tab == tab) { navigation.choose(tab) }
    }

    /// The small lockup, as the library has it above its list.
    private var lockup: some View {
        HStack(spacing: 6) {
            Image(nsImage: Self.icon).accessibilityHidden(true)
            Text("Meetfacts")
                .font(.system(size: 17, weight: .semibold))
                .kerning(-0.3)
                .foregroundStyle(Studio.textPrimary)
        }
        .padding(.horizontal, Studio.Space.s)
        .padding(.top, Studio.Space.s)
        .padding(.bottom, Studio.Space.m)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// One page in the sidebar: its symbol and name, and the accent's tint
/// behind it when it is the page open.
private struct SettingsSidebarRow: View {
    let tab: SettingsSheet.Tab
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: Studio.Space.s) {
                Image(systemName: tab.symbol)
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(selected ? Studio.accentInk : Studio.textSecondary)
                    .frame(width: 20)
                Text(tab.rawValue)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(Studio.textPrimary)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, Studio.Space.s)
            .frame(height: 30)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(selected ? Studio.accentInk.opacity(0.16) : hovering ? Studio.lineSubtle.opacity(0.5) : .clear)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}
