import Foundation

/// Strict allowlist parser for opt-in `syrup://` deep links.
/// Never logs URLs, query parameters, or workflow names.
enum DeepLinkParser {
    static let scheme = "syrup"
    static let maximumURLLength = 2048
    static let maximumNameLength = 200

    static func parse(_ url: URL) -> AutomationCommand? {
        guard url.absoluteString.utf8.count <= maximumURLLength,
              let components = URLComponents(string: url.absoluteString),
              components.scheme?.lowercased() == scheme,
              components.user == nil,
              components.password == nil,
              components.port == nil,
              components.fragment == nil,
              components.path.isEmpty || components.path == "/",
              let action = components.host?.lowercased()
        else {
            return nil
        }

        switch action {
        case "workflow":
            guard let reference = parseWorkflowReference(from: components) else { return nil }
            return .selectWorkflow(reference)

        case "start":
            guard let reference = parseOptionalWorkflowReference(from: components) else { return nil }
            return .dictation(.start, reference)

        case "toggle":
            guard let reference = parseOptionalWorkflowReference(from: components) else { return nil }
            return .dictation(.toggle, reference)

        case "stop":
            guard components.percentEncodedQuery == nil else { return nil }
            return .dictation(.stop, nil)

        case "cancel":
            guard components.percentEncodedQuery == nil else { return nil }
            return .dictation(.cancel, nil)

        case "pause":
            guard components.percentEncodedQuery == nil else { return nil }
            return .setPaused(true, .link)

        case "resume":
            guard components.percentEncodedQuery == nil else { return nil }
            return .setPaused(false, .link)

        case "settings":
            guard components.percentEncodedQuery == nil else { return nil }
            return .openSettings

        default:
            return nil
        }
    }

    private static func parseOptionalWorkflowReference(
        from components: URLComponents
    ) -> AutomationWorkflowReference?? {
        guard components.percentEncodedQuery != nil else {
            return .some(nil)
        }
        guard let reference = parseWorkflowReference(from: components) else {
            return nil
        }
        return .some(reference)
    }

    private static func parseWorkflowReference(
        from components: URLComponents
    ) -> AutomationWorkflowReference? {
        guard let items = components.queryItems, items.count == 1 else {
            return nil
        }
        let item = items[0]
        guard let rawValue = item.value else {
            return nil
        }
        switch item.name {
        case "id":
            guard let id = UUID(uuidString: rawValue) else { return nil }
            return .id(id)
        case "name":
            guard rawValue.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) == false else {
                return nil
            }
            let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard trimmed.isEmpty == false, trimmed.count <= maximumNameLength else {
                return nil
            }
            return .name(trimmed)
        default:
            return nil
        }
    }
}
