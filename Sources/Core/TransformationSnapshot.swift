import Foundation

/// What a run did with its input, kept with each history record so Retry can rebuild the
/// instruction even after the workflow is edited or deleted.
enum TransformationSnapshot: Equatable, Sendable, Codable {
    case translation(targetLanguage: String, toneInstruction: String)
    case polish(workflowName: String, intensity: PolishIntensity, toneInstruction: String)
    /// `instruction` is the rendered prompt the run sent. `prompt` keeps the workflow's own parts, so
    /// Retry composes them again with the current glossary; records from older builds lack it.
    case custom(workflowName: String, instruction: String, prompt: CustomPrompt? = nil)
    /// Retry composes the instruction again from `adjustment`; `instruction` is what the run sent.
    case revision(adjustment: String, instruction: String)
    case contextual(workflowName: String, instruction: String)

    /// A custom workflow's instruction, optional few-shot examples, and output-contract choice,
    /// without the glossary.
    struct CustomPrompt: Equatable, Sendable, Codable {
        let base: String
        let enforcesOutputContract: Bool
        let examples: [FewShotExample]

        init(
            base: String,
            enforcesOutputContract: Bool,
            examples: [FewShotExample] = []
        ) {
            self.base = base
            self.enforcesOutputContract = enforcesOutputContract
            self.examples = examples
        }

        private enum CodingKeys: String, CodingKey {
            case base
            case enforcesOutputContract
            case examples
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            base = try container.decode(String.self, forKey: .base)
            enforcesOutputContract = try container.decode(Bool.self, forKey: .enforcesOutputContract)
            examples = try container.decodeIfPresent([FewShotExample].self, forKey: .examples) ?? []
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(base, forKey: .base)
            try container.encode(enforcesOutputContract, forKey: .enforcesOutputContract)
            if examples.isEmpty == false {
                try container.encode(examples, forKey: .examples)
            }
        }
    }

    var displayName: String {
        switch self {
        case .translation:
            "Translate"
        case .polish(let workflowName, _, _):
            workflowName
        case .custom(let workflowName, _, _):
            workflowName
        case .revision:
            "Revise"
        case .contextual(let workflowName, _):
            workflowName
        }
    }
}
