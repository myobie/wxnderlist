import Foundation

/// Reads the times the server and the apps write ("2026-12-25T09:30:00.123456Z"), to the
/// millisecond. ISO8601DateFormatter takes about a hundred times as long, which shows where a
/// screen reads hundreds of them; it still reads anything written another way.
enum ISOTime {
    static func date(_ text: String?) -> Date? {
        guard let text, !text.isEmpty else { return nil }
        return quick(text) ?? slow(text)
    }

    /// "2026-12-25", in UTC.
    static func day(_ date: Date) -> String {
        let (y, m, d) = DueLabel.civil(Int((date.timeIntervalSince1970 / 86_400).rounded(.down)))
        return String(format: "%04d-%02d-%02d", y, m, d)
    }

    static func slow(_ text: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = f.date(from: text) { return date }
        return ISO8601DateFormatter().date(from: text)
    }

    /// Only UTC, only this shape; nil for anything else.
    static func quick(_ text: String) -> Date? {
        let b = Array(text.utf8)
        guard b.count >= 20, b.last == UInt8(ascii: "Z"), b[4] == UInt8(ascii: "-"), b[7] == UInt8(ascii: "-"),
              b[10] == UInt8(ascii: "T"), b[13] == UInt8(ascii: ":"), b[16] == UInt8(ascii: ":") else { return nil }
        func number(_ range: Range<Int>) -> Int? {
            var n = 0
            for i in range {
                guard (48...57).contains(b[i]) else { return nil }
                n = n * 10 + Int(b[i] - 48)
            }
            return n
        }
        guard let y = number(0..<4), let m = number(5..<7), let d = number(8..<10), let h = number(11..<13),
              let min = number(14..<16), let s = number(17..<19), (1...12).contains(m), h < 24, min < 60, s < 60,
              DueLabel.civil(DueLabel.dayNumber(y, m, d)) == (y, m, d) else { return nil }
        var ms = 0
        if b.count > 20 {
            guard b[19] == UInt8(ascii: "."), b.count > 21, let digits = number(20..<Swift.min(23, b.count - 1)),
                  number(20..<(b.count - 1)) != nil else { return nil }
            let written = Swift.min(3, b.count - 21)
            ms = written == 1 ? digits * 100 : written == 2 ? digits * 10 : digits
        }
        let seconds = DueLabel.dayNumber(y, m, d) * 86_400 + h * 3600 + min * 60 + s
        return Date(timeIntervalSince1970: Double(seconds * 1000 + ms) / 1000)
    }
}
