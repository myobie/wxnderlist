import Foundation

/// What's been chosen in an add field (Mac, iPhone, web), as Reminders' quick bar: a date, a
/// star, who it's for. Each stays as a pill until the to-do is added. A date in the words
/// (smart dates on) is taken when it's added, as Reminders does: its chip shows it set, and
/// tapping it turns it off (`declined`), its words staying in the title.
public struct AddChoices: Equatable, Sendable {
    /// The date tapped (Today, Tomorrow, or the one in the words taken back after turning it off).
    public var date: QuickAdd.Suggestion?
    public var starred = false
    public var assigneeID: String?
    /// The date in the words that was turned off (its label), so it isn't taken.
    public var declined: String?

    public init(date: QuickAdd.Suggestion? = nil, starred: Bool = false, assigneeID: String? = nil, declined: String? = nil) {
        self.date = date
        self.starred = starred
        self.assigneeID = assigneeID
        self.declined = declined
    }

    /// The date in the words that adding takes (smart dates on, not turned off; nil: none). None
    /// for a page or a link: they have no date, so their title keeps every word.
    public func found(in text: String, smartDates: Bool, now: Date = Date(), timeZone: TimeZone = .current,
                      languages: [String] = Locale.preferredLanguages) -> QuickAdd.Suggestion? {
        guard date == nil, smartDates, MixedAdd.parse(text, dates: .tapped(nil)).kind == .todo,
              let found = QuickAdd.suggestion(for: text.trimmingCharacters(in: .whitespacesAndNewlines), now: now, timeZone: timeZone, languages: languages),
              found.label != declined else { return nil }
        return found
    }

    /// What adding gives the add: the text (without a taken date's words) and the dates
    /// (`QuickAdd.Dates.tapped`): the date tapped, else the one in the words, else none.
    public func submit(_ text: String, smartDates: Bool, now: Date = Date(), timeZone: TimeZone = .current,
                      languages: [String] = Locale.preferredLanguages) -> (text: String, dates: QuickAdd?) {
        if let date { return (text, date.quick) }
        if let found = found(in: text, smartDates: smartDates, now: now, timeZone: timeZone, languages: languages) { return (found.quick.title, found.quick) }
        return (text, nil)
    }

    /// One chip of the add field's bar.
    public enum Chip: Equatable, Sendable {
        /// A date: the one tapped (`set`), the one in the words, or Today and Tomorrow.
        case date(QuickAdd.Suggestion, set: Bool)
        case star(on: Bool)
        /// Who it's for (nil: no one chosen yet).
        case assign(String?)

        public var id: String {
            switch self {
            case .date(let s, _): "date:" + s.label
            case .star: "star"
            case .assign: "assign"
            }
        }
    }

    /// The chips beside what's typed: only those that apply (the field was too cramped with
    /// all of them): the date tapped, or else the date in the words (set: adding takes it);
    /// the star and who it's for once chosen. Everything else is in the … menu (`menu`). None
    /// until something is typed.
    public func chips(for text: String, smartDates: Bool, canAssign: Bool, now: Date = Date(), timeZone: TimeZone = .current,
                      languages: [String] = Locale.preferredLanguages) -> [Chip] {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return [] }
        var out: [Chip] = []
        if let date {
            out.append(.date(date, set: true))
        } else if let found = found(in: text, smartDates: smartDates, now: now, timeZone: timeZone, languages: languages) {
            out.append(.date(found, set: true))
        }
        if starred { out.append(.star(on: true)) }
        if canAssign, let assigneeID { out.append(.assign(assigneeID)) }
        return out
    }

    /// The … menu: every choice. Dates (the one set or taken from the words, to take off; or
    /// the one in the words that was turned off, then Today and Tomorrow), the star, and who
    /// it's for (where there's someone to assign to). Nothing until something is typed.
    public func menu(for text: String, smartDates: Bool, canAssign: Bool, now: Date = Date(), timeZone: TimeZone = .current,
                      languages: [String] = Locale.preferredLanguages) -> [Chip] {
        let typed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !typed.isEmpty else { return [] }
        var out: [Chip] = []
        if let date {
            out.append(.date(date, set: true))
        } else if let found = found(in: text, smartDates: smartDates, now: now, timeZone: timeZone, languages: languages) {
            out.append(.date(found, set: true))
        } else {
            let off = smartDates ? QuickAdd.suggestion(for: typed, now: now, timeZone: timeZone, languages: languages) : nil
            if let off { out.append(.date(off, set: false)) }
            out += Self.quickDates(for: text, now: now, timeZone: timeZone).filter { $0.label != off?.label }.map { .date($0, set: false) }
        }
        out.append(.star(on: starred))
        if canAssign { out.append(.assign(assigneeID)) }
        return out
    }

    /// Today and Tomorrow, for what's typed (tapped, the field keeps its words).
    public static func quickDates(for text: String, now: Date = Date(), timeZone: TimeZone = .current) -> [QuickAdd.Suggestion] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let today = calendar.startOfDay(for: now)
        return [0, 1].map { days in
            let day = calendar.date(byAdding: .day, value: days, to: today)!
            let c = calendar.dateComponents([.year, .month, .day], from: day)
            let quick = QuickAdd(title: text, dueDate: String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!))
            return QuickAdd.Suggestion(label: QuickAdd.label(quick, now: now, timeZone: timeZone), quick: quick)
        }
    }

    /// A chip tapped: a date is set (or, set, removed; the one in the words, turned off), the
    /// star toggles. Returns the field's text after (a typed date's words leave it when it's
    /// tapped back on). Assign is chosen from a menu: `assign(_:)`.
    public mutating func tap(_ chip: Chip, text: String) -> String {
        switch chip {
        case .date(let s, let set):
            if set, date != nil { date = nil; return text }
            if set { declined = s.label; return text }
            date = s
            declined = nil
            return s.quick.title
        case .star:
            starred.toggle()
            return text
        case .assign:
            return text
        }
    }

    /// What's added: the words (a star mark and tags read) with the date tapped or taken.
    public func adding(_ text: String, smartDates: Bool = true, now: Date = Date(), timeZone: TimeZone = .current,
                      languages: [String] = Locale.preferredLanguages) -> QuickAdd {
        let (text, dates) = submit(text, smartDates: smartDates, now: now, timeZone: timeZone, languages: languages)
        var quick = QuickAdd.adding(text, accepted: dates, now: now, timeZone: timeZone)
        quick.starred = quick.starred || starred
        return quick
    }
}
