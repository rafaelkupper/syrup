import AppKit
import ApplicationServices
import Foundation

/// Reads the active browser tab's URL through macOS Accessibility only (zero AppleEvents or new
/// TCC permissions). The URL is inspected locally for website auto-routing and is never logged,
/// persisted, or sent to any provider.
enum BrowserURLReader {
    private static let maximumTraversalDepth = 6
    private static let maximumVisitedElements = 80
    private static let addressBarHints = [
        "address", "url", "location", "omnibox", "search or enter", "web address",
    ]

    /// Waits on the browser's replies, so it must run off the main actor. Cancelling its task ends the
    /// walk: no further read is sent, and at most the one in progress is left to time out.
    nonisolated static func liveURL(
        for processID: pid_t,
        isTrusted: () -> Bool = { AXIsProcessTrusted() },
        copyAttribute: (CFString, AXUIElement) -> CFTypeRef? = AccessibilityAttribute.copy
    ) -> String? {
        guard isTrusted() else { return nil }
        return extractURL(from: AXUIElementCreateApplication(processID)) { attribute, element in
            Task.isCancelled ? nil : copyAttribute(attribute, element)
        }
    }

    nonisolated static func extractURL(
        from application: AXUIElement,
        copyAttribute: (CFString, AXUIElement) -> CFTypeRef?
    ) -> String? {
        guard let window = elementAttribute(kAXFocusedWindowAttribute as CFString, on: application, copyAttribute: copyAttribute) else {
            return nil
        }

        if let direct = webURLAttribute(on: window, copyAttribute: copyAttribute) {
            return direct
        }

        // Bounded breadth-first walk over the focused window to locate an AXWebArea's AXURL
        // (Safari/WebKit/Orion) or a toolbar address bar's AXValue (Chrome/Arc/Brave/Edge/Firefox).
        var queue: [(element: AXUIElement, depth: Int, insideToolbar: Bool)] = [(window, 0, false)]
        var head = 0
        var visited = 0
        var toolbarCandidate: String?

        while head < queue.count, visited < maximumVisitedElements {
            let current = queue[head]
            head += 1
            visited += 1

            let role = stringAttribute(kAXRoleAttribute as CFString, on: current.element, copyAttribute: copyAttribute) ?? ""
            let isToolbar = current.insideToolbar || role == (kAXToolbarRole as String)

            if role == "AXWebArea",
               let webURL = webURLAttribute(on: current.element, copyAttribute: copyAttribute) {
                return webURL
            }

            if isToolbar,
               (role == (kAXTextFieldRole as String) || role == (kAXComboBoxRole as String)),
               toolbarCandidate == nil,
               let value = stringAttribute(kAXValueAttribute as CFString, on: current.element, copyAttribute: copyAttribute),
               looksLikeAddressBar(current.element, value: value, copyAttribute: copyAttribute),
               WebsiteRoutePattern.parseActiveURL(value) != nil {
                toolbarCandidate = value
            }

            guard current.depth < maximumTraversalDepth else { continue }
            let remainingCapacity = maximumVisitedElements - queue.count
            guard remainingCapacity > 0 else { continue }
            for child in childElements(of: current.element, copyAttribute: copyAttribute).prefix(remainingCapacity) {
                queue.append((child, current.depth + 1, isToolbar))
            }
        }

        return toolbarCandidate
    }

    // MARK: - Accessibility attribute helpers

    nonisolated private static func looksLikeAddressBar(
        _ element: AXUIElement,
        value: String,
        copyAttribute: (CFString, AXUIElement) -> CFTypeRef?
    ) -> Bool {
        let lowerValue = value.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if lowerValue.hasPrefix("https://") || lowerValue.hasPrefix("http://") {
            return true
        }
        if stringAttribute(kAXSubroleAttribute as CFString, on: element, copyAttribute: copyAttribute) == "AXSearchField" {
            return true
        }
        let metadata = [
            stringAttribute(kAXIdentifierAttribute as CFString, on: element, copyAttribute: copyAttribute),
            stringAttribute(kAXDescriptionAttribute as CFString, on: element, copyAttribute: copyAttribute),
            stringAttribute(kAXTitleAttribute as CFString, on: element, copyAttribute: copyAttribute),
        ]
        .compactMap { $0?.lowercased() }
        .joined(separator: " ")

        return addressBarHints.contains { metadata.contains($0) }
    }

    nonisolated private static func webURLAttribute(
        on element: AXUIElement,
        copyAttribute: (CFString, AXUIElement) -> CFTypeRef?
    ) -> String? {
        for attr in [kAXURLAttribute as CFString, kAXDocumentAttribute as CFString] {
            guard let raw = copyAttribute(attr, element) else { continue }
            let candidate: String?
            if CFGetTypeID(raw) == CFURLGetTypeID(), let url = raw as? URL {
                candidate = url.absoluteString
            } else if CFGetTypeID(raw) == CFStringGetTypeID(), let text = raw as? String {
                candidate = text
            } else {
                candidate = nil
            }
            if let candidate, WebsiteRoutePattern.parseActiveURL(candidate) != nil {
                return candidate
            }
        }
        return nil
    }

    nonisolated private static func elementAttribute(
        _ attribute: CFString,
        on element: AXUIElement,
        copyAttribute: (CFString, AXUIElement) -> CFTypeRef?
    ) -> AXUIElement? {
        guard let value = copyAttribute(attribute, element),
              CFGetTypeID(value) == AXUIElementGetTypeID()
        else {
            return nil
        }
        return unsafeDowncast(value, to: AXUIElement.self)
    }

    nonisolated private static func stringAttribute(
        _ attribute: CFString,
        on element: AXUIElement,
        copyAttribute: (CFString, AXUIElement) -> CFTypeRef?
    ) -> String? {
        guard let value = copyAttribute(attribute, element),
              CFGetTypeID(value) == CFStringGetTypeID()
        else {
            return nil
        }
        return value as? String
    }

    nonisolated private static func childElements(
        of element: AXUIElement,
        copyAttribute: (CFString, AXUIElement) -> CFTypeRef?
    ) -> [AXUIElement] {
        guard let raw = copyAttribute(kAXChildrenAttribute as CFString, element),
              CFGetTypeID(raw) == CFArrayGetTypeID(),
              let items = raw as? [AnyObject]
        else {
            return []
        }
        var result: [AXUIElement] = []
        result.reserveCapacity(items.count)
        for item in items where CFGetTypeID(item) == AXUIElementGetTypeID() {
            result.append(unsafeDowncast(item, to: AXUIElement.self))
        }
        return result
    }
}
