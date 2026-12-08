import Foundation

/// Every number that decides what is saved with a highlight and when a match is trusted, in one
/// place. Adapters read these instead of choosing their own, so a highlight is judged the same
/// way whichever app it came from. All lengths are UTF-16 units unless they say otherwise.
public enum Tuning {
    // MARK: What is saved

    /// Text kept before and after a highlight when it is captured or resized.
    public static let savedContext = 300
    /// Text kept on each side inside a portable anchor (the Reader highlight SDK's own format,
    /// which other tools read: do not change it).
    public static let anchorContext = 48

    // MARK: When a match is trusted

    /// Letters and digits of context, on each side, that the matcher compares.
    public static let comparedContext = 64
    /// Letters and digits (the quote plus agreeing context) a match needs before it is believed.
    /// Also the shortest quote that can be found by its words alone, with no context.
    public static let trustedLength = 24
    /// The least context a run-of-text highlight must have been saved with to be found again.
    public static let minimumContext = 12

    // MARK: Browsers

    /// Quotes longer than this are not put into a page's address as a text fragment.
    public static let longestTextFragment = 300

    // MARK: Waiting on other apps

    /// How long to wait for the Messages database when Messages is writing to it.
    public static let messagesDatabaseWait: Int32 = 500
}
