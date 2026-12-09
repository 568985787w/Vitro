import AppKit
import ObjectiveC
import SwiftUI

/// A toolbar control under a title: the bar shows only the control; `ToolbarOverflow` makes the title its item's
/// overflow-menu entry. SwiftUI makes an item's entry from a `Label` in its content, but a Label around a custom
/// control made the whole item one VoiceOver button (its own buttons, slider and menus out of reach), and a hidden one
/// is not used. The title travels in an invisible AppKit view behind the control instead, which `ToolbarOverflow`
/// finds in the item's view. (Not as the item's label: SwiftUI reads that to VoiceOver for each of the item's buttons.)
struct ToolbarTitle<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    init(_ title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        content.background(ToolbarTitleMarker(title: title).allowsHitTesting(false).accessibilityHidden(true))
    }
}

private struct ToolbarTitleMarker: NSViewRepresentable {
    let title: String
    func makeNSView(context: Context) -> ToolbarTitleView { ToolbarTitleView(title: title) }
    func updateNSView(_ view: ToolbarTitleView, context: Context) { view.title = title }
}

final class ToolbarTitleView: NSView {
    var title: String
    init(title: String) { self.title = title; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func isAccessibilityElement() -> Bool { false }
}

/// The overflow menu's entries for the canvas's custom toolbar controls. SwiftUI makes an item's entry from its content:
/// for these that was a reading ("Auto", "Fit") or only the first of two buttons, and nothing could open their
/// popovers from there. Each SwiftUI item of the editor's toolbar is given a subclass whose `menuFormRepresentation`
/// is built here, from the store, each time AppKit asks; items without an entry here keep SwiftUI's.
@MainActor
enum ToolbarOverflow {
    private static weak var store: Store?
    private static var watched = Set<ObjectIdentifier>()
    private static var subclasses: [String: AnyClass] = [:]

