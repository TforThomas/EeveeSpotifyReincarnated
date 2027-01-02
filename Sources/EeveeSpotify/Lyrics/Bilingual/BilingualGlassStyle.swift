import SwiftUI
import UIKit

/// Shared Liquid Glass styling helpers for bilingual playback UI surfaces (status pill, control sheet).
/// Automatically matches EeveeSpotify's Liquid Glass setting on iOS 26+ and adapts cleanly when
/// Liquid Glass is disabled or on iOS 15–25.
enum BilingualGlassStyle {
    /// Follows EeveeSpotify's master Liquid Glass switch (read at launch, matching `KaraokeGlass`).
    static var isEnabled: Bool {
        guard #available(iOS 26.0, *) else { return false }
        return LiquidGlass.launchOptions.enabled
    }

    /// Liquid Glass enabled specifically for lyrics surfaces.
    static var isLyricsGlassEnabled: Bool {
        guard #available(iOS 26.0, *) else { return false }
        let options = LiquidGlass.launchOptions
        return options.enabled && options.lyricsView != false
    }
}

/// Real `UIGlassEffect` capsule or rounded card for SwiftUI controls, matching `KaraokeGlassCapsule`
/// and `GlassKit` panes so colors and translucency stay 100% consistent with EeveeSpotify.
@available(iOS 15.0, *)
struct BilingualGlassSurface: UIViewRepresentable {
    var cornerRadius: CGFloat = 14
    var isCapsule: Bool = false
    var tint: UIColor? = nil

    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: nil)
        view.overrideUserInterfaceStyle = .dark
        view.isUserInteractionEnabled = false
        apply(to: view)
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: UIVisualEffectView) {
        view.overrideUserInterfaceStyle = .dark
        if #available(iOS 26.0, *), BilingualGlassStyle.isEnabled {
            let effect = UIGlassEffect(style: .regular)
            effect.tintColor = tint
            view.effect = effect
            view.cornerConfiguration = isCapsule
                ? .capsule()
                : .uniformCorners(radius: .fixed(cornerRadius))
        } else {
            view.effect = UIBlurEffect(style: .systemChromeMaterialDark)
            view.clipsToBounds = true
            view.layer.cornerRadius = isCapsule ? 999 : cornerRadius
        }
    }
}

/// Full-sheet Liquid Glass backdrop matching Spotify's glass bottom sheets (e.g. Queue sheet).
@available(iOS 15.0, *)
struct BilingualGlassSheetBackdrop: UIViewRepresentable {
    func makeUIView(context: Context) -> UIVisualEffectView {
        let view = UIVisualEffectView(effect: nil)
        view.overrideUserInterfaceStyle = .dark
        view.isUserInteractionEnabled = false
        apply(to: view)
        return view
    }

    func updateUIView(_ view: UIVisualEffectView, context: Context) {
        apply(to: view)
    }

    private func apply(to view: UIVisualEffectView) {
        view.overrideUserInterfaceStyle = .dark
        if #available(iOS 26.0, *), BilingualGlassStyle.isEnabled {
            let effect = UIGlassEffect(style: .regular)
            effect.tintColor = AlbumColor.current?.withAlphaComponent(0.18)
                ?? UIColor(white: 0.14, alpha: 0.30)
            view.effect = effect
        } else {
            view.effect = UIBlurEffect(style: .systemMaterialDark)
        }
    }
}

extension View {
    /// Makes a SwiftUI `.sheet` container transparent on iOS 16.4+ when Liquid Glass is enabled so
    /// the real `UIGlassEffect` backdrop picks up the artwork/player behind it.
    @ViewBuilder
    func bilingualGlassSheetPresentation(compact: Bool) -> some View {
        if #available(iOS 16.4, *) {
            if BilingualGlassStyle.isEnabled {
                self
                    .presentationBackground(.clear)
                    .presentationDetents(compact ? [.height(235), .medium] : [.medium, .large])
                    .presentationDragIndicator(.visible)
            } else {
                self
                    .presentationDetents(compact ? [.height(235), .medium] : [.medium, .large])
                    .presentationDragIndicator(.visible)
            }
        } else if #available(iOS 16.0, *) {
            self
                .presentationDetents(compact ? [.height(235), .medium] : [.medium, .large])
                .presentationDragIndicator(.visible)
        } else {
            self
        }
    }
}
