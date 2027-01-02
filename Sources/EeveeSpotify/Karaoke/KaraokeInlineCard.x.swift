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
        syncExpandButtonOverlay(active: !isHidden, in: card)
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
            syncExpandButtonOverlay(active: active, in: card)
        } else {
            expandOverlayButton?.removeFromSuperview()
            expandOverlayButton = nil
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
    }

    /// Places a transparent button directly over the lyrics card's top-right fullscreen expand button so
    /// tapping the expand icon opens Eevee's custom lyrics view instead of Spotify's native screen,
    /// while leaving the Share button to its left untouched.
    private func syncExpandButtonOverlay(active: Bool, in card: UIView) {
        guard active else {
            expandOverlayButton?.isHidden = true
            return
        }
        guard let expandControl = findHeaderExpandControl(in: card) else {
            expandOverlayButton?.isHidden = true
            return
        }
        let targetFrame = expandControl.convert(expandControl.bounds, to: card)
        guard targetFrame.width > 10, targetFrame.height > 10 else { return }

        let overlay: UIButton
        if let existing = expandOverlayButton {
            overlay = existing
        } else {
            let btn = UIButton(type: .custom)
            btn.backgroundColor = .clear
            btn.addTarget(self, action: #selector(openFullView), for: .touchUpInside)
            expandOverlayButton = btn
            overlay = btn
        }
        if overlay.superview !== card {
            card.addSubview(overlay)
        }
        if overlay.frame != targetFrame {
            overlay.frame = targetFrame
        }
        overlay.isHidden = false
        card.bringSubviewToFront(overlay)
    }

    private func findHeaderExpandControl(in card: UIView) -> UIControl? {
        var controls: [(control: UIControl, frame: CGRect)] = []
        var queue: [UIView] = [card]
        var idx = 0
        while idx < queue.count {
            let view = queue[idx]
            idx += 1
            if view === self || view === expandOverlayButton || view.isHidden || view.alpha < 0.05 {
                continue
            }
            if let control = view as? UIControl {
                let rect = control.convert(control.bounds, to: card)
                if rect.minY < 64, rect.width <= 60, rect.height <= 60, rect.width >= 16, rect.height >= 16 {
                    controls.append((control, rect))
                }
            }
            queue.append(contentsOf: view.subviews)
        }
        guard let rightmost = controls.max(by: { $0.frame.maxX < $1.frame.maxX }),
              rightmost.frame.maxX >= card.bounds.width - 56 else {
            return nil
        }
        return rightmost.control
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

    func gestureRecognizer(
        _ gestureRecognizer: UIGestureRecognizer,
        shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
        guard otherGestureRecognizer is UITapGestureRecognizer,
              let mine = gestureRecognizer.view, let other = otherGestureRecognizer.view else { return false }
        return mine.isDescendant(of: other)
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        !(touch.view is UIControl)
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
