import Foundation

extension UserDefaults {
    static var offlineLyricsEnabled: Bool {
        get { container.object(forKey: "PixieOfflineLyricsEnabled") as? Bool ?? true }
        set { container.set(newValue, forKey: "PixieOfflineLyricsEnabled") }
    }

    /// Whether downloaded tracks should also download and save bilingual lyric translations offline.
    static var offlineLyricsTranslationEnabled: Bool {
        get { container.object(forKey: "PixieOfflineLyricsTranslationEnabled") as? Bool ?? true }
        set { container.set(newValue, forKey: "PixieOfflineLyricsTranslationEnabled") }
    }
}
