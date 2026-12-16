import Foundation
import Observation

/// Page-owned display projections. Source JSON and saved overrides remain in
/// AppStore; scrolling rows receive only bounded strings and effective switches.
@MainActor @Observable final class PresetPresentationCache {
    struct Summary: Identifiable, Equatable {
        let id: UUID
        let name: String
        let apiFamily: String
        let promptCount: Int
    }

    struct Prompt: Identifiable, Equatable {
        let id: String
        let name: String
        let preview: String
        let enabled: Bool
    }

    struct Selection: Equatable {
        let id: UUID
        let prompts: [Prompt]
        let generation: GenerationParameters
    }

    private struct Snapshot {
        let summaries: [Summary]
        let selectedID: UUID?
        let selection: Selection?
    }

    // Keep independent observation surfaces. Editing a prompt must not
    // invalidate the library, its selection buttons or the script host.
    private(set) var summaries: [Summary] = []
    private(set) var selectedID: UUID?
    private(set) var selection: Selection?
    private(set) var isPrepared = false

    private struct Inputs: Equatable {
        let presets: [ImportedPreset]
        let selectedID: UUID?
    }

    /// Unrelated scripts, regexes and generation settings do not invalidate a
    /// prompt projection. These inputs match ImportedPreset's modern/legacy paths.
    private struct PromptSource: Equatable {
        let prompts: JSONValue?
        let order: JSONValue?
        let main: JSONValue?
        let supplement: JSONValue?
        let history: JSONValue?

        init(_ preset: ImportedPreset) {
            prompts = preset.raw["prompts"]
            order = preset.raw["prompt_order"]
            main = preset.raw["main_prompt"] ?? preset.raw["system_prompt"]
                ?? preset.raw.value(at: ["instruct", "system_prompt"])
            supplement = preset.raw["nsfw_prompt"]
            history = preset.raw["post_history_instructions"] ?? preset.raw["jailbreak_prompt"]
        }
    }

    private struct PromptContent {
        let id: String
        let name: String
        let preview: String
        let defaultEnabled: Bool

        init(_ item: PresetPromptItem) {
            id = item.id
            name = item.name
            preview = item.marker ? String(localized: "由角色卡或对话自动填充") : String(item.content.prefix(100))
            defaultEnabled = item.enabled
        }
    }

    private struct Entry {
        let source: PromptSource
        let count: Int
        var content: [PromptContent]?
    }

    @ObservationIgnored private var entries: [UUID: Entry] = [:]
    @ObservationIgnored private var inputs: Inputs?
    @ObservationIgnored private weak var store: AppStore?
    @ObservationIgnored private var observationRevision = UUID()

    func start(store: AppStore) {
        self.store = store
        refresh()
    }

    func stop() {
        observationRevision = UUID()
        store = nil
    }

    /// Observe mutations outside body/row layout. Scrolling performs no source
    /// JSON comparisons, parsing, hashing or preview generation. Since AppState
    /// is one observable value, refreshes reuse each unchanged prompt projection.
    func refresh() {
        guard let store else { return }
        let revision = UUID()
        observationRevision = revision
        let nextInputs = withObservationTracking {
            Inputs(presets: store.state.presets, selectedID: store.selectedPresetID)
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.observationRevision == revision else { return }
                self.refresh()
            }
        }
        // AppState is a single observable value. A variable/script/chat write
        // also wakes this observer, although its preset array is still the same
        // copy-on-write value. Array equality can take its shared-storage fast
        // path before we walk presets, compare JSON or rebuild prompt arrays.
        guard nextInputs != inputs else { return }
        inputs = nextInputs
        let next = project(presets: nextInputs.presets, selectedID: nextInputs.selectedID)
        if next.summaries != summaries { summaries = next.summaries }
        if next.selectedID != selectedID { selectedID = next.selectedID }
        if next.selection != selection { selection = next.selection }
        if !isPrepared { isPrepared = true }
    }

    private func project(presets: [ImportedPreset], selectedID: UUID?) -> Snapshot {
        var retainedEntries: [UUID: Entry] = [:]
        retainedEntries.reserveCapacity(presets.count)
        var summaries: [Summary] = []
        summaries.reserveCapacity(presets.count)
        var selection: Selection?

        for preset in presets {
            let source = PromptSource(preset)
            var entry: Entry
            if let cached = entries[preset.id], cached.source == source {
                entry = cached
            } else if preset.id == selectedID {
                let content = preset.promptItems.map(PromptContent.init)
                entry = Entry(source: source, count: content.count, content: content)
            } else {
                entry = Entry(source: source, count: preset.promptItemCount, content: nil)
            }

            summaries.append(Summary(id: preset.id, name: preset.name, apiFamily: preset.apiFamily, promptCount: entry.count))
            if preset.id == selectedID {
                let content = entry.content ?? preset.promptItems.map(PromptContent.init)
                entry.content = content
                selection = Selection(id: preset.id, prompts: content.map { item in
                    Prompt(id: item.id, name: item.name, preview: item.preview,
                           enabled: preset.promptEnabledOverrides[item.id] ?? item.defaultEnabled)
                }, generation: preset.generation)
            }
            retainedEntries[preset.id] = entry
        }

        let result = Snapshot(summaries: summaries, selectedID: selectedID, selection: selection)
        entries = retainedEntries
        return result
    }
}
