import Foundation

/// One spoken-input to expected-output example attached to a custom workflow.
/// User content: never log `input` or `output`.
struct FewShotExample: Identifiable, Equatable, Hashable, Sendable, Codable {
    static let maximumPerWorkflow = 20

    let id: UUID
    var input: String
    var output: String

    init(id: UUID = UUID(), input: String, output: String) {
        self.id = id
        self.input = input
        self.output = output
    }

    /// Trimmed `(input, output)` when both sides have non-whitespace content, or `nil` for incomplete drafts.
    var trimmedPair: (input: String, output: String)? {
        let trimmedInput = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedOutput = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmedInput.isEmpty == false, trimmedOutput.isEmpty == false else {
            return nil
        }
        return (trimmedInput, trimmedOutput)
    }

    var isValidForPrompt: Bool {
        trimmedPair != nil
    }
}
