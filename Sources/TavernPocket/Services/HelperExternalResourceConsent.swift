import UIKit

/// A confirmation turns on the one effective network switch. The decision bit
/// only suppresses unsolicited prompts after a refusal or a manual revocation.
@MainActor final class HelperExternalResourceConsent {
    static let shared = HelperExternalResourceConsent()
    private final class Request {
        let documentID: String
        weak var store: AppStore?
        weak var view: UIView?
        let url: URL?
        let explicit: Bool
        let allowsTransparentView: Bool
        let resumesAfterDenial: Bool
        let isCurrent: @MainActor () -> Bool
        let reload: @MainActor () -> Void
        init(documentID: String, store: AppStore, view: UIView, url: URL?, explicit: Bool = false,
             allowsTransparentView: Bool = false,
             resumesAfterDenial: Bool, isCurrent: @escaping @MainActor () -> Bool,
             reload: @escaping @MainActor () -> Void) {
            self.documentID = documentID; self.store = store; self.view = view; self.url = url
            self.explicit = explicit; self.resumesAfterDenial = resumesAfterDenial
            self.allowsTransparentView = allowsTransparentView
            self.isCurrent = isCurrent; self.reload = reload
        }
    }
    private var requests: [Request] = []
    private weak var activeAlert: UIAlertController?
    private var activeDocumentID: String?
    private var presentationRetry: Task<Void, Never>?
    private var retries = 0
    private var failedAttempts: [ObjectIdentifier: UUID] = [:]

    func shouldRequestInitialAccess(store: AppStore) -> Bool {
        AppEdition.allowsExternalResources && !store.isRecovering && !store.runtimeConfiguration.allowExternalResources
            && !store.runtimeConfiguration.hasExternalResourceDecision
            && failedAttempts[ObjectIdentifier(store)] != store.recoveryRevision
    }

    /// Waiting for an explicit permission decision is not a script load failure.
    /// This read never enqueues a prompt or changes the effective resource switch.
    func hasPendingAccessRequest(store: AppStore) -> Bool {
        requests.contains { $0.store === store && $0.isCurrent() }
    }

    func request(documentID: String, store: AppStore, from view: UIView, url: URL, resourceType: String,
                 allowsTransparentView: Bool = false,
                 isCurrent: @escaping @MainActor () -> Bool, reload: @escaping @MainActor () -> Void) {
        guard Self.isRemote(url), shouldRequestInitialAccess(store: store) else { return }
        enqueue(.init(documentID: documentID, store: store, view: view, url: url,
                      allowsTransparentView: allowsTransparentView,
                      resumesAfterDenial: false, isCurrent: isCurrent, reload: reload))
    }

    func requestInitialAccess(documentID: String, store: AppStore, from view: UIView,
                              allowsTransparentView: Bool,
                              isCurrent: @escaping @MainActor () -> Bool, reload: @escaping @MainActor () -> Void) {
        guard shouldRequestInitialAccess(store: store) else { reload(); return }
        enqueue(.init(documentID: documentID, store: store, view: view, url: nil,
                      allowsTransparentView: allowsTransparentView,
                      resumesAfterDenial: true, isCurrent: isCurrent, reload: reload))
    }

    /// An explicit tap may ask again even after an earlier refusal. No switch
    /// changes until this confirmation and the atomic settings save succeed.
    func requestEnabling(store: AppStore, url: URL? = nil) {
        guard AppEdition.allowsExternalResources, !store.isRecovering, !store.runtimeConfiguration.allowExternalResources,
              !requests.contains(where: { $0.store === store && $0.explicit }),
              let scene = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
              let window = scene.windows.first(where: \.isKeyWindow),
              let view = window.rootViewController?.view else { return }
        failedAttempts[ObjectIdentifier(store)] = nil
        let revision = store.recoveryRevision
        enqueue(.init(documentID: UUID().uuidString, store: store, view: view, url: url, explicit: true,
                      resumesAfterDenial: false,
                      isCurrent: { [weak store] in store?.recoveryRevision == revision && store?.isRecovering == false }, reload: {}))
    }

    private func enqueue(_ request: Request) {
        guard request.isCurrent(), request.store != nil else { return }
        if !requests.contains(where: { $0.documentID == request.documentID }) {
            requests.append(request); retries = 30
        }
        resume()
    }

