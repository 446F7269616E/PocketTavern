import Foundation

/// A response variant owns its message variables as well as its visible output.
nonisolated struct ChatMessageVariant: Identifiable, Codable, Equatable, Sendable {
    var id: UUID
    var content: String
    var reasoning: String?
    var generationState: MessageGenerationState?
    var createdAt: Date
    var helperData: [String: JSONValue]?
    var helperExtra: [String: JSONValue]?
    var helperHidden: Bool?
    var generationError: String?
    var modelName: String?

    init(id: UUID, content: String, reasoning: String?, generationState: MessageGenerationState?,
         createdAt: Date, helperData: [String: JSONValue]?, helperExtra: [String: JSONValue]?,
         helperHidden: Bool?, generationError: String? = nil, modelName: String? = nil) {
        self.id = id
        self.content = content
        self.reasoning = reasoning
        self.generationState = generationState
        self.createdAt = createdAt
        self.helperData = helperData
        self.helperExtra = helperExtra
        self.helperHidden = helperHidden
        self.generationError = generationError
        self.modelName = modelName
    }

    init(message: ChatMessage, identity: UUID) {
        self.init(id: identity, content: message.content, reasoning: message.reasoning,
                  generationState: message.generationState, createdAt: message.createdAt,
                  helperData: message.helperData, helperExtra: message.helperExtra,
                  helperHidden: message.helperHidden, generationError: message.generationError,
                  modelName: message.modelName)
    }

    var transportExtra: JSONValue {
        var fields = helperExtra ?? [:]
        if let reasoning { fields["reasoning"] = .string(reasoning) }
        return .object(fields)
    }
}

extension ChatMessage {
    nonisolated var variantIndex: Int {
        guard let variants, !variants.isEmpty else { return 0 }
        return min(max(selectedVariantIndex ?? 0, 0), variants.count - 1)
    }

    var variantCount: Int { max(1, variants?.count ?? 0) }
    nonisolated var activeVariantID: UUID {
        guard let variants, !variants.isEmpty else { return id }
        return variants[variantIndex].id
    }

    var synchronizedVariants: [ChatMessageVariant] {
        var pages = variants ?? []
        if pages.isEmpty { return [.init(message: self, identity: id)] }
        pages[variantIndex] = .init(message: self, identity: pages[variantIndex].id)
        return pages
    }

    mutating func captureActiveVariant() {
        let index = variantIndex
        variants = synchronizedVariants
        selectedVariantIndex = index
    }

    mutating func selectVariant(at index: Int) {
        guard index >= 0, index < variantCount else { return }
        captureActiveVariant()
        guard let value = variants?[index] else { return }
        selectedVariantIndex = index
        apply(value)
    }

    mutating func appendVariant(_ message: ChatMessage) {
        captureActiveVariant()
        let value = ChatMessageVariant(message: message, identity: message.id)
        variants?.append(value)
        selectedVariantIndex = (variants?.count ?? 1) - 1
        apply(value)
    }

    mutating func installVariantPages(_ pages: [ChatMessageVariant], selecting index: Int) {
        guard pages.indices.contains(index) else { return }
        variants = pages
        selectedVariantIndex = index
        apply(pages[index])
    }

    private mutating func apply(_ value: ChatMessageVariant) {
        content = value.content
        reasoning = value.reasoning
        generationState = value.generationState
        createdAt = value.createdAt
        helperData = value.helperData
        helperExtra = value.helperExtra
        helperHidden = value.helperHidden
        generationError = value.generationError
        modelName = value.modelName
    }
}
