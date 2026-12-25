import Foundation

/// The words quick add reads dates with, in English and the person's other languages
/// (fixtures/date_words.json; the table is written by bin/gen-date-words). The Elixir port is
/// `Wx.DateWords`: the patterns here and there are the same.
public struct DateWords: Sendable {
    struct Language: Decodable, Equatable, Sendable {
        let before, today, tomorrow, notTomorrowAfter, every, next, between, ordinals: [String]
        /// January first; one ending in "." needs its dot, or a weekday before the date.
        let months: [[String]]
        /// Sunday first.
        let weekdays, shortWeekdays: [[String]]
        let dottedNumbers: Bool
        let ordinary: [String]

        enum CodingKeys: String, CodingKey {
            case before, today, tomorrow, every, next, between, ordinals, months, weekdays, ordinary
            case notTomorrowAfter = "not_tomorrow_after", shortWeekdays = "short_weekdays", dottedNumbers = "dotted_numbers"
        }
    }

    /// The languages read besides English, of `languages` ("de-DE", "fr"), sorted: ["de", "fr"].
    public static func known(_ languages: [String]) -> [String] {
        let codes = languages.map { String($0.lowercased().prefix { $0 != "-" && $0 != "_" }) }
        return Set(codes).filter { $0 != "en" && all[$0] != nil }.sorted()
    }

    private let active: [Language]
    /// Whether a language besides English is read.
    let others: Bool
    let dottedNumbers: Bool

    /// English is always read.
    init(_ languages: [String]) {
        let codes = Self.known(languages)
        active = (["en"] + codes).compactMap { Self.all[$0] }
        others = !codes.isEmpty
        dottedNumbers = active.contains(where: \.dottedNumbers)
    }

    /// One of `words`, the longest first ("bis zum" before "bis"). Never empty: nothing matches `(?!)`.
    private static func any(_ words: [String]) -> String {
        guard !words.isEmpty else { return "(?!)" }
        let sorted = Set(words).sorted { ($1.unicodeScalars.count, $0) < ($0.unicodeScalars.count, $1) }
        return sorted.map { NSRegularExpression.escapedPattern(for: $0).replacingOccurrences(of: " ", with: "\\s+") }.joined(separator: "|")
    }

    /// Not right after one of `words`.
    private static func notAfter(_ words: [String]) -> String {
        Set(words).sorted().map { "(?<!\\s\($0.replacingOccurrences(of: " ", with: "\\s"))\\s)" }.joined()
    }

    private func words(_ key: (Language) -> [String]) -> [String] { active.flatMap(key) }

    /// Goes with a date, and leaves the title with it ("on", "am", "bis zum").
    var before: String { Self.any(words(\.before)) }
    var today: String { "(?:\(Self.any(words(\.today))))" }
    var tomorrow: String { Self.notAfter(words(\.notTomorrowAfter) + words(\.every)) + "(?:\(Self.any(words(\.tomorrow))))" }

    private var anyWeekday: String { Self.any(words { $0.weekdays.flatMap { $0 } + $0.shortWeekdays.flatMap { $0 } }) }
    private var notEvery: String { Self.notAfter(words(\.every)) }
    private var monthWords: [String] { words { $0.months.flatMap { $0 } } }

    /// "25 dec", "25. Dez", "1er mai", "25 de diciembre": the day and the month's word.
    /// After a dot, "may" is a month only at the end ("step 5. May need glue").
    private func dayMonth(anyMonth: Bool) -> String {
        let plain = monthWords.filter { !$0.hasSuffix(".") }
        let dotted = monthWords.filter { $0.hasSuffix(".") }.map { String($0.dropLast()) }
        let month = anyMonth ? "(\(Self.any(plain + dotted)))" : "(\(Self.any(plain))|(?:\(Self.any(dotted)))(?=\\.))"
        return "(\\d{1,2})(?:(?:\(Self.any(words(\.ordinals))))?\\s+|\\.\\s*(?!may\\s+\\S))(?:(?:\(Self.any(words(\.between))))\\s+)?\(month)\\.?"
    }

    /// "Do, 25. Dez": with its weekday, which goes with it.
    var weekdayDayMonth: String { notEvery + "(?:\(anyWeekday))\\.?,?\\s+" + dayMonth(anyMonth: true) }
    var dayMonth: String { notEvery + dayMonth(anyMonth: false) }
    /// "dec 5" (English months only), but not the "August 18" of "5. August 18 Uhr".
    var monthDay: String {
        let months = Self.any(Self.all["en"]!.months.flatMap { $0 })
        return "(?<!\\d\\.\\s)" + (others ? "(?<!\\d\\s)" : "")
            + "(?:(?:\(anyWeekday))\\.?,?\\s+)?(\(months))\\.?\\s+(\\d{1,2})(?:st|nd|rd|th)?"
    }

    /// "25.12.", "Do, 25.12.2026", "25.12.26": day, month and year ("" when there's none).
    var numbers: String {
        notEvery + "(?:(?:\(anyWeekday))\\.?,?\\s+)?(0?[1-9]|[12]\\d|3[01])\\.(0?[1-9]|1[0-2])\\.(\\d{4}|(?<=\\d\\d\\.\\d\\d\\.)\\d{2}|)(?!\\.?\\d)"
    }

    /// A weekday on its own in another language than English ("nächsten Montag", "lundi prochain"):
    /// next, the weekday, next.
    var otherWeekday: String {
        let full = active.dropFirst().flatMap { $0.weekdays.flatMap { $0 } }
        let next = Self.any(words(\.next))
        return "((?:\(next))\\s+)?" + notEvery + "(\(Self.any(full)))(\\s+(?:\(next))|)"
    }

    /// Before an English weekday read on its own: not one that's an everyday word in a language
    /// that's read (French "mon").
    var notOrdinary: String {
        let ordinary = words(\.ordinary)
        return ordinary.isEmpty ? "" : "(?!(?:\(Self.any(ordinary)))(?=[\\s,.;]|$))"
    }

    /// 1 for January.
    func month(_ word: String) -> Int? {
        for l in active { if let i = l.months.firstIndex(where: { $0.contains(word) || $0.contains(word + ".") }) { return i + 1 } }
        return nil
    }

    /// 1 for Sunday.
    func weekday(_ word: String) -> Int? {
        for l in active { if let i = l.weekdays.firstIndex(where: { $0.contains(word) }) { return i + 1 } }
        return nil
    }
}

extension Store {
    /// The languages dates are read in, besides English: this device's, and those another
    /// device or browser has (the synced `languages` setting).
    public func dateLanguages(device: [String] = Locale.preferredLanguages) -> [String] {
        DateWords.known(device + Self.languageCodes((try? setting("languages")) ?? ""))
    }

    static func languageCodes(_ setting: String) -> [String] { setting.split(separator: ",").map(String.init) }
}
