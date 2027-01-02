import ObjectiveC
import SwiftUI
import UIKit

/// Dedicated SwiftUI toggle card injected into Pixie's Downloads Settings page so users can
/// independently control whether downloaded tracks also download and store bilingual lyric translations.
private struct OfflineLyricsTranslationDownloadsCard: View {
    @State private var downloadTranslations: Bool = UserDefaults.offlineLyricsTranslationEnabled

    private var accentColor: Color {
        EeveeTheme.accent
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("bilingual_section".localized.uppercased())
                .font(.footnote)
                .foregroundColor(Color(UIColor.secondaryLabel))
                .padding(.horizontal, 16)

            HStack(spacing: 12) {
                Image(systemName: "translate")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 28, height: 28)
                    .background(accentColor)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))

                Toggle("bilingual_offline_download_translations".localized, isOn: $downloadTranslations)
                    .toggleStyle(SwitchToggleStyle(tint: accentColor))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Color(UIColor.secondarySystemGroupedBackground))
            )

            Text("bilingual_offline_download_translations_footer".localized)
                .font(.footnote)
                .foregroundColor(Color(UIColor.secondaryLabel))
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16)
        }
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 24)
        .onAppear {
            downloadTranslations = UserDefaults.offlineLyricsTranslationEnabled
        }
        .onChange(of: downloadTranslations) { newValue in
            UserDefaults.offlineLyricsTranslationEnabled = newValue
        }
    }
}

/// Safely attaches `OfflineLyricsTranslationDownloadsCard` to Pixie's Downloads settings controller
/// without modifying Pixie's `UITableViewDataSource` or `UITableViewDelegate`.
enum OfflineLyricsTranslationDownloadsInjector {
    private static var attachmentKey: UInt8 = 0
    private static let containerTag = 0xEEB1_D071

    private final class Attachment {
        var host: UIHostingController<OfflineLyricsTranslationDownloadsCard>?
        var installed = false
    }

    static func attach(to controller: UIViewController) {
        let attachment: Attachment
        if let existing = objc_getAssociatedObject(controller, &attachmentKey) as? Attachment {
            attachment = existing
        } else {
            attachment = Attachment()
            objc_setAssociatedObject(controller, &attachmentKey, attachment, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        }
        guard !attachment.installed else { return }

        DispatchQueue.main.async { [weak controller] in
            guard let controller else { return }
            if !install(into: controller, attachment: attachment) {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak controller] in
                    guard let controller else { return }
                    _ = install(into: controller, attachment: attachment)
                }
            }
        }
    }

    @discardableResult
    private static func install(into controller: UIViewController, attachment: Attachment) -> Bool {
        guard !attachment.installed, controller.isViewLoaded else { return false }

        let host = UIHostingController(rootView: OfflineLyricsTranslationDownloadsCard())
        host.view.backgroundColor = .clear
        controller.addChild(host)
        attachment.host = host

        if let tableView = findTableView(in: controller) {
            let width = max(tableView.bounds.width, UIScreen.main.bounds.width)
            let cardSize = host.sizeThatFits(in: CGSize(width: width, height: .greatestFiniteMagnitude))
            let cardHeight = max(108, ceil(cardSize.height))

            if let existingFooter = tableView.tableFooterView,
               existingFooter.tag != containerTag,
               existingFooter.bounds.height > 1 {
                let existingHeight = existingFooter.bounds.height
                let wrapper = UIView(frame: CGRect(x: 0, y: 0, width: width, height: existingHeight + cardHeight))
                wrapper.tag = containerTag
                wrapper.backgroundColor = .clear
                existingFooter.frame = CGRect(x: 0, y: 0, width: width, height: existingHeight)
                existingFooter.autoresizingMask = [.flexibleWidth]
                host.view.frame = CGRect(x: 0, y: existingHeight, width: width, height: cardHeight)
                host.view.autoresizingMask = [.flexibleWidth]
                wrapper.addSubview(existingFooter)
                wrapper.addSubview(host.view)
                tableView.tableFooterView = wrapper
            } else {
                let wrapper = UIView(frame: CGRect(x: 0, y: 0, width: width, height: cardHeight))
                wrapper.tag = containerTag
                wrapper.backgroundColor = .clear
                host.view.frame = wrapper.bounds
                host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
                wrapper.addSubview(host.view)
                tableView.tableFooterView = wrapper
            }

            host.didMove(toParent: controller)
            attachment.installed = true
            return true
        }

        // Fallback if Pixie's downloads controller uses a non-UITableView layout (e.g. SwiftUI List / UICollectionView).
        host.view.translatesAutoresizingMaskIntoConstraints = false
        controller.view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.leadingAnchor.constraint(equalTo: controller.view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: controller.view.trailingAnchor),
            host.view.bottomAnchor.constraint(equalTo: controller.view.safeAreaLayoutGuide.bottomAnchor)
        ])
        host.didMove(toParent: controller)
        attachment.installed = true
        return true
    }

    private static func findTableView(in controller: UIViewController) -> UITableView? {
        if let tableVC = controller as? UITableViewController {
            return tableVC.tableView
        }
        return findTableView(in: controller.view, depth: 0)
    }

    private static func findTableView(in view: UIView, depth: Int) -> UITableView? {
        if let table = view as? UITableView { return table }
        guard depth < 6 else { return nil }
        for subview in view.subviews {
            if let found = findTableView(in: subview, depth: depth + 1) {
                return found
            }
        }
        return nil
    }
}
