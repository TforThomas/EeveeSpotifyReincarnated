import Foundation

extension UserDefaults {
    @UserDefault(
        key: "bilingualLyricsOptions",
        defaultValue: BilingualLyricsOptions()
    )
    static var bilingualLyricsOptions
}
