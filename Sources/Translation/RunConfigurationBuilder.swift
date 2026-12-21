import Foundation

/// The settings a run is built from, read once at the trigger so later edits reach only the next run.
struct RunInputs: Sendable {
    let workflow: Workflow
    let provider: TranslationProvider
    let glossary: GlossaryList
    let dictation: DictationOptions
    let speechVocabulary: [String]
    var replacements: [Correction] = []
    var excludedMishearings: Set<String> = []
}

/// The only place a `RunConfiguration` is assembled. Each kind of run has one entry point:
/// a workflow run (with or without captured selection), a revision before and after its spoken
/// adjustment is known, and a retry of a failed history record.
enum RunConfigurationBuilder {
    /// A workflow run. `contextText` is the captured selection: the input of a selected-text workflow,
    /// or reference context for a voice workflow that opted in. Either way the history snapshot is
    /// contextual and its instruction never contains the selection.
    static func configuration(for inputs: RunInputs, contextText: String? = nil) -> RunConfiguration {
        let workflow = inputs.workflow
        let instructionContext = workflow.input == .voice && workflow.includeSelectionContext ? contextText : nil
        let snapshotInstruction = PromptBuilder.instruction(
            for: workflow.kind, examples: workflow.examples, glossary: inputs.glossary, dictation: inputs.dictation
        )
        let instruction = instructionContext == nil ? snapshotInstruction : PromptBuilder.instruction(
            for: workflow.kind, examples: workflow.examples, glossary: inputs.glossary, context: instructionContext, dictation: inputs.dictation
        )
        let purpose: RunPurpose = if case .transcribeOnly(let cleanup, let symbols) = workflow.kind {
            .transcribeOnly(cleanup: cleanup, spokenSymbols: symbols)
        } else {
            .dictation
        }
        return RunConfiguration(
            workflowID: workflow.id,
            deliveryOverride: workflow.deliveryOverride,
            workflowName: workflow.name,
            dictationLocaleID: workflow.dictationLocaleID,
            instruction: instruction,
            provider: inputs.provider,
            openAIProfileID: inputs.provider == .openAICompatible ? workflow.openAIProfileID : nil,
            transformation: snapshot(for: workflow, instruction: snapshotInstruction,
                                     isContextual: workflow.input == .selection || instructionContext != nil),
            purpose: purpose,
            contextText: contextText,
            speechVocabulary: inputs.speechVocabulary,
            speechEngine: workflow.speechEngine,
            corrections: composedCorrections(for: inputs),
            backgroundAudio: workflow.backgroundAudio,
            examples: workflow.examples,
            historyPrompt: purpose.isTransformation ? snapshotInstruction : nil
        )
    }

    /// A read-only local audio/video file transcription. Requires a voice workflow, strips any
    /// selection context, forces copy-only delivery, and leaves background audio untouched while
    /// preserving speech, correction, glossary, example, and provider settings.
    static func fileTranscription(for inputs: RunInputs) -> RunConfiguration? {
        let workflow = inputs.workflow
        guard workflow.input == .voice else { return nil }
        let instruction = PromptBuilder.instruction(
            for: workflow.kind,
            examples: workflow.examples,
            glossary: inputs.glossary,
            dictation: inputs.dictation
        )
        let purpose: RunPurpose = if case .transcribeOnly(let cleanup, let symbols) = workflow.kind {
            .transcribeOnly(cleanup: cleanup, spokenSymbols: symbols)
        } else {
            .dictation
        }
        return RunConfiguration(
            workflowID: workflow.id,
            deliveryOverride: .copyOnly,
            workflowName: workflow.name,
            dictationLocaleID: workflow.dictationLocaleID,
            instruction: instruction,
            provider: inputs.provider,
            openAIProfileID: inputs.provider == .openAICompatible ? workflow.openAIProfileID : nil,
            transformation: snapshot(for: workflow, instruction: instruction, isContextual: false),
            purpose: purpose,
            contextText: nil,
            speechVocabulary: inputs.speechVocabulary,
            speechEngine: workflow.speechEngine,
            corrections: composedCorrections(for: inputs),
            backgroundAudio: .keepPlaying,
            examples: workflow.examples,
            historyPrompt: purpose.isTransformation ? instruction : nil
        )
    }

    private static func composedCorrections(for inputs: RunInputs) -> [Correction] {
        guard inputs.workflow.input == .voice else { return [] }
        var corrections = inputs.workflow.corrections
        corrections.append(contentsOf: inputs.replacements.prefix(ReplacementList.maximumUsed))
        if inputs.workflow.kind.isTranscribeOnly || inputs.workflow.speechEngine.takesVocabulary == false {
            corrections.append(contentsOf: inputs.glossary.mishearingCorrections(
                protecting: inputs.speechVocabulary,
                excluding: inputs.excludedMishearings
            ))
        }
        return corrections
    }

