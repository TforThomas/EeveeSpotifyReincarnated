import Orion
import SwiftUI
import UIKit

// MARK: - Hook Groups

struct BilingualLanguagePickerHookGroup: HookGroup {}
struct BilingualNativeFullscreenHookGroup: HookGroup {}
struct BilingualSingalongFullscreenHookGroup: HookGroup {}
struct KaraokeFullscreenRedirectHookGroup: HookGroup {}
struct KaraokeSingalongRedirectHookGroup: HookGroup {}

// MARK: - 1. Redirect Native Full-Screen Lyrics to Custom Karaoke View When Enabled

private var karaokeRedirectPendingKey: UInt8 = 0

@available(iOS 15.0, *)
private enum KaraokeFullscreenRedirect {
    static var shouldRedirect: Bool {
        UserDefaults.karaokeOptions.enabled
            && UserDefaults.customLyricsViewSourceAllowed
            && !KaraokeOverlayPresenter.isPresented
            && KaraokeOverlayPresenter.isAvailableForCurrentTrack()
    }

    static func prepareIfNeeded(for controller: UIViewController) {
        guard shouldRedirect else { return }
        objc_setAssociatedObject(controller, &karaokeRedirectPendingKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        controller.view.alpha = 0
        if let root = rootContainer(of: controller), root.presentingViewController != nil {
            root.view.alpha = 0
        }
    }

    static func executeIfPending(for controller: UIViewController) {
        guard objc_getAssociatedObject(controller, &karaokeRedirectPendingKey) as? Bool == true else { return }
        objc_setAssociatedObject(controller, &karaokeRedirectPendingKey, false, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        guard shouldRedirect else {
            restoreVisibility(of: controller)
            return
        }

        let root = rootContainer(of: controller) ?? controller
        if let presenting = root.presentingViewController {
            presenting.dismiss(animated: false) {
                KaraokeOverlayPresenter.present()
            }
            writeDebugLog("[Karaoke] Redirected native fullscreen lyrics presentation to custom KaraokeLyricsView")
            return
        }
        if let nav = controller.navigationController, nav.viewControllers.count > 1 {
            nav.popViewController(animated: false)
            DispatchQueue.main.async {
                KaraokeOverlayPresenter.present()
            }
            writeDebugLog("[Karaoke] Redirected native fullscreen lyrics push to custom KaraokeLyricsView")
            return
        }

        restoreVisibility(of: controller)
    }

    private static func rootContainer(of controller: UIViewController) -> UIViewController? {
        var current = controller
        while let parent = current.parent {
            current = parent
        }
        return current
    }

    private static func restoreVisibility(of controller: UIViewController) {
        controller.view.alpha = 1
        rootContainer(of: controller)?.view.alpha = 1
    }
}

class KaraokeFullscreenElementRedirectHook: ClassHook<UIViewController> {
    typealias Group = KaraokeFullscreenRedirectHookGroup
    static let targetName = "_TtC32Lyrics_FullscreenElementPageImpl31FullscreenElementViewController"

    func viewWillAppear(_ animated: Bool) {
        orig.viewWillAppear(animated)
        guard #available(iOS 15.0, *) else { return }
        KaraokeFullscreenRedirect.prepareIfNeeded(for: target)
    }

    func viewDidAppear(_ animated: Bool) {
        orig.viewDidAppear(animated)
        guard #available(iOS 15.0, *) else { return }
        KaraokeFullscreenRedirect.executeIfPending(for: target)
    }
}

class KaraokeSingalongElementRedirectHook: ClassHook<UIViewController> {
    typealias Group = KaraokeSingalongRedirectHookGroup
    static let targetName = "_TtC34Lyrics_FullscreenSingalongPageImpl31FullscreenElementViewController"

    func viewWillAppear(_ animated: Bool) {
        orig.viewWillAppear(animated)
        guard #available(iOS 15.0, *) else { return }
        KaraokeFullscreenRedirect.prepareIfNeeded(for: target)
    }

    func viewDidAppear(_ animated: Bool) {
        orig.viewDidAppear(animated)
        guard #available(iOS 15.0, *) else { return }
        KaraokeFullscreenRedirect.executeIfPending(for: target)
    }
}

// MARK: - 2. Hook Spotify's Native "Translate Lyrics" Bottom Sheet

private var bilingualPickerInstalledKey: UInt8 = 0
private var bilingualPickerHostingKey: UInt8 = 0

class BilingualTranslationLanguagePickerHook: ClassHook<UIViewController> {
    typealias Group = BilingualLanguagePickerHookGroup
    static let targetName = "_TtC29Lyrics_LanguagePickerPageImpl39TranslationLanguagePickerViewController"

    func viewDidLoad() {
        orig.viewDidLoad()
        guard #available(iOS 15.0, *) else { return }
        BilingualLanguagePickerReplacement.install(in: target)
    }

    func viewWillAppear(_ animated: Bool) {
        orig.viewWillAppear(animated)
        guard #available(iOS 15.0, *) else { return }
        BilingualLanguagePickerReplacement.install(in: target)
        BilingualLanguagePickerReplacement.refreshLayout(in: target)
    }

    func viewDidLayoutSubviews() {
        orig.viewDidLayoutSubviews()
        guard #available(iOS 15.0, *) else { return }
        BilingualLanguagePickerReplacement.hideSpotifySubviews(in: target)
    }
}

@available(iOS 15.0, *)
private enum BilingualLanguagePickerReplacement {
    private static var preferredSheetHeight: CGFloat {
        let isCompact = UserDefaults.bilingualLyricsOptions.playbackSheetStyle == .compact
        let screenHeight = UIScreen.main.bounds.height
        return isCompact ? min(screenHeight * 0.34, 260) : min(screenHeight * 0.72, 560)
    }

    static func install(in controller: UIViewController) {
        if objc_getAssociatedObject(controller, &bilingualPickerInstalledKey) as? Bool == true {
            hideSpotifySubviews(in: controller)
            return
        }
        objc_setAssociatedObject(controller, &bilingualPickerInstalledKey, true, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        let isGlass = BilingualGlassStyle.isEnabled
        let surfaceBg: UIColor = isGlass ? .clear : UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1)

        let rootView = BilingualControlSheetView { [weak controller] in
            controller?.dismiss(animated: true)
        }
        let hosting = UIHostingController(rootView: rootView)
        hosting.overrideUserInterfaceStyle = .dark
        hosting.view.backgroundColor = surfaceBg
        hosting.view.translatesAutoresizingMaskIntoConstraints = false

        controller.overrideUserInterfaceStyle = .dark
        controller.view.backgroundColor = surfaceBg
        controller.addChild(hosting)
        controller.view.addSubview(hosting.view)

        let targetHeight = preferredSheetHeight
        let minHeightConstraint = hosting.view.heightAnchor.constraint(greaterThanOrEqualToConstant: min(targetHeight, 480))
        minHeightConstraint.priority = .defaultHigh

        NSLayoutConstraint.activate([
            hosting.view.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            hosting.view.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
            hosting.view.topAnchor.constraint(equalTo: controller.view.topAnchor),
            hosting.view.bottomAnchor.constraint(equalTo: controller.view.bottomAnchor),
            minHeightConstraint
        ])
        hosting.didMove(toParent: controller)

        objc_setAssociatedObject(controller, &bilingualPickerHostingKey, hosting, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)

        controller.preferredContentSize = CGSize(width: UIScreen.main.bounds.width, height: targetHeight)
        if let sheet = controller.sheetPresentationController {
            let isCompact = UserDefaults.bilingualLyricsOptions.playbackSheetStyle == .compact
            sheet.detents = isCompact ? [.medium()] : [.medium(), .large()]
            sheet.selectedDetentIdentifier = isCompact ? .medium : .large
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        }

        hideSpotifySubviews(in: controller)
        writeDebugLog("[Bilingual] Replaced native TranslationLanguagePickerViewController with BilingualControlSheetView (glass=\(isGlass))")
    }

    static func refreshLayout(in controller: UIViewController) {
        let targetHeight = preferredSheetHeight
        controller.preferredContentSize = CGSize(width: UIScreen.main.bounds.width, height: targetHeight)
        if BilingualGlassStyle.isEnabled {
            controller.view.backgroundColor = .clear
            var ancestor = controller.view.superview
            var depth = 0
            while let view = ancestor, depth < 3, !(view is UIWindow) {
                if !NSStringFromClass(type(of: view)).contains("Dimming") {
                    view.backgroundColor = .clear
                }
                ancestor = view.superview
                depth += 1
            }
        }
        hideSpotifySubviews(in: controller)
    }

    static func hideSpotifySubviews(in controller: UIViewController) {
        guard let hosting = objc_getAssociatedObject(controller, &bilingualPickerHostingKey) as? UIViewController else {
            return
        }
        for subview in controller.view.subviews where subview !== hosting.view {
            if !subview.isHidden {
                subview.isHidden = true
            }
            subview.isUserInteractionEnabled = false
        }
        if controller.view.subviews.last !== hosting.view {
            controller.view.bringSubviewToFront(hosting.view)
        }
    }
}

/// Presents `BilingualControlSheetView` directly from non-SwiftUI surfaces (such as the mini lyrics
/// card's `文A` translate button on the Now Playing screen).
@available(iOS 15.0, *)
enum BilingualControlSheetPresenter {
    private static weak var presentedSheet: UIViewController?

    static func present(trackId: String? = nil) {
        if let existing = presentedSheet, existing.presentingViewController != nil, !existing.isBeingDismissed {
            return
        }
        guard let host = topViewController() else {
            writeDebugLog("[Bilingual] BilingualControlSheetPresenter skipped: no top view controller")
            return
        }

        let isCompact = UserDefaults.bilingualLyricsOptions.playbackSheetStyle == .compact
        let isGlass = BilingualGlassStyle.isEnabled

        let rootView = BilingualControlSheetView(trackId: trackId) {
            guard let sheet = presentedSheet, !sheet.isBeingDismissed else { return }
            sheet.presentingViewController?.dismiss(animated: true)
        }
        let hosting = UIHostingController(rootView: rootView)
        hosting.overrideUserInterfaceStyle = .dark
        hosting.view.backgroundColor = isGlass ? .clear : UIColor(red: 0.10, green: 0.10, blue: 0.11, alpha: 1)
        hosting.modalPresentationStyle = .pageSheet

        if let sheet = hosting.sheetPresentationController {
            if #available(iOS 16.0, *), isCompact {
                sheet.detents = [.custom(resolver: { _ in 250 }), .medium()]
            } else {
                sheet.detents = isCompact ? [.medium()] : [.medium(), .large()]
                sheet.selectedDetentIdentifier = isCompact ? .medium : .large
            }
            sheet.prefersGrabberVisible = true
            sheet.prefersScrollingExpandsWhenScrolledToEdge = true
        }

        presentedSheet = hosting
        host.present(hosting, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        guard var top = WindowHelper.shared.rootViewController else { return nil }
        while let presented = top.presentedViewController, !presented.isBeingDismissed {
            top = presented
        }
        return top
    }
}

// MARK: - 3. Hook Spotify's Native Full-Screen LyricsView (Status Pill + Apple Translate Bridge + Live Bilingual Layer)

private var nativeHostKey: UInt8 = 0

class BilingualNativeFullscreenLyricsViewHook: ClassHook<UIView> {
    typealias Group = BilingualNativeFullscreenHookGroup
    static let targetName = "_TtC32Lyrics_FullscreenElementPageImpl10LyricsView"

    func didMoveToWindow() {
        orig.didMoveToWindow()
        guard #available(iOS 15.0, *), target.window != nil else { return }
        BilingualNativeFullscreenHost.attach(to: target)
    }

    func layoutSubviews() {
        orig.layoutSubviews()
        guard #available(iOS 15.0, *) else { return }
        BilingualNativeFullscreenHost.relayout(in: target)
    }
}

class BilingualSingalongFullscreenLyricsViewHook: ClassHook<UIView> {
    typealias Group = BilingualSingalongFullscreenHookGroup
    static let targetName = "_TtC34Lyrics_FullscreenSingalongPageImpl10LyricsView"

    func didMoveToWindow() {
        orig.didMoveToWindow()
        guard #available(iOS 15.0, *), target.window != nil else { return }
        BilingualNativeFullscreenHost.attach(to: target)
    }

    func layoutSubviews() {
        orig.layoutSubviews()
        guard #available(iOS 15.0, *) else { return }
        BilingualNativeFullscreenHost.relayout(in: target)
    }
}

@available(iOS 15.0, *)
private final class BilingualNativeFullscreenHost: UIView {
    private weak var container: UIView?
    private var hostingController: UIHostingController<BilingualNativeLyricsOverlayView>?
    private var isLiveLyricsVisible = false

    static func attach(to container: UIView) {
        let host: BilingualNativeFullscreenHost
        if let existing = objc_getAssociatedObject(container, &nativeHostKey) as? BilingualNativeFullscreenHost {
            host = existing
        } else {
            host = BilingualNativeFullscreenHost()
            host.container = container
            host.backgroundColor = .clear
            host.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            objc_setAssociatedObject(container, &nativeHostKey, host, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
            host.mountSwiftUIOverlay()
        }
        host.place(in: container)
    }

    static func relayout(in container: UIView) {
        guard let host = objc_getAssociatedObject(container, &nativeHostKey) as? BilingualNativeFullscreenHost else {
            return
        }
        host.place(in: container)
    }

    private func mountSwiftUIOverlay() {
        let overlay = BilingualNativeLyricsOverlayView { [weak self] active in
            self?.setLiveLyricsVisible(active)
        }
        let hosting = UIHostingController(rootView: overlay)
        hosting.overrideUserInterfaceStyle = .dark
        hosting.view.backgroundColor = .clear
        hosting.view.frame = bounds
        hosting.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(hosting.view)
        hostingController = hosting
    }

    private func place(in container: UIView) {
        if superview !== container {
            container.addSubview(self)
        }
        if frame != container.bounds {
            frame = container.bounds
        }
        if container.subviews.last !== self {
            container.bringSubviewToFront(self)
        }
        applySiblingVisibility()
    }

    private func setLiveLyricsVisible(_ active: Bool) {
        guard isLiveLyricsVisible != active else {
            applySiblingVisibility()
            return
        }
        isLiveLyricsVisible = active
        applySiblingVisibility()
    }

    private func applySiblingVisibility() {
        guard let container else { return }
        let targetAlpha: CGFloat = isLiveLyricsVisible ? 0 : 1
        for subview in container.subviews where subview !== self {
            if subview.alpha != targetAlpha {
                subview.alpha = targetAlpha
            }
            subview.isUserInteractionEnabled = !isLiveLyricsVisible
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if let hostView = hostingController?.view, hostView.frame != bounds {
            hostView.frame = bounds
        }
    }

    /// Pass touches through to Spotify's native lyrics view whenever live override is inactive,
    /// except in the top pill strip while a status pill is actively shown so the user can swipe/collapse/close it.
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if isLiveLyricsVisible {
            return super.hitTest(point, with: event)
        }
        if BilingualLyricsCoordinator.shared.uiState.status != .idle && point.y <= 60 {
            return super.hitTest(point, with: event)
        }
        return nil
    }
}

// MARK: - 4. SwiftUI Overlay Hosted Inside Native Full-Screen LyricsView

@available(iOS 15.0, *)
private struct BilingualNativeLyricsOverlayView: View {
    var onLiveActiveChange: (Bool) -> Void

    @ObservedObject private var uiState = BilingualLyricsCoordinator.shared.uiState
    @State private var storeTick: Int = 0
    @State private var layoutCache = NativeLayoutCache()

    private final class NativeLayoutCache {
        var trackId: String?
        var written: Int = -1
        var layouts: [KaraokeLineLayout] = []
    }

    var body: some View {
        GeometryReader { geo in
            let _ = storeTick
            let _ = uiState.revision
            let written = KaraokeLyricsStore.shared.mark()
            let trackId = KaraokePlaybackTracker.shared.currentTrackId()
            let lyrics: KaraokeLyricsDto? = trackId.flatMap { KaraokeLyricsStore.shared.lyrics(forTrackId: $0) }
            let isOverridden = trackId.map { uiState.nativeLiveOverrideTrackIds.contains($0) } ?? false
            let liveActive = isOverridden && (lyrics?.lines.isEmpty == false)

            ZStack(alignment: .top) {
                if liveActive, let trackId, let lyrics {
                    let layouts = cachedLayouts(for: trackId, lyrics: lyrics, written: written)
                    BilingualNativeLiveScrollView(
                        trackId: trackId,
                        lyrics: lyrics,
                        layouts: layouts,
                        displayMode: uiState.displayMode,
                        screenWidth: geo.size.width
                    )
                    .id(trackId)
                }

                BilingualStatusPillView()
                    .padding(.top, 8)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
            .onAppear {
                onLiveActiveChange(liveActive)
                if let trackId, let lyrics {
                    BilingualLyricsCoordinator.shared.enrichKaraokeLyricsIfNeeded(trackId: trackId, lyrics: lyrics)
                }
            }
            .onChange(of: liveActive) { newActive in
                onLiveActiveChange(newActive)
            }
            .onReceive(NotificationCenter.default.publisher(for: .eeveeKaraokeLyricsChanged)) { _ in
                storeTick &+= 1
            }
        }
        .bilingualAppleTranslationBridge()
    }

    private func cachedLayouts(for trackId: String, lyrics: KaraokeLyricsDto, written: Int) -> [KaraokeLineLayout] {
        if layoutCache.trackId == trackId,
           layoutCache.written == written,
           layoutCache.layouts.count == lyrics.lines.count {
            return layoutCache.layouts
        }
        let songIsRTL = lyrics.isRTL
        let built = lyrics.lines.map { line in
            KaraokeLineLayout(
                words: line.words,
                isRTL: line.strongDirection.map { $0 == .rightToLeft } ?? songIsRTL
            )
        }
        layoutCache.trackId = trackId
        layoutCache.written = written
        layoutCache.layouts = built
        return built
    }
}

@available(iOS 15.0, *)
private struct BilingualNativeLiveScrollView: View {
    let trackId: String
    let lyrics: KaraokeLyricsDto
    let layouts: [KaraokeLineLayout]
    let displayMode: BilingualDisplayMode
    let screenWidth: CGFloat

    private var visibleIndices: [Int] {
        if displayMode == .translationOnly && lyrics.hasTranslations {
            return lyrics.translatedLineIndices
        }
        return Array(lyrics.lines.indices)
    }

    var body: some View {
        let indices = visibleIndices
        TimelineView(.periodic(from: .now, by: 1.0 / 30.0)) { _ in
            let offset = UserDefaults.lyricsTimingEnabled
                ? UserDefaults.lyricsTimingOffsets.effectiveMs(forTrackId: trackId) : 0
            let currentMs = KaraokePlaybackTracker.shared.currentPositionMs() - offset
            let unsynced = lyrics.isUnsyncedDisplay
            let activeIndex = unsynced ? nil : activeLineIndex(in: indices, at: currentMs)

            BilingualNativeLiveLinesList(
                lyrics: lyrics,
                layouts: layouts,
                visibleIndices: indices,
                displayMode: displayMode,
                currentMs: currentMs,
                activeLineIndex: activeIndex,
                screenWidth: screenWidth
            )
        }
    }

    private func activeLineIndex(in indices: [Int], at currentMs: Int) -> Int? {
        guard !indices.isEmpty else { return nil }
        for index in indices.reversed() where !lyrics.lines[index].isBackground {
            if currentMs >= lyrics.lines[index].startMs {
                return index
            }
        }
        return nil
    }
}

@available(iOS 15.0, *)
private struct BilingualNativeLiveLinesList: View {
    let lyrics: KaraokeLyricsDto
    let layouts: [KaraokeLineLayout]
    let visibleIndices: [Int]
    let displayMode: BilingualDisplayMode
    let currentMs: Int
    let activeLineIndex: Int?
    let screenWidth: CGFloat

    private let horizontalPadding: CGFloat = 24

    private func lineMs(for index: Int) -> Int {
        if lyrics.isUnsyncedDisplay { return Int.max / 2 }
        if lyrics.lines.indices.contains(index), lyrics.lines[index].isBackground {
            let line = lyrics.lines[index]
            if currentMs >= line.startMs && currentMs <= line.endMs { return currentMs }
            return currentMs > line.endMs ? Int.max / 2 : -1
        }
        guard let active = activeLineIndex else { return -1 }
        if index == active || isStillSung(index) { return currentMs }
        return index < active ? Int.max / 2 : -1
    }

    private func isStillSung(_ index: Int) -> Bool {
        if lyrics.isUnsyncedDisplay { return true }
        guard lyrics.lines.indices.contains(index) else { return false }
        let line = lyrics.lines[index]
        return currentMs >= line.startMs && (line.isBackground ? currentMs <= line.endMs : currentMs < line.endMs)
    }

    var body: some View {
        let unsynced = lyrics.isUnsyncedDisplay
        ScrollViewReader { proxy in
            ScrollView(showsIndicators: false) {
                LazyVStack(alignment: .leading, spacing: 22) {
                    Spacer().frame(height: 36)

                    ForEach(visibleIndices, id: \.self) { index in
                        if layouts.indices.contains(index) {
                            KaraokeLineView(
                                layout: layouts[index],
                                currentMs: lineMs(for: index),
                                isActiveLine: unsynced || index == activeLineIndex || isStillSung(index),
                                availableWidth: max(0, screenWidth - horizontalPadding * 2),
                                alignment: .leading,
                                isBackground: lyrics.lines[index].isBackground,
                                blursInactive: false,
                                translation: lyrics.lines[index].translation,
                                displayMode: displayMode,
                                respectCustomViewToggle: false
                            )
                            .id(index)
                            .padding(.horizontal, horizontalPadding)
                        }
                    }

                    KaraokeCreditsFooterView(lyrics: lyrics)

                    Spacer().frame(height: 96)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                guard let activeLineIndex, activeLineIndex < lyrics.lines.count else { return }
                proxy.scrollTo(activeLineIndex, anchor: UnitPoint(x: 0.5, y: 0.35))
            }
            .onChange(of: activeLineIndex) { newIndex in
                guard let target = newIndex ?? visibleIndices.first, target < lyrics.lines.count else { return }
                withAnimation(.easeInOut(duration: 0.45)) {
                    proxy.scrollTo(target, anchor: UnitPoint(x: 0.5, y: 0.35))
                }
            }
        }
        .environment(\.layoutDirection, lyrics.isRTL ? .rightToLeft : .leftToRight)
    }
}

// MARK: - Activation

func activateBilingualPlaybackUI() {
    guard #available(iOS 15.0, *) else { return }

    if let cls = findTweakClass(KaraokeFullscreenElementRedirectHook.targetName), cls is UIViewController.Type {
        KaraokeFullscreenRedirectHookGroup().activate()
        eeveeLog("[EeveeSpotify][Karaoke] Fullscreen lyrics button redirect hook active")
    }

    if let cls = findTweakClass(KaraokeSingalongElementRedirectHook.targetName), cls is UIViewController.Type {
        KaraokeSingalongRedirectHookGroup().activate()
        eeveeLog("[EeveeSpotify][Karaoke] Singalong fullscreen redirect hook active")
    }

    if let cls = findTweakClass(BilingualTranslationLanguagePickerHook.targetName), cls is UIViewController.Type {
        BilingualLanguagePickerHookGroup().activate()
        eeveeLog("[EeveeSpotify][Bilingual] Native translation language picker hook active")
    } else {
        eeveeLog("[EeveeSpotify][Bilingual] Native translation language picker skipped (class missing)")
    }

    if let cls = findTweakClass(BilingualNativeFullscreenLyricsViewHook.targetName), cls is UIView.Type {
        BilingualNativeFullscreenHookGroup().activate()
        eeveeLog("[EeveeSpotify][Bilingual] Native fullscreen LyricsView hook active")
    } else {
        eeveeLog("[EeveeSpotify][Bilingual] Native fullscreen LyricsView skipped (class missing)")
    }

    if let cls = findTweakClass(BilingualSingalongFullscreenLyricsViewHook.targetName), cls is UIView.Type {
        BilingualSingalongFullscreenHookGroup().activate()
        eeveeLog("[EeveeSpotify][Bilingual] Singalong fullscreen LyricsView hook active")
    }
}