    func cancel(documentID: String) {
        requests.removeAll { $0.documentID == documentID }
        if activeDocumentID == documentID { dismissActive(animated: false) }
        resume()
    }

    /// Call only after a committed change to the switch/decision, not for
    /// unrelated runtime settings while a confirmation is still presented.
    func configurationDidChange(store: AppStore) {
        if store.runtimeConfiguration.allowExternalResources { failedAttempts[ObjectIdentifier(store)] = nil }
        completeRequests(store: store, allowed: store.runtimeConfiguration.allowExternalResources)
        resume()
    }

    private func completeRequests(store: AppStore, allowed: Bool) {
        let completed = requests.filter { $0.store === store }
        requests.removeAll { $0.store === store }
        if completed.contains(where: { $0.documentID == activeDocumentID }) { dismissActive(animated: true) }
        for request in completed where request.isCurrent() && (allowed || request.resumesAfterDenial) { request.reload() }
    }

    private func dismissActive(animated: Bool) {
        activeDocumentID = nil
        let alert = activeAlert; activeAlert = nil
        alert?.dismiss(animated: animated) { [weak self] in self?.resume() }
    }

    func resume() {
        requests.removeAll { !$0.isCurrent() || $0.store == nil || $0.view == nil }
        if let activeDocumentID, !requests.contains(where: { $0.documentID == activeDocumentID }) {
            dismissActive(animated: false)
        }
        let settled = requests.compactMap(\.store).filter { $0.runtimeConfiguration.allowExternalResources }
        for store in settled { completeRequests(store: store, allowed: true) }
        guard activeDocumentID == nil else { return }
        guard let request = requests.first(where: { request in
            guard let view = request.view, let window = view.window else { return false }
            var ancestor: UIView? = view
            while let current = ancestor {
                if current.isHidden || (!request.allowsTransparentView && current.alpha <= 0.01) { return false }
                ancestor = current.superview
            }
            return !window.isHidden && !view.isHidden && view.bounds.width > 1 && view.bounds.height > 1
                && view.convert(view.bounds, to: window).intersects(window.bounds)
        }), let view = request.view, var presenter = view.window?.rootViewController else {
            if !requests.isEmpty { retryPresentation() }
            return
        }
        while let next = presenter.presentedViewController { presenter = next }
        guard !presenter.isBeingDismissed, !presenter.isBeingPresented,
              !(presenter is UIAlertController), !(presenter is UIActivityViewController) else { retryPresentation(); return }
        presentationRetry?.cancel(); presentationRetry = nil
        let alert = UIAlertController(title: String(localized: "开启加载外部资源？"),
            message: String(localized: "开启后，聊天和脚本可以加载外部网页、脚本、图片及其他网络资源，并可能向对应网站发送请求。你可以随时在设置中关闭。"), preferredStyle: .alert)
        activeDocumentID = request.documentID; activeAlert = alert
        alert.addAction(.init(title: String(localized: "取消"), style: .cancel) { [weak self] _ in self?.resolve(request, allowed: false) })
        alert.addAction(.init(title: String(localized: "开启"), style: .default) { [weak self] _ in self?.resolve(request, allowed: true) })
        presenter.present(alert, animated: true)
    }

    private func resolve(_ request: Request, allowed: Bool) {
        guard activeDocumentID == request.documentID else { return }
        guard request.isCurrent(), let store = request.store else { cancel(documentID: request.documentID); return }
        var settings = store.runtimeConfiguration
        settings.allowExternalResources = allowed
        settings.hasExternalResourceDecision = true
        if !store.setRuntimeConfiguration(settings, externalResourceAccessConfirmed: true) {
            // Keep networking off after a failed save without repeatedly asking
            // during this document's local-only fallback. An explicit tap retries.
            failedAttempts[ObjectIdentifier(store)] = store.recoveryRevision
            completeRequests(store: store, allowed: false)
        } else { completeRequests(store: store, allowed: allowed) }
        resume()
    }

    private func retryPresentation() {
        guard presentationRetry == nil, retries > 0 else { return }
        retries -= 1
        presentationRetry = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(200)) } catch { return }
            guard let self else { return }
            self.presentationRetry = nil; self.resume()
        }
    }

    nonisolated static func isRemote(_ url: URL) -> Bool {
        ["http", "https", "ws", "wss"].contains(url.scheme?.lowercased() ?? "")
            && url.host != nil && url.host?.lowercased() != "tavern-pocket.invalid"
    }
}
