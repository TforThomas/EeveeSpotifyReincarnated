import Orion
import SwiftUI
import UIKit

struct KaraokeInlineCardGroup: HookGroup {}

enum KaraokeInlineCard {
    static let contentViewName = "_TtC22Lyrics_CardElementImpl15CardContentView"

    /// Looked up once, when the card's hook is activated.
    static let isSupported: Bool = {
        guard let cls = findTweakClass(contentViewName) else { return false }
        return cls is UIView.Type
    }()

    static var isEnabled: Bool {
        let options = UserDefaults.karaokeOptions
        return options.enabled && options.inlineMiniView && UserDefaults.customLyricsViewSourceAllowed
    }
}

private var hostKey: UInt8 = 0

@available(iOS 15.0, *)
final class KaraokeMiniLyricsHost: UIView, UIGestureRecognizerDelegate {
    private var hostingView: UIView?
    private var backdropView: UIView?
    // Weak: the container keeps this host, so holding it (or its views) here would keep both forever.
    private struct SavedColor {
        weak var view: UIView?
        let color: UIColor
    }
    private var savedColors: [SavedColor] = []
    private var tap: UITapGestureRecognizer?
    private var expandOverlayButton: UIButton?
    private var translateOverlayButton: UIButton?
    private var refreshTimer: Timer?
    private weak var container: UIView?

