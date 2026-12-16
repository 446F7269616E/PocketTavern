import SwiftUI

/// Compact enough for a list section, with intrinsic size at accessibility sizes.
struct LibraryEmptyStateView: View {
    let title: String
    let systemImage: String
    var description: String? = nil
    @ScaledMetric(relativeTo: .largeTitle) private var iconSize: CGFloat = 40
    @Environment(\.colorSchemeContrast) private var contrast

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: systemImage)
                .font(.system(size: iconSize, weight: .regular))
                .foregroundStyle(Color.secondary)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold)).foregroundStyle(Color.primary)
            if let description {
                Text(description).font(.subheadline).foregroundStyle(Color.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 320)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal, 16)
        .background(Color(uiColor: .secondarySystemGroupedBackground).opacity(contrast == .increased ? 1 : 0.88), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .strokeBorder(Color(uiColor: .separator).opacity(contrast == .increased ? 0.8 : 0.4), lineWidth: contrast == .increased ? 1.5 : 0.75)
        }
    }
}
