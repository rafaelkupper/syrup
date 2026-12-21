import Foundation

/// Pure host and optional path-prefix normalization and matching for browser website auto-routing.
/// Accepts only web hosts (`http`/`https` or bare domain/path strings from browser address bars)
/// and rejects non-web schemes (`file:`, `chrome:`, `about:`, `javascript:`, `data:`, etc.).
enum WebsiteRoutePattern {
    static let maximumPatternLength = 500

    struct ParsedURL: Equatable, Sendable {
        let host: String
        let path: String
    }

    private struct MatchRank: Comparable {
        let pathLength: Int
        let hostLength: Int
        let isExactHost: Bool
        let pattern: String

        static func < (lhs: MatchRank, rhs: MatchRank) -> Bool {
            if lhs.pathLength != rhs.pathLength {
                return lhs.pathLength < rhs.pathLength
            }
            if lhs.hostLength != rhs.hostLength {
                return lhs.hostLength < rhs.hostLength
            }
            if lhs.isExactHost != rhs.isExactHost {
                return lhs.isExactHost == false && rhs.isExactHost == true
            }
            return lhs.pattern > rhs.pattern
        }
    }

    /// Normalizes a user-authored domain or URL prefix into a canonical lowercase key such as
    /// `"mail.google.com"` or `"github.com/acme"`, or returns `nil` when invalid.
    static func normalize(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false,
              trimmed.count <= maximumPatternLength,
              trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }) == false
        else {
            return nil
        }

        guard let parsed = parseWebInput(trimmed, allowWildcardPrefix: true) else {
            return nil
        }
        return parsed.path.isEmpty ? parsed.host : "\(parsed.host)\(parsed.path)"
    }

    /// Parses an active browser URL (or address-bar string without scheme) into lowercase host + path.
    /// Rejects non-web schemes such as `file://`, `chrome://`, `about:`, `javascript:`, and `data:`.
    static func parseActiveURL(_ rawURL: String) -> ParsedURL? {
        let trimmed = rawURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty == false,
              trimmed.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) || CharacterSet.whitespacesAndNewlines.contains($0) }) == false
        else {
            return nil
        }
        return parseWebInput(trimmed, allowWildcardPrefix: false)
    }

    /// Returns the most specific matching workflow ID for an active browser URL, or `nil`.
    static func bestMatchingWorkflowID(for activeURL: String?, in routes: [String: UUID]) -> UUID? {
        guard routes.isEmpty == false,
              let activeURL,
              let active = parseActiveURL(activeURL)
        else {
            return nil
        }

        var best: (rank: MatchRank, workflowID: UUID)?
        for (pattern, workflowID) in routes {
            guard let parsedPattern = parseWebInput(pattern, allowWildcardPrefix: false) else {
                continue
            }
            guard hostMatches(activeHost: active.host, patternHost: parsedPattern.host),
                  pathMatches(activePath: active.path, patternPath: parsedPattern.path)
            else {
                continue
            }
            let rank = MatchRank(
                pathLength: parsedPattern.path.count,
                hostLength: parsedPattern.host.count,
                isExactHost: active.host == parsedPattern.host,
                pattern: pattern
            )
            if best == nil || rank > best!.rank {
                best = (rank, workflowID)
            }
        }
        return best?.workflowID
    }

    // MARK: - Internals

    private static func parseWebInput(_ input: String, allowWildcardPrefix: Bool) -> ParsedURL? {
        var remainder = input
        let lower = remainder.lowercased()

        if lower.hasPrefix("https://") {
            remainder = String(remainder.dropFirst("https://".count))
        } else if lower.hasPrefix("http://") {
            remainder = String(remainder.dropFirst("http://".count))
        } else {
            // Reject any other explicit URI scheme (e.g. file://, chrome://, about:, javascript:, data:).
            let prefixBeforeSlash = remainder.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
            if let colonIndex = prefixBeforeSlash.firstIndex(of: ":") {
                let afterColon = prefixBeforeSlash[prefixBeforeSlash.index(after: colonIndex)...]
                let isPort = afterColon.isEmpty == false && afterColon.allSatisfy(\.isASCII) && afterColon.allSatisfy(\.isNumber)
                if isPort == false {
                    return nil
                }
            }
        }

        if allowWildcardPrefix, remainder.hasPrefix("*.") {
            remainder = String(remainder.dropFirst(2))
        }

        // Drop query and fragment before splitting host and path.
        if let queryIndex = remainder.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            remainder = String(remainder[..<queryIndex])
        }
        guard remainder.isEmpty == false else { return nil }

        let authority: String
        let rawPath: String
        if let slashIndex = remainder.firstIndex(of: "/") {
            authority = String(remainder[..<slashIndex])
            rawPath = String(remainder[slashIndex...])
        } else {
            authority = remainder
            rawPath = ""
        }

        // Reject userinfo (`user@host`) and empty authority.
        guard authority.isEmpty == false, authority.contains("@") == false else {
            return nil
        }

        // Strip optional `:port`.
        let hostPart: String
        if let colonIndex = authority.firstIndex(of: ":") {
            let portPart = authority[authority.index(after: colonIndex)...]
            guard portPart.isEmpty == false, portPart.allSatisfy({ $0.isASCII && $0.isNumber }) else {
                return nil
            }
            hostPart = String(authority[..<colonIndex])
        } else {
            hostPart = authority
        }

        var normalizedHost = hostPart.lowercased()
        while normalizedHost.hasSuffix(".") {
            normalizedHost.removeLast()
        }
        if normalizedHost.hasPrefix("www."), normalizedHost.count > 4 {
            normalizedHost = String(normalizedHost.dropFirst(4))
        }
        guard isValidHost(normalizedHost) else {
            return nil
        }

        let normalizedPath = normalizePath(rawPath)
        return ParsedURL(host: normalizedHost, path: normalizedPath)
    }

    private static func isValidHost(_ host: String) -> Bool {
        guard host.isEmpty == false, host.count <= 253 else { return false }
        if host == "localhost" {
            return true
        }
        guard host.contains(".") else { return false }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2 else { return false }
        for label in labels {
            guard label.isEmpty == false,
                  label.count <= 63,
                  label.first != "-",
                  label.last != "-"
            else {
                return false
            }
            for scalar in label.unicodeScalars {
                let isLowerAlpha = scalar.value >= 97 && scalar.value <= 122
                let isDigit = scalar.value >= 48 && scalar.value <= 57
                let isHyphen = scalar.value == 45
                if (isLowerAlpha || isDigit || isHyphen) == false {
                    return false
                }
            }
        }
        return true
    }

    private static func normalizePath(_ rawPath: String) -> String {
        guard rawPath.isEmpty == false else { return "" }
        let segments = rawPath.split(separator: "/", omittingEmptySubsequences: true)
        guard segments.isEmpty == false else { return "" }
        return "/" + segments.map { $0.lowercased() }.joined(separator: "/")
    }

    private static func hostMatches(activeHost: String, patternHost: String) -> Bool {
        activeHost == patternHost || activeHost.hasSuffix("." + patternHost)
    }

    private static func pathMatches(activePath: String, patternPath: String) -> Bool {
        guard patternPath.isEmpty == false else { return true }
        return activePath == patternPath || activePath.hasPrefix(patternPath + "/")
    }
}
