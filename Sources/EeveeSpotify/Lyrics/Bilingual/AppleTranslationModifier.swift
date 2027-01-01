import SwiftUI
#if canImport(Translation)
import Translation
#endif

extension View {
    /// Attaches the on-device Apple Translation task bridge (iOS 18+) to an active SwiftUI lyrics surface.
    /// On iOS 14–17 or SDKs without `Translation.framework`, this is a zero-cost no-op.
    @ViewBuilder
    func bilingualAppleTranslationBridge() -> some View {
        #if canImport(Translation)
        if #available(iOS 18.0, *) {
            self.modifier(AppleTranslationTaskModifier())
        } else {
            self
        }
        #else
        self
        #endif
    }
}

#if canImport(Translation)
@available(iOS 18.0, *)
private struct AppleTranslationTaskModifier: ViewModifier {
    @ObservedObject private var bridge = BilingualLyricsCoordinator.shared.appleTranslationBridge
    @State private var configuration: TranslationSession.Configuration?
    @State private var activeJob: AppleTranslationJob?

    func body(content: Content) -> some View {
        content
            .onAppear {
                prepareIfNeeded(bridge.pendingJob)
            }
            .onChange(of: bridge.pendingJob) { _, newJob in
                prepareIfNeeded(newJob)
            }
            .translationTask(configuration) { session in
                guard let job = activeJob else { return }
                await runBatch(job: job, session: session)
            }
    }

    private func prepareIfNeeded(_ job: AppleTranslationJob?) {
        guard let job else { return }
        guard activeJob != job || job.forceApply else { return }

        Task {
            await MainActor.run {
                BilingualLyricsCoordinator.shared.reportStatus(.appleTranslating, forTrackId: job.trackId)
            }
            let availability = LanguageAvailability()
            let supported = await availability.supportedLanguages

            guard let target = resolveSupportedLanguage(code: job.targetLanguage, in: supported) else {
                await MainActor.run {
                    BilingualLyricsCoordinator.shared.recordAppleTranslationUnavailable(
                        job: job,
                        reason: "target language \(job.targetLanguage) unsupported"
                    )
                }
                return
            }

            let source: Locale.Language? = job.sourceLanguage.flatMap {
                resolveSupportedLanguage(code: $0, in: supported)
            }

            // Verify language pair availability before requesting a session; if the source is known,
            // check status(from:to:) so we never attempt an unsupported or same-language pair.
            if let source {
                let status = await availability.status(from: source, to: target)
                if status == .unsupported {
                    await MainActor.run {
                        BilingualLyricsCoordinator.shared.recordAppleTranslationUnavailable(
                            job: job,
                            reason: "pair \(source.minimalIdentifier)->\(target.minimalIdentifier) unsupported"
                        )
                    }
                    return
                }
            }

            await MainActor.run {
                activeJob = job
                if var existing = configuration,
                   existing.source == source,
                   existing.target == target {
                    existing.invalidate()
                    configuration = existing
                } else {
                    configuration = TranslationSession.Configuration(source: source, target: target)
                }
            }
        }
    }

    private func runBatch(job: AppleTranslationJob, session: TranslationSession) async {
        let requests: [TranslationSession.Request] = job.uniqueLines.enumerated().map { index, line in
            TranslationSession.Request(sourceText: line, clientIdentifier: String(index))
        }
        guard !requests.isEmpty else { return }

        await MainActor.run {
            BilingualLyricsCoordinator.shared.reportStatus(.appleTranslating, forTrackId: job.trackId)
        }

        do {
            let responses = try await session.translations(from: requests)
            var translated: [Int: String] = [:]
            translated.reserveCapacity(responses.count)
            for response in responses {
                guard let idStr = response.clientIdentifier, let idx = Int(idStr) else { continue }
                translated[idx] = response.targetText
            }
            await MainActor.run {
                if activeJob == job { activeJob = nil }
                BilingualLyricsCoordinator.shared.completeAppleTranslation(
                    job: job,
                    translatedByUniqueIndex: translated
                )
            }
        } catch {
            await MainActor.run {
                if activeJob == job { activeJob = nil }
                BilingualLyricsCoordinator.shared.recordAppleTranslationUnavailable(
                    job: job,
                    reason: String(describing: error)
                )
            }
        }
    }

    /// Maps a canonical BCP-47 code (`zh-Hans`, `zh-Hant`, `en`, `ja`, ...) to the matching entry inside
    /// `LanguageAvailability().supportedLanguages` so region/script components match Apple's expectations.
    private func resolveSupportedLanguage(
        code: String,
        in supported: [Locale.Language]
    ) -> Locale.Language? {
        let canonical = BilingualLanguageHelper.canonicalCode(code)
        guard !canonical.isEmpty else { return nil }

        if canonical == "zh-Hans" {
            return supported.first { lang in
                lang.languageCode?.identifier.lowercased() == "zh"
                    && (lang.script?.identifier.lowercased() == "hans"
                        || lang.region?.identifier.lowercased() == "cn")
            } ?? Locale.Language(identifier: "zh-Hans")
        }
        if canonical == "zh-Hant" {
            return supported.first { lang in
                lang.languageCode?.identifier.lowercased() == "zh"
                    && (lang.script?.identifier.lowercased() == "hant"
                        || lang.region?.identifier.lowercased() == "tw")
            } ?? Locale.Language(identifier: "zh-Hant")
        }

        return supported.first {
            $0.languageCode?.identifier.lowercased() == canonical
        }
    }
}
#endif