    /// A revision at its trigger: the active workflow's speech settings and provider, and the captured
    /// earlier result. The instruction is empty until the spoken adjustment is transcribed.
    static func revision(of active: RunConfiguration, base: String) -> RunConfiguration {
        RunConfiguration(
            workflowID: active.workflowID,
            deliveryOverride: active.deliveryOverride,
            workflowName: active.workflowName,
            dictationLocaleID: active.dictationLocaleID,
            instruction: "",
            provider: active.provider,
            openAIProfileID: active.openAIProfileID,
            transformation: .revision(adjustment: "", instruction: ""),
            purpose: .revision(base: base),
            speechVocabulary: active.speechVocabulary,
            speechEngine: active.speechEngine,
            corrections: active.corrections,
            backgroundAudio: active.backgroundAudio
        )
    }

    /// A revision once its spoken adjustment is known. The instruction carries the adjustment, the
    /// glossary block frozen at the trigger, and the output contract.
    static func revision(
        _ configuration: RunConfiguration, adjustment: String, glossaryBlock: String?
    ) -> RunConfiguration {
        let instruction = revisionInstruction(adjustment: adjustment, glossaryBlock: glossaryBlock)
        return RunConfiguration(
            workflowID: configuration.workflowID,
            deliveryOverride: configuration.deliveryOverride,
            workflowName: configuration.workflowName,
            dictationLocaleID: configuration.dictationLocaleID,
            instruction: instruction,
            provider: configuration.provider,
            openAIProfileID: configuration.openAIProfileID,
            transformation: .revision(adjustment: adjustment, instruction: instruction),
            purpose: configuration.purpose,
            contextText: configuration.contextText,
            speechVocabulary: configuration.speechVocabulary,
            speechEngine: configuration.speechEngine,
            corrections: configuration.corrections,
            backgroundAudio: configuration.backgroundAudio,
            historyPrompt: instruction
        )
    }

    /// A retry of a failed record with `provider`, always with the current glossary. The instruction is
    /// composed again from the parts the record kept: target and tone, intensity and tone, the custom
    /// workflow's own instruction, or the spoken adjustment. Only a custom record from an older build, which kept just
    /// the rendered text, has its parts recovered from it first (`PromptBuilder.customPrompt(fromLegacy:)`).
    /// The configuration's snapshot records what the retry sends. Returns the configuration and the
    /// text to transform, or nil when a revision record lost its captured base.
    static func retry(
        transformation: TransformationSnapshot, transcript: String, output: String?,
        provider: TranslationProvider, openAIProfileID: UUID? = nil, activeWorkflow: Workflow,
        glossary: GlossaryList, dictation: DictationOptions
    ) -> (configuration: RunConfiguration, inputText: String)? {
        let inputText: String
        let purpose: RunPurpose
        switch transformation {
        case .revision:
            guard let output else { return nil }
            inputText = output
            purpose = .revision(base: output)
        case .translation, .polish, .custom, .contextual:
            inputText = transcript
            purpose = .dictation
        }
        // The new record keeps what this retry sends, not what the original run sent.
        let instruction: String
        let snapshot: TransformationSnapshot
        let retryExamples: [FewShotExample]
        switch transformation {
        case .translation(let targetLanguage, let toneInstruction):
            instruction = PromptBuilder.systemPrompt(
                targetLanguage: targetLanguage, toneInstruction: toneInstruction,
                glossary: glossary, dictation: dictation
            )
            snapshot = transformation
            retryExamples = []
        case .polish(_, let intensity, let toneInstruction):
            instruction = PromptBuilder.polishPrompt(
                intensity: intensity,
                toneInstruction: toneInstruction,
                glossary: glossary,
                dictation: dictation
            )
            snapshot = transformation
            retryExamples = []
        case .custom(let workflowName, let rendered, let saved):
            let prompt = saved ?? PromptBuilder.customPrompt(fromLegacy: rendered)
            instruction = PromptBuilder.instruction(
                for: .custom(instruction: prompt.base, enforceOutputContract: prompt.enforcesOutputContract),
                examples: prompt.examples,
                glossary: glossary
            )
            snapshot = .custom(workflowName: workflowName, instruction: instruction, prompt: prompt)
            retryExamples = prompt.examples
        case .revision(let adjustment, _):
            instruction = revisionInstruction(adjustment: adjustment, glossaryBlock: PromptBuilder.glossaryBlock(for: glossary))
            snapshot = .revision(adjustment: adjustment, instruction: instruction)
            retryExamples = []
        case .contextual(_, let rendered):
            instruction = rendered
            snapshot = transformation
            retryExamples = []
        }
        let configuration = RunConfiguration(
            workflowID: activeWorkflow.id,
            deliveryOverride: activeWorkflow.deliveryOverride,
            workflowName: snapshot.displayName,
            dictationLocaleID: activeWorkflow.dictationLocaleID,
            instruction: instruction,
            provider: provider,
            openAIProfileID: provider == .openAICompatible ? openAIProfileID : nil,
            transformation: snapshot,
            purpose: purpose,
            examples: retryExamples,
            historyPrompt: instruction
        )
        return (configuration, inputText)
    }

