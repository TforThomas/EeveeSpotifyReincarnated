import SwiftUI

struct KaraokeCreditsFooterView: View {
    let lyrics: KaraokeLyricsDto

    private var providerLabel: String? {
        nonEmpty(lyrics.providerName) ?? nonEmpty(lyrics.providerCode).map { _ in SpicyLyricsRepository.providerName }
    }

    private func nonEmpty(_ value: String?) -> String? {
        (value ?? "").isEmpty ? nil : value
    }

    private func creditLine(_ prefix: String, name: String, url: String?) -> some View {
        HStack(spacing: 4) {
            Text(prefix)
                .foregroundColor(.white.opacity(0.4))

            if let url = url, let destination = URL(string: url) {
                Link(name, destination: destination)
                    .foregroundColor(.white.opacity(0.7))
            } else {
                Text(name)
                    .foregroundColor(.white.opacity(0.4))
            }
        }
        .font(.system(size: 12, weight: .regular))
    }

    private var translationCredit: String? {
        let options = UserDefaults.bilingualLyricsOptions
        guard options.enabled, options.showInCustomView, options.showSourceAttribution,
              lyrics.hasTranslations else {
            return nil
        }
        let provider = nonEmpty(lyrics.translationProviderName)
        switch lyrics.translationOrigin {
        case .machine:
            let engine = provider ?? "Apple Translate"
            return "\("bilingual_translation_machine_credit".localized) \(engine)"
        case .provider, .crossSource, .user:
            guard let provider else { return nil }
            return "\("bilingual_translation_credit".localized) \(provider)"
        case nil:
            return nil
        }
    }

    var body: some View {
        let maker = nonEmpty(lyrics.makerName)
        let uploader = nonEmpty(lyrics.uploaderName)
        let trCredit = translationCredit

        if !lyrics.songWriters.isEmpty || providerLabel != nil || maker != nil || uploader != nil || trCredit != nil {
            VStack(alignment: .center, spacing: 4) {
                if !lyrics.songWriters.isEmpty {
                    Text("\("lyrics_written_by".localized) \(lyrics.songWriters.joined(separator: ", "))")
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white.opacity(0.55))
                        .multilineTextAlignment(.center)
                }
                if let providerLabel = providerLabel {
                    if let url = nonEmpty(lyrics.providerUrl).flatMap(URL.init(string:)) {
                        creditLine("lyrics_provided_by".localized, name: providerLabel, url: url.absoluteString)
                    } else {
                        Text("\("lyrics_provided_by".localized) \(providerLabel)")
                            .font(.system(size: 12, weight: .regular))
                            .foregroundColor(.white.opacity(0.4))
                            .multilineTextAlignment(.center)
                    }
                }
                if let trCredit = trCredit {
                    Text(trCredit)
                        .font(.system(size: 12, weight: .regular))
                        .foregroundColor(.white.opacity(0.45))
                        .multilineTextAlignment(.center)
                }
                if let maker = maker {
                    creditLine("lyrics_made_by".localized, name: maker, url: lyrics.makerUrl)
                }
                if let uploader = uploader {
                    creditLine("lyrics_uploaded_by".localized, name: uploader, url: lyrics.uploaderUrl)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 8)
        }
    }
}
