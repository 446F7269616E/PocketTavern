import Foundation
import JavaScriptCore

nonisolated struct SelectedWorldInfo {
    var before: [String] = []
    var after: [String] = []
    var exampleBefore: [String] = []
    var exampleAfter: [String] = []
    var injections: [PromptInjection] = []
    var outlets: [String: [String]] = [:]
}

nonisolated private struct WorldInfoCandidate {
    let entry: WorldBookEntry
    let scanDepth: Int
    let mode: WorldBookActivationMode
    let book: String?
    let bookID: UUID
    let bookBudget: Int?
    let isCharacterLore: Bool
    let scansRecursively: Bool
}

nonisolated struct WorldInfoDestinations {
    let before: Bool
    let after: Bool
    let examples: Bool
    let history: Bool
    let outletNames: Set<String>
    let hasDynamicOutlets: Bool

    var hasDestination: Bool { before || after || examples || history || hasDynamicOutlets || !outletNames.isEmpty }

    func includes(_ entry: WorldBookEntry) -> Bool {
        switch entry.insertionPosition {
        case 0: before
        case 1: after
        case 2, 3: false // This host has no separate Author's Note anchor.
        case 4: history
        case 5, 6: examples
        case 7: entry.outletName.map { hasDynamicOutlets || outletNames.contains($0) } ?? false
        default: false
        }
    }
}

nonisolated private struct WorldInfoScanSettings {
    let depth: Int
    let includeNames: Bool
    let caseSensitive: Bool
    let matchWholeWords: Bool
    let recursive: Bool
    let maxRecursionSteps: Int
    let minActivations: Int
    let minActivationsDepthMax: Int
    let contextPercentage: Int?
    let budgetCap: Int?
    let useGroupScoring: Bool
    let insertionStrategy: Int

    init(_ settings: SillyTavernSettings?) {
        let root = settings?.raw
        let nested = root?["world_info_settings"]
        func value(_ suffix: String) -> JSONValue? { nested?["world_info_" + suffix] ?? root?["world_info_" + suffix] }
        depth = max(0, value("depth")?.intValue ?? 2)
        includeNames = value("include_names")?.boolValue ?? false
        caseSensitive = value("case_sensitive")?.boolValue ?? false
        matchWholeWords = value("match_whole_words")?.boolValue ?? false
        recursive = value("recursive")?.boolValue ?? false
        minActivations = max(0, value("min_activations")?.intValue ?? 0)
        maxRecursionSteps = minActivations > 0 ? 0 : max(0, value("max_recursion_steps")?.intValue ?? 0)
        minActivationsDepthMax = max(0, value("min_activations_depth_max")?.intValue ?? 0)
        contextPercentage = value("budget")?.intValue.map { min(100, max(0, $0)) }
        budgetCap = value("budget_cap")?.intValue.flatMap { $0 > 0 ? $0 : nil }
        useGroupScoring = value("use_group_scoring")?.boolValue ?? false
        insertionStrategy = value("character_strategy")?.intValue ?? 0
    }

    func tokenLimit(contextSize: Int?) -> Int? {
        let percentageLimit = contextSize.flatMap { size in
            contextPercentage.map { Int(Double(max(0, min(size, 100_000_000))) * Double($0) / 100) }
        }
        return [percentageLimit, budgetCap].compactMap { $0 }.min()
    }
}

