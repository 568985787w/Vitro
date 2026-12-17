import AppKit

/// Icon Composer previews a blend mode on the canvas while the pointer moves over its Blend Mode menu. SwiftUI's menu
/// picker reports no highlighted item, so this watches every menu that starts tracking: one whose items are exactly
/// the blend modes gets a delegate in front of SwiftUI's (everything else forwarded to it) that sets
/// `Store.blendPreview` as items are highlighted, and clears it when the menu closes (a chosen item is then set by
/// the picker as usual).
@MainActor final class BlendMenuPreview: NSObject, NSMenuDelegate {
    static var store: Store?
    private static var observers: [Any] = []
    private static var installed: [ObjectIdentifier: BlendMenuPreview] = [:]
    private weak var original: (any NSMenuDelegate)?

    static func start(_ store: Store) {
        self.store = store
        guard observers.isEmpty else { return }
        let titles = Set(BlendMode.allCases.map(\.title))
        observers.append(NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { n in
            MainActor.assumeIsolated {
                guard let menu = n.object as? NSMenu, Set(menu.items.filter { !$0.isSeparatorItem }.map(\.title)) == titles else { return }
                let key = ObjectIdentifier(menu)
                if installed[key] == nil || menu.delegate !== installed[key] {
                    let proxy = BlendMenuPreview()
                    proxy.original = menu.delegate
                    installed[key] = proxy
                    menu.delegate = proxy
                }
            }
        })
        observers.append(NotificationCenter.default.addObserver(forName: NSMenu.didEndTrackingNotification, object: nil, queue: .main) { n in
            MainActor.assumeIsolated {
                guard let menu = n.object as? NSMenu, installed[ObjectIdentifier(menu)] != nil else { return }
                Self.store?.blendPreview = nil
            }
        })
    }

    func menu(_ menu: NSMenu, willHighlight item: NSMenuItem?) {
        original?.menu?(menu, willHighlight: item)
        Self.store?.blendPreview = item.flatMap { i in BlendMode.allCases.first { $0.title == i.title } }
    }

    // Everything else SwiftUI's delegate answers.
    override func responds(to aSelector: Selector!) -> Bool {
        super.responds(to: aSelector) || (original?.responds(to: aSelector) ?? false)
    }
    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        original?.responds(to: aSelector) == true ? original : super.forwardingTarget(for: aSelector)
    }
}
