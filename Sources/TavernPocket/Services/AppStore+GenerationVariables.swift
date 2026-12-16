import Foundation

extension AppStore {
    var allPendingGenerationVariables: [HelperGenerationVariables] {
        state.pendingHelperGenerationVariables.values.sorted {
            if $0.conversationID != $1.conversationID { return $0.conversationID.uuidString < $1.conversationID.uuidString }
            return $0.operationID.uuidString < $1.operationID.uuidString
        }
    }

    func pendingGenerationVariables(conversationID: UUID) -> HelperGenerationVariables? {
        state.pendingHelperGenerationVariables[conversationID.uuidString]
    }

    func setPendingGenerationVariables(_ value: HelperGenerationVariables) {
        state.pendingHelperGenerationVariables[value.conversationID.uuidString] = value
    }

    func clearPendingGenerationVariables(conversationID: UUID, operationID: UUID? = nil) {
        guard let pending = pendingGenerationVariables(conversationID: conversationID),
              operationID == nil || pending.operationID == operationID else { return }
        state.pendingHelperGenerationVariables[conversationID.uuidString] = nil
    }
}
