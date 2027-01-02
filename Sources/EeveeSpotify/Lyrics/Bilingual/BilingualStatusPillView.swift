import SwiftUI

/// Floating status capsule shown ONLY while the currently playing track is loading lyrics or translating.
/// - Matches EeveeSpotify's Liquid Glass material and translucency when Liquid Glass is enabled.
/// - Supports collapsing to the left or right screen edge (tap or horizontal swipe) and dismissing
///   so it never blocks reading lyrics.
@available(iOS 15.0, *)
struct BilingualStatusPillView: View {
    enum CollapsedEdge {
        case left
        case right
    }

    @ObservedObject private var uiState = BilingualLyricsCoordinator.shared.uiState
    var compact: Bool = false
    var interactive: Bool = true

    @State private var collapsedEdge: CollapsedEdge? = nil
    @State private var dismissedEpoch: UInt64? = nil
    @State private var dragOffsetX: CGFloat = 0

    private var shouldDisplay: Bool {
        guard uiState.status != .idle else { return false }
        if let dismissedEpoch, dismissedEpoch == uiState.statusEpoch {
            return false
        }
        return true
    }

    var body: some View {
        Group {
            if shouldDisplay {
                if interactive, let edge = collapsedEdge {
                    collapsedView(edge: edge)
                } else {
                    expandedView
                }
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: uiState.status)
        .animation(.spring(response: 0.32, dampingFraction: 0.82), value: collapsedEdge)
        .onChange(of: uiState.statusEpoch) { _ in
            // Fresh loading cycle: un-dismiss cleanly while preserving user's preferred edge if collapsed.
            dismissedEpoch = nil
        }
        .onChange(of: uiState.status) { newStatus in
            if newStatus == .idle {
                collapsedEdge = nil
                dragOffsetX = 0
            }
        }
    }

    // MARK: - Expanded Pill

    private var expandedView: some View {
        let content = HStack(spacing: compact ? 6 : 8) {
            statusLeadingIcon

            Text(uiState.status.displayText)
                .font(.system(size: compact ? 11.5 : 12.5, weight: .semibold))
                .foregroundColor(.white.opacity(0.94))
                .lineLimit(1)

            if interactive && !compact {
                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                        collapsedEdge = .right
                    }
                } label: {
                    Image(systemName: "chevron.right.2")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.68))
                        .padding(4)
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        dismissedEpoch = uiState.statusEpoch
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundColor(.white.opacity(0.68))
                        .padding(4)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.leading, compact ? 10 : 13)
        .padding(.trailing, interactive && !compact ? 8 : (compact ? 10 : 13))
        .padding(.vertical, compact ? 5 : 7)
        .background(pillBackground)
        .offset(x: dragOffsetX)
        .transition(.move(edge: .top).combined(with: .opacity))

        return Group {
            if interactive && !compact {
                content
                    .contentShape(Capsule())
                    .onTapGesture {
                        withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                            collapsedEdge = .right
                        }
                    }
                    .gesture(
                        DragGesture(minimumDistance: 12)
                            .onChanged { value in
                                dragOffsetX = value.translation.width * 0.65
                            }
                            .onEnded { value in
                                let dx = value.translation.width
                                withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                                    dragOffsetX = 0
                                    if dx < -36 {
                                        collapsedEdge = .left
                                    } else if dx > 36 {
                                        collapsedEdge = .right
                                    }
                                }
                            }
                    )
            } else {
                content
                    .allowsHitTesting(false)
            }
        }
    }

    // MARK: - Collapsed Side-Edge Pill

    private func collapsedView(edge: CollapsedEdge) -> some View {
        HStack(spacing: 0) {
            if edge == .right {
                Spacer(minLength: 0)
            }

            Button {
                withAnimation(.spring(response: 0.30, dampingFraction: 0.82)) {
                    collapsedEdge = nil
                }
            } label: {
                HStack(spacing: 5) {
                    if edge == .right {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white.opacity(0.72))
                    }
                    statusLeadingIcon
                    if edge == .left {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundColor(.white.opacity(0.72))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 7)
                .background(pillBackground)
            }
            .buttonStyle(.plain)
            .padding(edge == .left ? .leading : .trailing, 10)

            if edge == .left {
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity)
        .transition(.opacity.combined(with: .scale(scale: 0.9)))
    }

    // MARK: - Background & Leading Icon

    @ViewBuilder
    private var pillBackground: some View {
        if BilingualGlassStyle.isLyricsGlassEnabled {
            KaraokeGlassCapsule()
        } else if BilingualGlassStyle.isEnabled {
            BilingualGlassSurface(isCapsule: true)
        } else {
            Capsule()
                .fill(Color.white.opacity(0.14))
                .background(
                    Capsule().fill(.ultraThinMaterial)
                )
                .overlay(
                    Capsule()
                        .strokeBorder(Color.white.opacity(0.16), lineWidth: 0.75)
                )
        }
    }

    @ViewBuilder
    private var statusLeadingIcon: some View {
        switch uiState.status {
        case .fetchingLyrics, .fetchingTranslation, .appleTranslating:
            ProgressView()
                .progressViewStyle(CircularProgressViewStyle(tint: .white))
                .scaleEffect(compact ? 0.64 : 0.74)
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