    static func install(_ window: NSWindow, store: Store, attempt: Int = 0) {
        self.store = store
        guard let toolbar = window.toolbar else {
            // SwiftUI puts the toolbar in after the window's first views.
            guard attempt < 20 else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak window] in
                window.map { install($0, store: store, attempt: attempt + 1) }
            }
            return
        }
        toolbar.items.forEach(adopt)
        if watched.insert(ObjectIdentifier(toolbar)).inserted {
            NotificationCenter.default.addObserver(forName: NSToolbar.willAddItemNotification, object: toolbar, queue: nil) { note in
                guard let item = note.userInfo?["item"] as? NSToolbarItem else { return }
                MainActor.assumeIsolated { adopt(item) }
            }
        }
    }

    /// Swaps the item's class for a subclass of it that asks `entry(for:)` first. Only SwiftUI's own item class
    /// (not a KVO subclass, not a group).
    private static func adopt(_ item: NSToolbarItem) {
        let base: AnyClass = type(of: item)
        let name = NSStringFromClass(base)
        guard name.hasPrefix("SwiftUI."), !(item is NSToolbarItemGroup) else { return }
        guard let sub = subclass(of: base, named: name) else { return }
        object_setClass(item, sub)
    }

    private static func subclass(of base: AnyClass, named name: String) -> AnyClass? {
        if let known = subclasses[name] { return known }
        let subName = "VitroOverflow_" + name.replacingOccurrences(of: ".", with: "_")
        guard let sub = objc_allocateClassPair(base, subName, 0) else { return nil }
        // AppKit asks on the main thread (building the overflow menu).
        let menuSelector = #selector(getter: NSToolbarItem.menuFormRepresentation)
        typealias MenuGetter = @convention(c) (AnyObject, Selector) -> NSMenuItem?
        let inheritedMenu = unsafeBitCast(class_getMethodImplementation(base, menuSelector), to: MenuGetter.self)
        let menu: @convention(block) (NSToolbarItem) -> NSMenuItem? = { item in
            MainActor.assumeIsolated { Unchecked(value: entry(for: item)) }.value ?? inheritedMenu(item, menuSelector)
        }
        class_addMethod(sub, menuSelector, imp_implementationWithBlock(menu), method_getTypeEncoding(class_getInstanceMethod(base, menuSelector)!))
        objc_registerClassPair(sub)
        subclasses[name] = sub
        return sub
    }

    /// The `ToolbarTitle` in the item's view, once the view has its content (kept: the items do not change).
    private static var titles: [ObjectIdentifier: String] = [:]

    private static func title(of item: NSToolbarItem) -> String? {
        let id = ObjectIdentifier(item)
        if let known = titles[id] { return known.isEmpty ? nil : known }
        guard let view = item.view, !view.subviews.isEmpty else { return nil }
        let found = marker(in: view)?.title
        titles[id] = found ?? ""
        return found
    }

    private static func marker(in view: NSView) -> ToolbarTitleView? {
        for sub in view.subviews {
            if let m = sub as? ToolbarTitleView { return m }
            if let m = marker(in: sub) { return m }
        }
        return nil
    }

    // MARK: Entries

    private static func entry(for item: NSToolbarItem) -> NSMenuItem? {
        guard let store, let title = title(of: item) else { return nil }
        let items: [NSMenuItem]
        switch title {
        case "Light Angle":
            let auto = store.document.lightAngle == 0
            items = [
                check("Auto", auto) { store.document.lightAngle = 0 },
                .separator(),
                action("Show in Inspector") { store.inspectorPane = .render; store.inspectorVisible = true },
            ]
        case "Background":
            items = [
                check("Solid Color", store.backdropKind == .solid) { store.backdropKind = .solid },
                check("Image", store.backdropKind == .picture) {
                    if store.backdropURL == nil { store.backdropURL = ICBackgrounds.urls.first }
                    if store.backdropURL != nil { store.backdropKind = .picture }
                },
            ]
        case "Grid":
            items = [check("Show Grid", store.showGrid) { store.showGrid.toggle() }, .separator()]
                + GridStyle.allCases.map { style in check(style.title, store.gridStyle == style) { store.gridStyle = style } }
        case "Zoom":
            let fitted = store.previewGrid ? store.previewSettings.zoomReadout.fitted : store.zoom == nil
            items = [check("Zoom to Fit", fitted) { store.zoomToFit() }, .separator()]
                + [0.25, 0.5, 1, 2, 4, 8].map { z in action("\(Int(z * 100))%") { store.zoom(to: z) } }
        case "Style Inspector", "Document Inspector", "Arrange Inspector":
            // One entry, as the button: shows its pane, or hides the inspector when the pane is showing.
            let pane: InspectorPane = title == "Style Inspector" ? .style : title == "Arrange Inspector" ? .arrange : .render
            let shown = store.inspectorVisible && store.inspectorPane == pane
            return check(title, shown) {
                if shown { store.inspectorVisible = false } else { store.inspectorPane = pane; store.inspectorVisible = true }
            }
        default:
            return nil
        }
        let entry = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        entry.submenu = menu
        return entry
    }

    private static func action(_ title: String, _ run: @escaping () -> Void) -> NSMenuItem {
        RunItem(title: title, run: run)
    }

    private static func check(_ title: String, _ on: Bool, _ run: @escaping () -> Void) -> NSMenuItem {
        let item = RunItem(title: title, run: run)
        item.state = on ? .on : .off
        return item
    }

    private struct Unchecked<T>: @unchecked Sendable { let value: T }

    private final class RunItem: NSMenuItem {
        private let run: () -> Void
        init(title: String, run: @escaping () -> Void) {
            self.run = run
            super.init(title: title, action: #selector(fire), keyEquivalent: "")
            target = self
        }
        required init(coder: NSCoder) { fatalError() }
        @objc private func fire() { MainActor.assumeIsolated { run() } }
    }
}
