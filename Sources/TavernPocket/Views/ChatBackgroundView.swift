import SwiftUI

/// The blur is rasterized once per image/blur setting; streaming updates never
/// decode or blur the photograph again. A missing local asset falls back safely.
struct ChatBackgroundView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.scenePhase) private var scenePhase
    @State private var image: UIImage?

    var body: some View {
        let settings = store.state.chatBackground
        GeometryReader { geometry in
            ZStack {
                store.chatAppearance.backgroundColor?.color ?? Color(.systemGroupedBackground)
                if let image {
                    Image(uiImage: image)
                        .resizable().scaledToFill()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .clipped()
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: LoadIdentity(settings: settings, scenePhase: scenePhase)) {
            guard scenePhase == .active else { return }
            image = nil
            guard let settings else { return }
            do {
                let data = try await ChatBackgroundStore.shared.imageData(id: settings.imageID, blur: settings.resolvedBlur)
                try Task.checkCancellation()
                image = UIImage(data: data)
            } catch { /* Stored preferences remain intact if an asset is unavailable. */ }
        }
    }

    private struct LoadIdentity: Equatable {
        let settings: ChatBackgroundSettings?
        let scenePhase: ScenePhase
    }
}