    static func attach(to container: UIView) {
        let host: KaraokeMiniLyricsHost
        if let existing = objc_getAssociatedObject(container, &hostKey) as? KaraokeMiniLyricsHost {
            host = existing
        } else {
            guard KaraokeInlineCard.isEnabled else { return }
            host = KaraokeMiniLyricsHost()
            host.container = container
            host.isHidden = true
            host.isUserInteractionEnabled = false
            objc_setAssociatedObject(container, &hostKey, host, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        host.place()
        host.refresh()
    }

    static func relayout(in container: UIView) {
        guard let host = objc_getAssociatedObject(container, &hostKey) as? KaraokeMiniLyricsHost else { return }
        host.place()
    }

    private var lastLoggedFrame = CGRect.null

    private func place() {
        guard let container else { return }
        guard let card = cardView else {
            if superview !== container { container.addSubview(self) }
            if frame != container.bounds { frame = container.bounds }
            return
        }
        if superview !== card { card.addSubview(self) }
        let content = container.convert(container.bounds, to: card)
        let top = max(0, content.minY)
        let target = CGRect(x: content.minX, y: top, width: content.width, height: max(content.height, card.bounds.height - top))
        if frame != target { frame = target }
        if target != lastLoggedFrame {
            lastLoggedFrame = target
            writeDebugLog("[Karaoke][Mini] card=\(card.bounds.size) content=\(content) mini=\(target)")
        }
        syncHeaderButtonOverlays(active: !isHidden, in: card)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        refreshTimer?.invalidate()
        refreshTimer = nil
        guard window != nil else { return }
        refreshTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.refresh()
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        hostingView?.frame = bounds
    }

    private func refresh() {
        guard let container else { return retire() }
        place()
        let active = !KaraokeOverlayPresenter.isCovering
            && KaraokeInlineCard.isEnabled
            && container.bounds.height > 1
            && KaraokeOverlayPresenter.isAvailableForCurrentTrack()
        setCustomActive(active)
    }

    /// Spotify dropped the view this one stands in for: give the card back.
    private func retire() {
        updateBackdrop(false)
        expandOverlayButton?.removeFromSuperview()
        expandOverlayButton = nil
        translateOverlayButton?.removeFromSuperview()
        translateOverlayButton = nil
        if let tap { tap.view?.removeGestureRecognizer(tap) }
        tap = nil
        removeFromSuperview()
    }

    private var cardView: UIView? {
        var ancestor = container?.superview
        while let current = ancestor {
            if NSStringFromClass(type(of: current)).contains("CardView") { return current }
            ancestor = current.superview
        }
        return nil
    }

    private func setCustomActive(_ active: Bool) {
        isHidden = !active
        tap?.isEnabled = active
        if active {
            showContent()
        } else {
            hostingView?.removeFromSuperview()
            hostingView = nil
        }
        if let card = cardView {
            syncHeaderButtonOverlays(active: active, in: card)
        } else {
            expandOverlayButton?.removeFromSuperview()
            expandOverlayButton = nil
            translateOverlayButton?.removeFromSuperview()
            translateOverlayButton = nil
        }
        updateBackdrop(active)
        guard let container else { return }
        let alpha: CGFloat = active ? 0 : 1
        if container === superview {
            for view in container.subviews where view !== self && view.alpha != alpha { view.alpha = alpha }
        } else if container.alpha != alpha {
            container.alpha = alpha
        }
        if active, superview?.subviews.last !== self { superview?.bringSubviewToFront(self) }
        if active, let overlay = expandOverlayButton, overlay.superview === superview {
            superview?.bringSubviewToFront(overlay)
        }
        if active, let overlay = translateOverlayButton, overlay.superview === superview {
            superview?.bringSubviewToFront(overlay)
        }
    }

    /// Places transparent buttons directly over the lyrics card's top-right header controls:
    /// - Rightmost expand (`⤢`) button -> opens Eevee's custom `KaraokeLyricsView`.
    /// - Translate (`文A`) button -> opens `BilingualControlSheetView` (translation & source controls).
    /// - Share (`↑`) button in between -> left untouched for Spotify's native share flow.
    private func syncHeaderButtonOverlays(active: Bool, in card: UIView) {
        guard active else {
            expandOverlayButton?.isHidden = true
            translateOverlayButton?.isHidden = true
            return
        }

        let headerButtons = findHeaderButtons(in: card)

        // 1. Rightmost button = Expand / Fullscreen (`⤢`)
        if let expand = headerButtons.last, expand.frame.maxX >= card.bounds.width - 56 {
            let btn = ensureOverlayButton(&expandOverlayButton, action: #selector(openFullView), in: card)
            if btn.frame != expand.frame { btn.frame = expand.frame }
            btn.isHidden = false
            card.bringSubviewToFront(btn)
        } else {
            expandOverlayButton?.isHidden = true
        }

        // 2. Translate button (`文A`): match by accessibility metadata first, else leftmost of the 3-button
        //    top-right cluster (`[Translate] [Share] [Expand]`). Never hijack Share when only 2 buttons exist.
        let nonExpand = headerButtons.dropLast()
        let translateCandidate: (view: UIView, frame: CGRect)? = nonExpand.first(where: { item in
            let meta = ((item.view.accessibilityIdentifier ?? "") + " " + (item.view.accessibilityLabel ?? "")).lowercased()
            guard !meta.trimmingCharacters(in: .whitespaces).isEmpty else { return false }
            let isShare = meta.contains("share") || meta.contains("分享")
            let isTranslate = meta.contains("translat") || meta.contains("翻译") || meta.contains("翻譯") || meta.contains("language")
            return isTranslate && !isShare
        }) ?? {
            guard headerButtons.count >= 3 else { return nil }
            let thirdFromRight = headerButtons[headerButtons.count - 3]
            return thirdFromRight.frame.minX > card.bounds.width * 0.40 ? thirdFromRight : nil
        }()

        if let translate = translateCandidate {
            let btn = ensureOverlayButton(&translateOverlayButton, action: #selector(openTranslationSheet), in: card)
            if btn.frame != translate.frame { btn.frame = translate.frame }
            btn.isHidden = false
            card.bringSubviewToFront(btn)
        } else {
            translateOverlayButton?.isHidden = true
        }
    }

    private func ensureOverlayButton(_ slot: inout UIButton?, action: Selector, in card: UIView) -> UIButton {
        let overlay: UIButton
        if let existing = slot {
            overlay = existing
        } else {
            let btn = UIButton(type: .custom)
            btn.backgroundColor = .clear
            btn.addTarget(self, action: action, for: .touchUpInside)
            slot = btn
            overlay = btn
        }
        if overlay.superview !== card {
            card.addSubview(overlay)
        }
        return overlay
    }

    /// Collects circular top-right header buttons inside `card`, supporting both `UIControl` subclasses
    /// and Spotify Encore's custom `UIView` button wrappers, deduplicated and ordered left-to-right.
    private func findHeaderButtons(in card: UIView) -> [(view: UIView, frame: CGRect)] {
        var rawControls: [(view: UIView, frame: CGRect)] = []
        var fallbackViews: [(view: UIView, frame: CGRect)] = []
        var queue: [UIView] = [card]
        var idx = 0
        while idx < queue.count {
            let view = queue[idx]
            idx += 1
            if view === self || view === expandOverlayButton || view === translateOverlayButton || view.isHidden || view.alpha < 0.05 {
                continue
            }
            let rect = view.convert(view.bounds, to: card)
            if rect.minY < 64, rect.width <= 60, rect.height <= 60, rect.width >= 20, rect.height >= 20 {
                if view is UIControl {
                    rawControls.append((view, rect))
                } else if view.isUserInteractionEnabled,
                          !(view.gestureRecognizers?.isEmpty ?? true),
                          abs(rect.width - rect.height) <= 10,
                          rect.minX > card.bounds.width * 0.40 {
                    fallbackViews.append((view, rect))
                }
            }
            queue.append(contentsOf: view.subviews)
        }

        let combined = (rawControls + fallbackViews).sorted { $0.frame.minX < $1.frame.minX }
        var deduped: [(view: UIView, frame: CGRect)] = []
        for item in combined {
            if let existingIdx = deduped.firstIndex(where: { abs($0.frame.midX - item.frame.midX) < 14 && abs($0.frame.midY - item.frame.midY) < 14 }) {
                // Prefer actual UIControl over wrapper view when overlapping.
                if item.view is UIControl && !(deduped[existingIdx].view is UIControl) {
                    deduped[existingIdx] = item
                }
            } else {
                deduped.append(item)
            }
        }
        return deduped.sorted { $0.frame.minX < $1.frame.minX }
    }

    private func showContent() {
        if hostingView == nil {
            let hosting = UIHostingController(rootView: KaraokeMiniLyricsView())
            hosting.view.backgroundColor = .clear
            hosting.view.frame = bounds
            hosting.view.alpha = 0
            addSubview(hosting.view)
            hostingView = hosting.view
            UIView.animate(withDuration: 0.25) { hosting.view.alpha = 1 }
        }
        if hostingView?.frame != bounds { hostingView?.frame = bounds }
        if tap == nil, let target = cardView ?? container {
            let recognizer = UITapGestureRecognizer(target: self, action: #selector(openFullView))
            recognizer.delegate = self
            target.addGestureRecognizer(recognizer)
            tap = recognizer
        }
    }

    @objc private func openFullView() {
        KaraokeOverlayPresenter.present()
    }

    @objc private func openTranslationSheet() {
        BilingualControlSheetPresenter.present()
    }

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard otherGestureRecognizer is UITapGestureRecognizer,
              let mine = gestureRecognizer.view, let other = otherGestureRecognizer.view else { return false }
        return mine.isDescendant(of: other)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        // Ignore touches inside any UIControl ancestor or anywhere in the card's header strip
        // (where Translate, Share, and Expand buttons live).
        var current = touch.view
        while let view = current {
            if view is UIControl { return false }
            if NSStringFromClass(type(of: view)).contains("CardHeaderView") { return false }
            if view === cardView { break }
            current = view.superview
        }
        if let card = cardView {
            let headerCutoff = max(56, frame.minY)
            if touch.location(in: card).y < headerCutoff {
                return false
            }
        }
        return true
    }

    private func updateBackdrop(_ active: Bool) {
        guard active, let card = cardView else {
            backdropView?.removeFromSuperview()
            backdropView = nil
            savedColors.forEach { $0.view?.backgroundColor = $0.color }
            savedColors = []
            return
        }
        if backdropView == nil {
            let hosting = UIHostingController(rootView: KaraokeMiniBackdrop())
            hosting.view.backgroundColor = .black
            hosting.view.isUserInteractionEnabled = false
            backdropView = hosting.view
        }
        guard let backdrop = backdropView else { return }
        if backdrop.superview !== card { card.insertSubview(backdrop, at: 0) }
        if card.subviews.first !== backdrop { card.sendSubviewToBack(backdrop) }
        if backdrop.frame != card.bounds { backdrop.frame = card.bounds }
        backdrop.layer.cornerRadius = card.layer.cornerRadius
        backdrop.clipsToBounds = true
        for view in card.subviews + (container.map { [$0] } ?? []) where view !== backdrop {
            guard let color = view.backgroundColor, color != .clear else { continue }
            savedColors.append(SavedColor(view: view, color: color))
            view.backgroundColor = .clear
        }
    }
}

class KaraokeInlineCardContentHook: ClassHook<UIView> {
    typealias Group = KaraokeInlineCardGroup
    static let targetName = KaraokeInlineCard.contentViewName

    func didMoveToWindow() {
        orig.didMoveToWindow()
        guard #available(iOS 15.0, *), target.window != nil else { return }
        KaraokeMiniLyricsHost.attach(to: target)
    }

    func layoutSubviews() {
        orig.layoutSubviews()
        guard #available(iOS 15.0, *) else { return }
        KaraokeMiniLyricsHost.relayout(in: target)
    }
}

func activateKaraokeInlineCard() {
    guard #available(iOS 15.0, *), UserDefaults.customLyricsViewSourceAllowed else { return }
    guard KaraokeInlineCard.isSupported else {
        eeveeLog("[EeveeSpotify][Karaoke] Inline lyrics card skipped: CardContentView missing or not a UIView")
        return
    }
    KaraokeInlineCardGroup().activate()
    eeveeLog("[EeveeSpotify][Karaoke] Inline lyrics card hook active")
}