nonisolated enum WorldInfoOutlets {
    private static let expression = try? NSRegularExpression(pattern: #"\{\{\s*(?i:outlet)::([^{}]*)\}\}"#)

    private static func matches(in text: String) -> [(range: Range<String.Index>, name: String)] {
        guard text.contains("::"), let expression else { return [] }
        return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            guard let whole = Range(match.range, in: text), let name = Range(match.range(at: 1), in: text) else { return nil }
            return (whole, text[name].trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    static func names(in text: String) -> [String] { matches(in: text).compactMap { $0.name.nonEmpty } }

    static func expand(_ text: String, values: [String: [String]]) -> String {
        let tokens = matches(in: text)
        guard !tokens.isEmpty else { return text }
        var output = ""
        var cursor = text.startIndex
        for token in tokens {
            output += text[cursor..<token.range.lowerBound]
            // Replacements are terminal values. An outlet cannot call another outlet.
            output += values[token.name]?.joined(separator: "\n") ?? ""
            cursor = token.range.upperBound
        }
        return output + text[cursor...]
    }
}

private extension WorldBookEntry {
    nonisolated func field(_ name: String, alias: String) -> JSONValue? {
        raw[name] ?? raw[alias] ?? raw["extensions"]?[name] ?? raw["extensions"]?[alias]
    }

    nonisolated var outletName: String? {
        field("outletName", alias: "outlet_name")?.stringValue?.nonEmpty
    }
    nonisolated var activationDelay: Int { max(0, raw["delay"]?.intValue ?? raw["extensions"]?["delay"]?.intValue ?? 0) }
    nonisolated var excludesRecursion: Bool { field("excludeRecursion", alias: "exclude_recursion")?.boolValue == true }
    nonisolated var preventsRecursion: Bool { field("preventRecursion", alias: "prevent_recursion")?.boolValue == true }
    nonisolated var recursionDelay: Int {
        let value = field("delayUntilRecursion", alias: "delay_until_recursion")
        return max(0, value?.intValue ?? (value?.boolValue == true ? 1 : 0))
    }
    nonisolated var ignoresBudget: Bool { field("ignoreBudget", alias: "ignore_budget")?.boolValue == true }
    nonisolated var inclusionGroups: Set<String> {
        let labels = field("group", alias: "group")?.stringValue ?? ""
        return Set(labels.split(separator: ",").compactMap { $0.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty })
    }
    nonisolated var groupWeight: Int { min(1_000_000, max(0, field("groupWeight", alias: "group_weight")?.intValue ?? 100)) }
    nonisolated var groupOverride: Bool { field("groupOverride", alias: "group_override")?.boolValue == true }
    nonisolated var groupScoring: Bool? { field("useGroupScoring", alias: "use_group_scoring")?.boolValue }

    nonisolated func matchesCharacter(_ character: ImportedCharacter?) -> Bool {
        let filter = field("characterFilter", alias: "character_filter")
        let names = JSONValue.stringArray(filter?["names"])
        let tags = JSONValue.stringArray(filter?["tags"])
        guard !names.isEmpty || !tags.isEmpty else { return true }
        let matchedName = character.map { names.contains($0.name) } ?? false
        let characterTags = JSONValue.stringArray(character?.data["tags"] ?? character?.raw["tags"])
        let matches = matchedName || !Set(characterTags).isDisjoint(with: tags)
        return (filter?["isExclude"]?.boolValue ?? filter?["is_exclude"]?.boolValue) == true ? !matches : matches
    }
}

nonisolated struct WorldInfoSelector {
    func select(history: [ChatMessage], character: ImportedCharacter?, worldBooks: [ImportedWorldBook], context: PromptContext, settings: SillyTavernSettings?,
                contextSize: Int?,
                generationType: String, destinations: WorldInfoDestinations, additionalScanText: [String],
                templateVariables: JSONValue, allowsTemplates: Bool, templateBooks: PromptTemplateBookDirectory,
                renderer: PromptTemplateRenderer,
                transform: (@Sendable (String, Int?) async -> String)? = nil,
                observer: (@Sendable (JSONValue) -> Void)? = nil,
                isolation: isolated (any Actor)? = #isolation) async throws -> SelectedWorldInfo {
        var result = SelectedWorldInfo()
        guard destinations.hasDestination else { return result }
        let scanSettings = WorldInfoScanSettings(settings)
        func hasDestination(_ entry: WorldBookEntry) -> Bool {
            guard destinations.includes(entry), entry.matchesCharacter(character),
                  history.count >= entry.activationDelay,
                  !entry.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            let entryTriggers = JSONValue.stringArray(entry.raw["triggers"] ?? entry.raw["extensions"]?["triggers"])
            return entryTriggers.isEmpty || entryTriggers.contains(generationType)
        }
        var catalogue: [WorldInfoCandidate] = []
        if let character {
            let book = character.data["character_book"] ?? character.raw["character_book"]
            for entry in character.worldBookEntries where (character.worldBookEntryOverrides[entry.id] ?? entry.enabled) && hasDestination(entry) {
                catalogue.append(WorldInfoCandidate(entry: entry,
                    scanDepth: book?["scan_depth"]?.intValue ?? scanSettings.depth,
                    mode: character.worldBookEntryModeOverrides[entry.id] ?? entry.activationMode,
                    book: character.worldBookName, bookID: character.id, bookBudget: book?["token_budget"]?.intValue,
                    isCharacterLore: true, scansRecursively: book?["recursive_scanning"]?.boolValue ?? scanSettings.recursive))
            }
        }
        for book in worldBooks {
            for entry in book.entries where entry.enabled && hasDestination(entry) {
                catalogue.append(WorldInfoCandidate(entry: entry, scanDepth: book.raw["scan_depth"]?.intValue ?? scanSettings.depth,
                                                    mode: entry.activationMode, book: book.name, bookID: book.id,
                                                    bookBudget: book.raw["token_budget"]?.intValue,
                                                    isCharacterLore: character?.linkedWorldBookIDs.contains(book.id) == true,
                                                    scansRecursively: book.raw["recursive_scanning"]?.boolValue ?? scanSettings.recursive))
            }
        }
        guard !catalogue.isEmpty else { return result }
        let scanRows = history.suffix(1000).map { message in
            guard scanSettings.includeNames, message.role != .system else { return "\u{0001}\(message.content)" }
            let defaultName = message.role == .user ? context.userName : context.characterName
            return "\u{0001}\(message.helperName?.nonEmpty ?? defaultName): \(message.content)"
        }
        let extensionScan = additionalScanText.filter { !$0.isEmpty }.joined(separator: "\n")
        var cachedScan: [Int: String] = [:]
        func scanText(depth: Int) -> String {
            if let text = cachedScan[depth] { return text }
            var text = scanRows.suffix(depth).joined(separator: "\n")
            if !extensionScan.isEmpty {
                if !text.isEmpty { text += "\n" }
                text += extensionScan
            }
            if cachedScan.count < 8 { cachedScan[depth] = text }
            return text
        }
        let vectorSettings = settings?.raw["extension_settings"]?["vectors"]
        let queryDepth = min(1000, max(1, vectorSettings?["query"]?.intValue ?? 2))
        let candidates = catalogue.enumerated().compactMap { index, candidate in
            candidate.mode == .vectorized
                ? WorldInfoVectorCandidate(index: index, content: context.expand(String(candidate.entry.content.prefix(8192)))) : nil
        }
        let recalled: Set<Int>
        if candidates.isEmpty {
            recalled = []
        } else {
            recalled = await NativeWorldInfoRetriever.shared.recall(
                candidates: candidates, query: vectorQuery(history: history, depth: queryDepth),
                maximumCount: min(100, max(0, vectorSettings?["max_entries"]?.intValue ?? 5)),
                threshold: min(1, max(0, vectorSettings?["score_threshold"]?.doubleValue ?? 0.25))
            )
        }
        func sourcePriority(_ candidate: WorldInfoCandidate) -> Int {
            switch scanSettings.insertionStrategy {
            case 1: candidate.isCharacterLore ? 0 : 1
            case 2: candidate.isCharacterLore ? 1 : 0
            default: 0
            }
        }
        let priority = catalogue.indices.sorted { lhs, rhs in
            let left = catalogue[lhs], right = catalogue[rhs]
            if (left.mode == .constant) != (right.mode == .constant) { return left.mode == .constant }
            if sourcePriority(left) != sourcePriority(right) { return sourcePriority(left) < sourcePriority(right) }
            if left.entry.order != right.entry.order { return left.entry.order > right.entry.order }
            return lhs < rhs
        }
        var activated: Set<Int> = []
        var evaluated: Set<Int> = []
        var occupiedGroups: Set<String> = []
        var remainingBudget = scanSettings.tokenLimit(contextSize: contextSize)
        var bookSpending: [UUID: Int] = [:]
        var recursionText = ""
        let matcher = WorldInfoKeyMatcher(settings: scanSettings)
        func scan(extraDepth: Int = 0, recursionLevel: Int? = nil) throws -> Bool {
            var eligible: [Int] = []
            var scores: [Int: Int] = [:]
            var recursiveScanByDepth: [Int: String] = [:]
            for index in priority where !evaluated.contains(index) {
                try Task.checkCancellation()
                let candidate = catalogue[index]
                let entry = candidate.entry
                if let recursionLevel {
                    guard candidate.scansRecursively, !entry.excludesRecursion,
                          entry.recursionDelay <= recursionLevel else { continue }
                } else if entry.recursionDelay > 0 { continue }
                let configuredDepth = min(scanRows.count, max(0, entry.scanDepth ?? candidate.scanDepth))
                let depth = entry.scanDepth == nil ? max(configuredDepth, extraDepth) : configuredDepth
                let base = scanText(depth: depth)
                let unconditional = candidate.mode == .constant || recalled.contains(index)
                let score: Int?
                if unconditional && (entry.inclusionGroups.isEmpty || !(entry.groupScoring ?? scanSettings.useGroupScoring)) {
                    score = nil
                } else {
                    let text: String
                    if recursionLevel == nil { text = base }
                    else if let cached = recursiveScanByDepth[depth] { text = cached }
                    else {
                        text = base + "\n" + recursionText
                        if recursiveScanByDepth.count < 8 { recursiveScanByDepth[depth] = text }
                    }
                    score = matchScore(entry, scanText: text, context: context, matcher: matcher)
                }
                guard unconditional || score != nil else { continue }
                evaluated.insert(index)
                guard !entry.useProbability || Int.random(in: 0..<100) < entry.probability else { continue }
                guard occupiedGroups.isDisjoint(with: entry.inclusionGroups) else { continue }
                scores[index] = score ?? 0
                eligible.append(index)
            }
            let grouped = Dictionary(grouping: eligible.flatMap { index in
                catalogue[index].entry.inclusionGroups.map { (group: $0, index: index) }
            }, by: \.group)
            var selected: [Int] = []
            var considered: Set<Int> = []
            for index in eligible where !considered.contains(index) {
                let groups = catalogue[index].entry.inclusionGroups
                guard occupiedGroups.isDisjoint(with: groups) else { continue }
                let competing = groups.flatMap { group in grouped[group, default: []].map(\.index) }
                let peers = competing.isEmpty ? [index] : Array(Set(competing)).sorted()
                let available = peers.filter { !considered.contains($0) && occupiedGroups.isDisjoint(with: catalogue[$0].entry.inclusionGroups) }
                considered.insert(index)
                guard let winner = groupWinner(available, catalogue: catalogue, scores: scores, defaultScoring: scanSettings.useGroupScoring) else { continue }
                let candidate = catalogue[winner]
                let entry = candidate.entry
                if !entry.ignoresBudget {
                    // No provider tokenizer is distributed. Count UTF-8 in
                    // units of four bytes to apply the imported budget locally.
                    let count = context.expand(entry.content).utf8.count
                    let cost = count / 4 + (count.isMultiple(of: 4) ? 0 : 1)
                    if let remainingBudget, cost > remainingBudget { continue }
                    if let limit = candidate.bookBudget, cost > max(0, limit) - bookSpending[candidate.bookID, default: 0] { continue }
                    remainingBudget = remainingBudget.map { $0 - cost }
                    bookSpending[candidate.bookID, default: 0] += cost
                }
                selected.append(winner)
                considered.insert(winner)
                occupiedGroups.formUnion(entry.inclusionGroups)
            }
            activated.formUnion(selected)
            for index in selected {
                let candidate = catalogue[index]
                if candidate.scansRecursively && !candidate.entry.preventsRecursion {
                    if !recursionText.isEmpty { recursionText += "\n" }
                    recursionText += context.expand(candidate.entry.content)
                }
            }
            return !selected.isEmpty
        }
        func scanRecursion(steps: inout Int) throws {
            guard !recursionText.isEmpty, catalogue.contains(where: \.scansRecursively) else { return }
            let levels = [0] + Set(catalogue.lazy.map { $0.entry.recursionDelay }.filter { $0 > 0 }).sorted()
            for level in levels {
                while scanSettings.maxRecursionSteps == 0 || steps < scanSettings.maxRecursionSteps {
                    steps += 1
                    guard try scan(recursionLevel: level) else { break }
                }
            }
        }
        _ = try scan()
        var steps = 1
        try scanRecursion(steps: &steps)
        let maximumDepth = min(scanRows.count, scanSettings.minActivationsDepthMax == 0 ? scanRows.count : scanSettings.minActivationsDepthMax)
        var expandedDepth = min(scanSettings.depth, maximumDepth)
        while activated.count < scanSettings.minActivations, expandedDepth < maximumDepth {
            expandedDepth += 1
            if try scan(extraDepth: expandedDepth) { try scanRecursion(steps: &steps) }
        }
        let ordered = activated.sorted { lhs, rhs in
            let left = catalogue[lhs].entry.order, right = catalogue[rhs].entry.order
            let leftSource = sourcePriority(catalogue[lhs]), rightSource = sourcePriority(catalogue[rhs])
            if leftSource != rightSource { return leftSource < rightSource }
            return left == right ? lhs < rhs : left < right
        }
        var selected: [(WorldBookEntry, String, String?)] = []
        for index in ordered {
            let candidate = catalogue[index]
            let entry = candidate.entry
            try Task.checkCancellation()
            let transformed = await transform?(entry.content, entry.insertionPosition == 4 ? entry.depth : nil) ?? entry.content
            let content = context.expand(transformed)
            guard !content.isEmpty else { continue }
            selected.append((entry, content, candidate.book))
        }
        let templateInputs = selected.map { PromptTemplateInput(text: $0.1, worldbook: $0.2) }
        let contents = try await renderer.render(templateInputs,
                                                                      variables: templateVariables, books: templateBooks.value(for: templateInputs),
                                                                      primaryWorldbook: character?.worldBookName, allowsTemplates: allowsTemplates)
        if let observer {
            observer(.array(zip(selected, contents).map { item, content in
                let (entry, expanded, book) = item
                return .object([
                    "id": .string(entry.id), "name": .string(entry.name), "book": book.map(JSONValue.string) ?? .null,
                    "position": .number(Double(entry.insertionPosition)), "order": .number(Double(entry.order)),
                    "depth": .number(Double(entry.depth)), "role": .string(entry.role.rawValue),
                    "original": .string(entry.content), "before_template": .string(expanded), "content": .string(content)
                ])
            }))
        }
        for (item, content) in zip(selected, contents) {
            let entry = item.0
            guard !content.isEmpty else { continue }
            switch entry.insertionPosition {
            case 0: result.before.append(content)
            case 1: result.after.append(content)
            case 4: result.injections.append(PromptInjection(message: APIChatMessage(role: entry.role, content: content), depth: max(0, entry.depth), order: 100, isExtension: true))
            case 5: result.exampleBefore.append(content)
            case 6: result.exampleAfter.append(content)
            case 7:
                if let name = entry.outletName { result.outlets[name, default: []].append(content) }
            default: break
            }
        }
        return result
    }

    private func groupWinner(_ contenders: [Int], catalogue: [WorldInfoCandidate], scores: [Int: Int], defaultScoring: Bool) -> Int? {
        guard contenders.count > 1 else { return contenders.first }
        var pool = contenders
        let scored = contenders.filter { catalogue[$0].entry.groupScoring ?? defaultScoring }
        if let highestScore = scored.map({ scores[$0, default: 0] }).max() {
            let rejected = Set(scored.filter { scores[$0, default: 0] < highestScore })
            pool.removeAll { rejected.contains($0) }
        }
        if let prioritized = pool.filter({ catalogue[$0].entry.groupOverride }).max(by: {
            catalogue[$0].entry.order < catalogue[$1].entry.order
        }) { return prioritized }
        let weight = pool.reduce(0) { $0 + catalogue[$1].entry.groupWeight }
        guard weight > 0 else { return pool.first }
        var roll = Int.random(in: 0..<weight)
        for index in pool {
            roll -= catalogue[index].entry.groupWeight
            if roll < 0 { return index }
        }
        return pool.last
    }

    private func vectorQuery(history: [ChatMessage], depth: Int) -> String {
        var parts: [String] = []
        var remaining = 8192
        for message in history.reversed() {
            guard parts.count < depth, remaining > 0 else { break }
            let part = String(message.content.suffix(remaining))
            parts.append(part)
            remaining -= part.count + 1
        }
        return parts.reversed().joined(separator: "\n")
    }

    private func matchScore(_ entry: WorldBookEntry, scanText: String, context: PromptContext, matcher: WorldInfoKeyMatcher) -> Int? {
        guard !entry.keys.isEmpty else { return nil }
        var text = scanText
        let extraFields: [(String, String, String)] = [
            ("matchPersonaDescription", "match_persona_description", "persona"),
            ("matchCharacterDescription", "match_character_description", "description"),
            ("matchCharacterPersonality", "match_character_personality", "personality"),
            ("matchScenario", "match_scenario", "scenario"),
            ("matchCharacterDepthPrompt", "match_character_depth_prompt", "chardepthprompt"),
            ("matchCreatorNotes", "match_creator_notes", "charcreatornotes"),
        ]
        for (flag, extensionFlag, key) in extraFields where entry.field(flag, alias: extensionFlag)?.boolValue == true {
            text += "\n" + context.expand(context.values[key] ?? "")
        }
        let primary = entry.keys.count { matcher.matches(context.expand($0), in: text, entry: entry) }
        guard primary > 0 else { return nil }
        guard entry.selective, !entry.secondaryKeys.isEmpty else { return primary }
        let secondary = entry.secondaryKeys.count { matcher.matches(context.expand($0), in: text, entry: entry) }
        switch entry.selectiveLogic {
        case 1: return secondary < entry.secondaryKeys.count ? primary : nil
        case 2: return secondary == 0 ? primary : nil
        case 3: return secondary == entry.secondaryKeys.count ? primary + secondary : nil
        default: return secondary > 0 ? primary + secondary : nil
        }
    }
}

/// Keys are passed as constructor arguments. This request-local realm has
/// no author scripts, bridge, network, or access to the app's storage.
nonisolated private final class WorldInfoKeyMatcher {
    nonisolated private struct Expression: Hashable {
        let pattern: String
        let flags: String
    }

    private let settings: WorldInfoScanSettings
    private lazy var realm = JSContext()
    private var compiled: [Expression: JSValue] = [:]
    private var invalid: Set<Expression> = []

    init(settings: WorldInfoScanSettings) { self.settings = settings }

    func matches(_ key: String, in text: String, entry: WorldBookEntry) -> Bool {
        let key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, !text.isEmpty else { return false }
        let caseSensitive = entry.caseSensitive ?? settings.caseSensitive
        let wholeWords = entry.matchWholeWords ?? settings.matchWholeWords
        let forceRegex = entry.raw["use_regex"]?.boolValue == true
        let expression: Expression?
        if key.hasPrefix("/"), let closing = key.dropFirst().lastIndex(of: "/") {
            expression = Expression(pattern: String(key[key.index(after: key.startIndex)..<closing]),
                                    flags: String(key[key.index(after: closing)...]))
        } else {
            expression = forceRegex ? Expression(pattern: key, flags: caseSensitive ? "" : "i") : nil
        }
        if let expression, let regex = regex(for: expression) {
            regex.setValue(0, forProperty: "lastIndex")
            return regex.invokeMethod("test", withArguments: [text])?.toBool() == true
        }
        guard !forceRegex else { return false }
        if wholeWords, key.rangeOfCharacter(from: .whitespacesAndNewlines) == nil {
            let escaped = NSRegularExpression.escapedPattern(for: key)
            let options: NSRegularExpression.Options = caseSensitive ? [] : [.caseInsensitive]
            guard let regex = try? NSRegularExpression(pattern: "(?:^|\\W)(\(escaped))(?:$|\\W)", options: options) else { return false }
            return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
        }
        return text.range(of: key, options: caseSensitive ? [] : [.caseInsensitive]) != nil
    }

    private func regex(for expression: Expression) -> JSValue? {
        if let value = compiled[expression] { return value }
        guard !invalid.contains(expression), let realm else { return nil }
        realm.exception = nil
        let value = realm.objectForKeyedSubscript("RegExp")?
            .construct(withArguments: [expression.pattern, expression.flags])
        guard let value, !value.isUndefined, realm.exception == nil else {
            invalid.insert(expression)
            realm.exception = nil
            return nil
        }
        compiled[expression] = value
        return value
    }
}
