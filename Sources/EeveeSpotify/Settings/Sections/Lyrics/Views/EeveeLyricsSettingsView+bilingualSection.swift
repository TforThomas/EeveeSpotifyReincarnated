import SwiftUI

extension EeveeLyricsSettingsView {
    @ViewBuilder func bilingualLyricsSection() -> some View {
        Section {
            Toggle(
                "bilingual_enabled".localized,
                isOn: $bilingualOptions.enabled
            )

            if bilingualOptions.enabled {
                Picker("bilingual_target_language".localized, selection: $bilingualOptions.targetLanguage) {
                    ForEach(BilingualTargetLanguage.allCases, id: \.self) { lang in
                        Text(lang.displayName).tag(lang)
                    }
                }

                Toggle(
                    "bilingual_cross_source".localized,
                    isOn: $bilingualOptions.crossSourceLookup
                )

                if #available(iOS 18.0, *) {
                    Toggle(
                        "bilingual_system_fallback".localized,
                        isOn: $bilingualOptions.systemTranslationFallback
                    )
                }

                Toggle(
                    "bilingual_show_custom_view".localized,
                    isOn: $bilingualOptions.showInCustomView
                )

                Picker("bilingual_native_mode".localized, selection: $bilingualOptions.nativeDisplayMode) {
                    ForEach(BilingualNativeDisplayMode.allCases, id: \.self) { mode in
                        Text(mode.displayName).tag(mode)
                    }
                }

                Toggle(
                    "bilingual_show_attribution".localized,
                    isOn: $bilingualOptions.showSourceAttribution
                )

                Button {
                    BilingualTranslationCache.shared.clearAll()
                    BilingualLyricsCoordinator.shared.invalidateForSettingsChange()
                    bilingualCacheCount = 0
                } label: {
                    HStack {
                        Text("bilingual_clear_cache".localized)
                            .foregroundColor(.red)
                        Spacer()
                        Text("\(bilingualCacheCount)")
                            .foregroundColor(.gray)
                    }
                }
            }
        } header: {
            Text("bilingual_section".localized)
        } footer: {
            Text("bilingual_section_footer".localized)
        }
    }
}
