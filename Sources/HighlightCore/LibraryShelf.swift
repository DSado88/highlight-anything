import Foundation

/// A titled group of highlights in the library: one day or period, or one app.
public struct LibraryShelf: Identifiable, Equatable, Sendable {
    public var title: String
    public var highlights: [Highlight]
    public var id: String { title }

    /// Today, Yesterday, Earlier this week, then one shelf per month; newest first throughout.
    public static func byDay(_ highlights: [Highlight], now: Date = Date(), calendar: Calendar = .current) -> [LibraryShelf] {
        let today = calendar.startOfDay(for: now)
        let yesterday = calendar.date(byAdding: .day, value: -1, to: today) ?? today
        let weekAgo = calendar.date(byAdding: .day, value: -6, to: today) ?? today
        let month = DateFormatter()
        month.calendar = calendar
        month.timeZone = calendar.timeZone
        month.locale = Locale(identifier: "en_US_POSIX")
        month.dateFormat = "MMMM yyyy"
        func title(_ date: Date) -> String {
            if date >= today { return "Today" }
            if date >= yesterday { return "Yesterday" }
            if date >= weekAgo { return "Earlier this week" }
            return month.string(from: date)
        }
        var shelves: [LibraryShelf] = []
        for highlight in highlights.sorted(by: { $0.createdAt > $1.createdAt }) {
            let name = title(highlight.createdAt)
            if shelves.last?.title == name {
                shelves[shelves.count - 1].highlights.append(highlight)
            } else {
                shelves.append(LibraryShelf(title: name, highlights: [highlight]))
            }
        }
        return shelves
    }

    /// One shelf per app, the app with most highlights first; newest first within each.
    public static func byApp(_ highlights: [Highlight]) -> [LibraryShelf] {
        Dictionary(grouping: highlights, by: \.appName)
            .map { LibraryShelf(title: $0.key, highlights: $0.value.sorted { $0.createdAt > $1.createdAt }) }
            .sorted { ($0.highlights.count, $1.title) > ($1.highlights.count, $0.title) }
    }
}
