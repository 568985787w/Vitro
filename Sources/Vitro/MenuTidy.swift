import AppKit

/// SwiftUI puts a separator around each command group, also around the ones Vitro empties (File's Save and Print
/// groups), so File showed two or three in a row. A separator that follows another one, or starts or ends a menu, is
/// hidden (shown again if what is around it changes): when the menu bar opens, and after SwiftUI adds or removes
/// items (so also for a menu opened through accessibility, which does not post the tracking notification).
@MainActor enum MenuTidy {
    private static var observers: [NSObjectProtocol] = []
    private static var pending = false

    static func install() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: .main) { n in
            let isMain = (n.object as? NSMenu).map { m in MainActor.assumeIsolated { m === NSApp.mainMenu } } ?? false
            if isMain { MainActor.assumeIsolated { tidyMainMenu() } }
        })
        for name in [NSMenu.didAddItemNotification, NSMenu.didRemoveItemNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated { schedule() }
            })
        }
        schedule()
    }

    /// Once after a batch of changes (SwiftUI rebuilds a menu item by item).
    private static func schedule() {
        guard !pending else { return }
        pending = true
        DispatchQueue.main.async { MainActor.assumeIsolated { pending = false; tidyMainMenu() } }
    }

    private static func tidyMainMenu() {
        for item in NSApp.mainMenu?.items ?? [] { if let sub = item.submenu { tidy(sub) } }
    }

    static func tidy(_ menu: NSMenu) {
        var last: NSMenuItem?   // the last item shown so far
        for item in menu.items {
            if item.isSeparatorItem {
                item.isHidden = last == nil || last!.isSeparatorItem
                if !item.isHidden { last = item }
            } else if !item.isHidden {
                last = item
                if let sub = item.submenu { tidy(sub) }
            }
        }
        if let last, last.isSeparatorItem { last.isHidden = true }
    }
}
