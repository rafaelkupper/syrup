import ApplicationServices

/// One bounded Accessibility read, shared by the readers that walk another app's elements. A timeout
/// belongs to the element it is set on, not to the elements found through it, so every element gets
/// one before it is read. Without it, an app that has stopped answering holds each read for seconds.
enum AccessibilityAttribute {
    static func copy(_ attribute: CFString, from element: AXUIElement) -> CFTypeRef? {
        AXUIElementSetMessagingTimeout(element, DeliveryTarget.messagingTimeout)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value
    }
}
