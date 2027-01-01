import SwiftUI

/// Floating translucent status capsule shown on lyrics screens while lyrics or translations
/// are being fetched (e.g. NetEase / AMLL / Cascade / Apple on-device Translation).
@available(iOS 15.0, *)
struct BilingualStatusPillView: View {
    @ObservedObject private var uiState = BilingualLyricsCoordinator.shared.uiState
    var compact: Bool = false

    var body: some View {
        Group {
            if uiState.status != .idle {
                HStack(spacing: compact ? 6 : 8) {
                    statusLeadingIcon
                    Text(uiState.status.displayText)
                        .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                        .foregroundColor(.white.opacity(0.95))
                        .lineLimit(1)
                }
                .padding(.horizontal, compact ? 10 : 13)
                .padding(.vertical, compact ? 5 : 7)
                .background(
                    Capsule()
                        .fill(Color.black.opacity(0.68))
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                        )
                )
                .shadow(color: Color.black.opacity(0.28), radius: 8, x: 0, y: 2)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: 0.22), value: uiState.status)
        .allowsHitTesting(false)
    }

    @ViewBuilder
    private var statusLeadingIcon: some View {
        switch uiState.status {
        case .fetchingLyrics, .fetchingTranslation, .appleTranslating:
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .scaleEffect(compact ? 0.65 : 0.76)
                .frame(width: compact ? 13 : 15, height: compact ? 13 : 15)
        case .ready:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: compact ? 12 : 13.5, weight: .semibold))
                .foregroundColor(Color(red: 0.11, green: 0.73, blue: 0.33))
        case .unavailable:
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.system(size: compact ? 12 : 13.5, weight: .semibold))
                .foregroundColor(.orange)
        case .idle:
            EmptyView()
        }
    }
}
