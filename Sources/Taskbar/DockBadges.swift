import ApplicationServices
import Foundation

enum DockBadges {
    static func read(from pid: pid_t, for apps: [ShelfApp], previous: Set<String>) -> Set<String>? {
        let root = AXUIElementCreateApplication(pid)
        _ = AXUIElementSetMessagingTimeout(root, 0.35)
        guard let children: [AXUIElement] = attribute(root, kAXChildrenAttribute) else { return nil }
        let wanted = Set(apps.map(\.id))
        let paths = Dictionary(apps.map { ($0.url.resolvingSymlinksInPath(), $0.id) }, uniquingKeysWith: { first, _ in first })
        var matches: Set<String> = []
        guard let items = applicationItems(in: children, depth: 3) else { return nil }
        for item in items {
            let url: URL? = attribute(item, kAXURLAttribute)
            let fileID = url.flatMap { url in
                url.isFileURL ? paths[url.resolvingSymlinksInPath()] ?? Bundle(url: url)?.bundleIdentifier : nil
            }
            let identifier: String? = attribute(item, kAXIdentifierAttribute)
            guard let id = fileID ?? identifier, wanted.contains(id) else { continue }
            // The Dock exposes its badge here when an app publishes one through the system.
            var value: CFTypeRef?
            let status = AXUIElementCopyAttributeValue(item, "AXStatusLabel" as CFString, &value)
            if status == .cannotComplete {
                if previous.contains(id) { matches.insert(id) }
                continue
            }
            let label = (value as? String) ?? (value as? NSNumber)?.stringValue
            if let badge = label?.trimmingCharacters(in: .whitespacesAndNewlines), !badge.isEmpty, badge != "0" {
                matches.insert(id)
            }
        }
        return matches
    }

    private static func applicationItems(in children: [AXUIElement], depth: Int) -> [AXUIElement]? {
        guard depth > 0 else { return [] }
        var items: [AXUIElement] = []
        for child in children {
            let subrole: String? = attribute(child, kAXSubroleAttribute)
            if subrole == kAXApplicationDockItemSubrole {
                items.append(child)
                continue
            }
            let role: String? = attribute(child, kAXRoleAttribute)
            if role == kAXListRole || role == kAXGroupRole {
                guard let nested: [AXUIElement] = attribute(child, kAXChildrenAttribute),
                      let found = applicationItems(in: nested, depth: depth - 1) else { return nil }
                items.append(contentsOf: found)
            }
        }
        return items
    }

    private static func attribute<Value>(_ item: AXUIElement, _ attribute: String) -> Value? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(item, attribute as CFString, &value) == .success else { return nil }
        return value as? Value
    }
}