    /// A direct text transformation from AppIntents or the CLI: no audio capture or selection read.
    /// Spoken dictation editing instructions are always off, delivery is always copy-only, and voice
    /// workflows still apply workflow and global replacements (without speech mishearing rules).
    static func textTransformation(
        workflow: Workflow,
        provider: TranslationProvider,
        glossary: GlossaryList,
        replacements: [Correction] = []
    ) -> RunConfiguration? {
        guard workflow.kind.isTranscribeOnly == false else { return nil }
        let instruction = PromptBuilder.instruction(
            for: workflow.kind,
            examples: workflow.examples,
            glossary: glossary,
            context: nil,
            dictation: .off
        )
        let corrections: [Correction]
        if workflow.input == .voice {
            var composed = workflow.corrections
            composed.append(contentsOf: replacements.prefix(ReplacementList.maximumUsed))
            corrections = composed
        } else {
            corrections = []
        }
        return RunConfiguration(
            workflowID: workflow.id,
            deliveryOverride: .copyOnly,
            workflowName: workflow.name,
            dictationLocaleID: workflow.dictationLocaleID,
            instruction: instruction,
            provider: provider,
            openAIProfileID: provider == .openAICompatible ? workflow.openAIProfileID : nil,
            transformation: snapshot(for: workflow, instruction: instruction, isContextual: false),
            purpose: .dictation,
            contextText: nil,
            speechVocabulary: [],
            speechEngine: workflow.speechEngine,
            corrections: corrections,
            examples: workflow.examples,
            historyPrompt: instruction
        )
    }

    /// Reprocesses a stored dictation transcript through another workflow. Always copies only
    /// and leaves corrections empty because `record.transcript` already holds the post-correction text.
    static func reprocess(
        workflow: Workflow,
        provider: TranslationProvider,
        glossary: GlossaryList,
        dictation: DictationOptions
    ) -> RunConfiguration? {
        guard workflow.acceptsStoredTranscript else { return nil }
        let instruction = PromptBuilder.instruction(
            for: workflow.kind,
            examples: workflow.examples,
            glossary: glossary,
            dictation: dictation
        )
        return RunConfiguration(
            workflowID: workflow.id,
            deliveryOverride: .copyOnly,
            workflowName: workflow.name,
            dictationLocaleID: workflow.dictationLocaleID,
            instruction: instruction,
            provider: provider,
            openAIProfileID: provider == .openAICompatible ? workflow.openAIProfileID : nil,
            transformation: snapshot(for: workflow, instruction: instruction, isContextual: false),
            purpose: .dictation,
            speechVocabulary: [],
            speechEngine: workflow.speechEngine,
            corrections: [],
            examples: workflow.examples,
            historyPrompt: instruction
        )
    }

    /// A revision's instruction: the adjustment, the glossary block, and the output contract.
    private static func revisionInstruction(adjustment: String, glossaryBlock: String?) -> String {
        PromptBuilder.compose(
            base: PromptBuilder.revisionInstruction(adjustment: adjustment),
            glossary: glossaryBlock,
            context: nil,
            contract: PromptBuilder.outputContract
        )
    }

    private static func snapshot(
        for workflow: Workflow, instruction: String, isContextual: Bool
    ) -> TransformationSnapshot {
        if isContextual {
            return .contextual(workflowName: workflow.name, instruction: instruction)
        }
        switch workflow.kind {
        case .translation(let targetLanguage, let tonePreset, let customToneText):
            return .translation(
                targetLanguage: targetLanguage,
                toneInstruction: tonePreset.instruction(customText: customToneText)
            )
        case .polish(let intensity, let tonePreset, let customToneText):
            return .polish(
                workflowName: workflow.name,
                intensity: intensity,
                toneInstruction: tonePreset.instruction(customText: customToneText)
            )
        case .custom(let base, let enforcesOutputContract):
            return .custom(
                workflowName: workflow.name, instruction: instruction,
                prompt: .init(
                    base: base,
                    enforcesOutputContract: enforcesOutputContract,
                    examples: workflow.examples
                )
            )
        case .transcribeOnly:
            return .contextual(workflowName: workflow.name, instruction: "")
        }
    }
}
