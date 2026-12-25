import CoreGraphics

/// The menu behind the globe key, which lists the user's keyboards in the order of Settings.
/// Measured on iOS 27. Text size doesn't change it.
enum GlobeMenu {
    static let measuredOn = 27
    private static let rowHeight: CGFloat = 50
    /// From the middle of the last row to whatever the menu belongs to.
    private static let lastRowDistance: CGFloat = 41
    /// With more, it might not fit on a small iPhone and would have to scroll.
    private static let maxKeyboards = 8

    /// How far Emoji is above whatever the menu belongs to, or nil when it can't be told.
    /// - Parameter languages: the primary language of each keyboard, where Emoji has its own.
    static func distanceToEmoji(in languages: [String]) -> CGFloat? {
        let keyboards = languages.filter { $0 != "dictation" }
        guard keyboards.count <= maxKeyboards, let index = keyboards.firstIndex(of: "emoji") else { return nil }
        return lastRowDistance + rowHeight * CGFloat(keyboards.count - 1 - index)
    }
}
