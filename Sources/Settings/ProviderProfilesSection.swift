import SwiftUI

/// Pure copy and counts for provider profile confirmation dialogs.
enum ProviderProfileCopy {
    struct DeleteConfirmation: Equatable, Sendable {
        let message: String
        let detail: String
        let confirmTitle: String
    }

    static func affectedWorkflowCount(for profileID: UUID, in workflows: [Workflow]) -> Int {
        workflows.filter { $0.openAIProfileID == profileID }.count
    }

    static func deleteConfirmation(
        profileName: String,
        affectedWorkflowCount: Int
    ) -> DeleteConfirmation {
        let detail: String = switch affectedWorkflowCount {
        case 0:
            "Its saved API key will be removed. This can't be undone."
        case 1:
            "1 workflow using it will switch to the default OpenAI-compatible server, and its saved API key will be removed. This can't be undone."
        default:
            "\(affectedWorkflowCount) workflows using it will switch to the default OpenAI-compatible server, and its saved API key will be removed. This can't be undone."
        }
        return DeleteConfirmation(
            message: "Delete “\(profileName)”?",
            detail: detail,
            confirmTitle: "Delete Profile"
        )
    }
}

/// Manages named OpenAI-compatible provider profiles in Models, outside the global provider switch
/// so Apple On-Device and CLI users can still configure per-workflow OpenAI-compatible endpoints.
struct ProviderProfilesSection: View {
    @Bindable var settings: AppSettings
    let keychainStore: KeychainStore

    @State private var expandedProfileIDs: Set<UUID> = []
    @State private var deletionErrorMessage: String?

    var body: some View {
        Section {
            if settings.providerProfilesAreEditable == false {
                Label(
                    "Your saved provider profiles were written by a newer version of Syrup and can't be changed in this build.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(.callout)
                .foregroundStyle(.orange)
            } else if settings.providerProfileList.profiles.isEmpty {
                Text("No provider profiles yet. Add one to give individual workflows their own server, model, and API key.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }

            ForEach(settings.providerProfileList.profiles) { profile in
                profileRow(profile)
                    .id("\(profile.id.uuidString)-\(settings.configurationImportGeneration)")
            }

            if let deletionErrorMessage {
                Text(deletionErrorMessage)
                    .font(.callout)
                    .foregroundStyle(.red)
            }
        } header: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Provider profiles")
                    Text("Additional OpenAI-compatible servers for individual workflows.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Menu("Add Profile") {
                    ForEach(ProviderProfilePreset.builtIn) { preset in
                        Button(preset.name) {
                            addProfile(from: preset)
                        }
                    }
                    Divider()
                    Button("Custom Server…", action: addCustomProfile)
                }
                .disabled(
                    settings.providerProfilesAreEditable == false
                        || settings.providerProfileList.profiles.count >= ProviderProfileList.maximumProfiles
                )
            }
        }
        .onChange(of: settings.configurationImportGeneration) { _, _ in
            expandedProfileIDs = []
            deletionErrorMessage = nil
        }
        .onChange(of: settings.providerProfileList.profiles.map(\.id)) { _, ids in
            expandedProfileIDs.formIntersection(ids)
        }
    }

    private func profileRow(_ profile: ProviderProfile) -> some View {
        DisclosureGroup(
            isExpanded: Binding(
                get: { expandedProfileIDs.contains(profile.id) },
                set: { isExpanded in
                    if isExpanded {
                        expandedProfileIDs.insert(profile.id)
                    } else {
                        expandedProfileIDs.remove(profile.id)
                    }
                }
            )
        ) {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Name") {
                    TextField("Name", text: fieldBinding(for: profile.id, keyPath: \.name))
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .multilineTextAlignment(.leading)
                        .frame(width: 260)
                }

                EndpointFields(
                    baseURL: fieldBinding(for: profile.id, keyPath: \.baseURL),
                    modelName: fieldBinding(for: profile.id, keyPath: \.modelName),
                    account: .profile(profile.id),
                    keychainStore: keychainStore
                )

                HStack {
                    Spacer()
                    Button("Delete Profile…", role: .destructive) {
                        confirmDelete(profile)
                    }
                    .disabled(settings.providerProfilesAreEditable == false)
                }
            }
            .padding(.top, 6)
        } label: {
            HStack(spacing: 8) {
                Text(profile.displayName)
                    .fontWeight(.medium)
                Spacer()
                Text(profileSubtitle(profile))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
    }

    private func profileSubtitle(_ profile: ProviderProfile) -> String {
        let host = HomeStatus.destination(provider: .openAICompatible, baseURL: profile.baseURL)
        let model = profile.modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        return [host, model.isEmpty ? nil : model].compactMap(\.self).joined(separator: " · ")
    }

    private func fieldBinding(
        for profileID: UUID,
        keyPath: WritableKeyPath<ProviderProfile, String>
    ) -> Binding<String> {
        Binding {
            settings.providerProfileList.profile(id: profileID)?[keyPath: keyPath] ?? ""
        } set: { value in
            guard var current = settings.providerProfileList.profile(id: profileID) else { return }
            current[keyPath: keyPath] = value
            settings.updateProviderProfile(current)
        }
    }

    private func addProfile(from preset: ProviderProfilePreset) {
        deletionErrorMessage = nil
        let profile = preset.makeProfile(existing: settings.providerProfileList)
        if settings.addProviderProfile(profile) {
            expandedProfileIDs.insert(profile.id)
        }
    }

    private func addCustomProfile() {
        deletionErrorMessage = nil
        let profile = ProviderProfile(
            name: settings.providerProfileList.uniqueName(basedOn: "OpenAI-compatible"),
            baseURL: AppSettings.defaultBaseURL,
            modelName: AppSettings.defaultModelName
        )
        if settings.addProviderProfile(profile) {
            expandedProfileIDs.insert(profile.id)
        }
    }

    private func confirmDelete(_ profile: ProviderProfile) {
        deletionErrorMessage = nil
        let affectedCount = ProviderProfileCopy.affectedWorkflowCount(
            for: profile.id,
            in: settings.workflowList.workflows
        )
        let confirmation = ProviderProfileCopy.deleteConfirmation(
            profileName: profile.displayName,
            affectedWorkflowCount: affectedCount
        )
        guard confirmDestructiveAction(
            message: confirmation.message,
            detail: confirmation.detail,
            confirmTitle: confirmation.confirmTitle
        ) else { return }

        do {
            let deleted = try settings.deleteProviderProfile(id: profile.id, keychainStore: keychainStore)
            if deleted {
                expandedProfileIDs.remove(profile.id)
            } else {
                deletionErrorMessage = "This profile couldn't be deleted because saved settings are from a newer version of Syrup."
            }
        } catch {
            deletionErrorMessage = userMessage(for: error)
        }
    }
}
