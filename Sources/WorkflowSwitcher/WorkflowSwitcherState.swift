import Foundation

/// A single row displayed in the pre-recording keyboard workflow switcher HUD.
struct WorkflowSwitcherRow: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let kind: WorkflowKind
    let input: WorkflowInput
    let ordinal: Int?
    let isActive: Bool
    let isRoutedAppWorkflow: Bool
}

/// Modifier flags normalized away from AppKit so key mapping stays Foundation-only and testable.
struct WorkflowSwitcherKeyModifiers: OptionSet, Equatable, Sendable {
    let rawValue: UInt8

    static let shift = Self(rawValue: 1 << 0)
    static let control = Self(rawValue: 1 << 1)
    static let option = Self(rawValue: 1 << 2)
    static let command = Self(rawValue: 1 << 3)
}

/// Semantic key actions understood by the workflow switcher HUD.
enum WorkflowSwitcherKey: Equatable, Sendable {
    case moveUp
    case moveDown
    case chooseHighlighted
    case chooseOrdinal(Int)
    case dismiss
    case ignored
}

/// Pure effects emitted by reducing a `WorkflowSwitcherKey` against `WorkflowSwitcherState`.
enum WorkflowSwitcherEffect: Equatable, Sendable {
    case none
    case highlight(UUID)
    case choose(UUID)
    case dismiss
}

/// Outcome reported when a workflow switcher HUD presentation ends.
enum WorkflowSwitcherResult: Equatable, Sendable {
    case chosen(UUID)
    case dismissed
}

/// Pure, Foundation-only model for the pre-recording workflow switcher HUD.
struct WorkflowSwitcherState: Equatable, Sendable {
    let rows: [WorkflowSwitcherRow]
    private(set) var selectedIndex: Int
    let routedWorkflowName: String?

    init?(rows: [WorkflowSwitcherRow], activeID: UUID, routedWorkflowName: String? = nil) {
        guard rows.isEmpty == false else { return nil }
        self.rows = rows
        self.selectedIndex = rows.firstIndex(where: { $0.id == activeID }) ?? 0
        self.routedWorkflowName = routedWorkflowName
    }

    init?(workflows: [Workflow], activeID: UUID, routedWorkflowID: UUID? = nil) {
        let rows = workflows.enumerated().map { index, workflow in
            WorkflowSwitcherRow(
                id: workflow.id,
                name: Self.displayName(for: workflow.name),
                kind: workflow.kind,
                input: workflow.input,
                ordinal: index < 9 ? index + 1 : nil,
                isActive: workflow.id == activeID,
                isRoutedAppWorkflow: workflow.id == routedWorkflowID
            )
        }
        let routedWorkflow = routedWorkflowID.flatMap { id in
            workflows.first { $0.id == id }
        }
        let routedName = routedWorkflow.map { Self.displayName(for: $0.name) }
        self.init(rows: rows, activeID: activeID, routedWorkflowName: routedName)
    }

    var highlightedWorkflowID: UUID {
        rows[selectedIndex].id
    }

    var routeNote: String? {
        Self.routeNote(for: routedWorkflowName)
    }

    static func routeNote(for routedWorkflowName: String?) -> String? {
        guard let routedWorkflowName else { return nil }
        return "Dictate in this app stays on \(routedWorkflowName). This changes the default."
    }

    mutating func reduce(_ key: WorkflowSwitcherKey) -> WorkflowSwitcherEffect {
        switch key {
        case .moveUp:
            selectedIndex = (selectedIndex - 1 + rows.count) % rows.count
            return .highlight(rows[selectedIndex].id)
        case .moveDown:
            selectedIndex = (selectedIndex + 1) % rows.count
            return .highlight(rows[selectedIndex].id)
        case .chooseHighlighted:
            return .choose(rows[selectedIndex].id)
        case .chooseOrdinal(let ordinal):
            let index = ordinal - 1
            guard index >= 0, index < rows.count else { return .none }
            return .choose(rows[index].id)
        case .dismiss:
            return .dismiss
        case .ignored:
            return .none
        }
    }

    private static func displayName(for rawName: String) -> String {
        rawName.isEmpty ? "Untitled" : rawName
    }
}

/// Pure key event mapper for the workflow switcher HUD.
enum WorkflowSwitcherKeyMap {
    private static let returnKeyCode: UInt16 = 36
    private static let tabKeyCode: UInt16 = 48
    private static let escapeKeyCode: UInt16 = 53
    private static let keypadEnterKeyCode: UInt16 = 76
    private static let downArrowKeyCode: UInt16 = 125
    private static let upArrowKeyCode: UInt16 = 126

    static func map(
        keyCode: UInt16,
        characters: String?,
        charactersIgnoringModifiers: String?,
        modifiers: WorkflowSwitcherKeyModifiers,
        isRepeat: Bool
    ) -> WorkflowSwitcherKey {
        let hasCommandOrOption = modifiers.contains(.command) || modifiers.contains(.option)
        let hasControl = modifiers.contains(.control)

        if keyCode == escapeKeyCode {
            return (hasCommandOrOption || hasControl) ? .ignored : .dismiss
        }

        if keyCode == upArrowKeyCode {
            return modifiers.isEmpty ? .moveUp : .ignored
        }

        if keyCode == downArrowKeyCode {
            return modifiers.isEmpty ? .moveDown : .ignored
        }

        if keyCode == tabKeyCode {
            if modifiers == .shift {
                return .moveUp
            }
            if modifiers.isEmpty {
                return .moveDown
            }
            return .ignored
        }

        if modifiers == .control {
            switch (charactersIgnoringModifiers ?? characters)?.lowercased() {
            case "p":
                return .moveUp
            case "n":
                return .moveDown
            default:
                return .ignored
            }
        }

        if keyCode == returnKeyCode || keyCode == keypadEnterKeyCode {
            return (modifiers.isEmpty && isRepeat == false) ? .chooseHighlighted : .ignored
        }

        guard isRepeat == false, hasCommandOrOption == false, hasControl == false else {
            return .ignored
        }

        if let digit = ordinalDigit(from: characters) {
            return .chooseOrdinal(digit)
        }

        if modifiers.isEmpty, let digit = ordinalDigit(fromKeyCode: keyCode) {
            return .chooseOrdinal(digit)
        }

        return .ignored
    }

    private static func ordinalDigit(from characters: String?) -> Int? {
        guard let characters,
              characters.unicodeScalars.count == 1,
              let scalar = characters.unicodeScalars.first else {
            return nil
        }
        let value = Int(scalar.value) - Int(UnicodeScalar("0").value)
        guard value >= 1, value <= 9 else { return nil }
        return value
    }

    private static func ordinalDigit(fromKeyCode keyCode: UInt16) -> Int? {
        switch keyCode {
        case 18, 83: 1
        case 19, 84: 2
        case 20, 85: 3
        case 21, 86: 4
        case 23, 87: 5
        case 22, 88: 6
        case 26, 89: 7
        case 28, 91: 8
        case 25, 92: 9
        default: nil
        }
    }
}
