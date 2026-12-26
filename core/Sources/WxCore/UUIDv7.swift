import Foundation

/// UUIDv7: 48-bit Unix millisecond timestamp, version 7, variant, random bits.
/// Time-ordered, so sorting ids sorts by creation time.
public enum UUIDv7 {
    /// When a UUIDv7 was created (its first 48 bits are Unix milliseconds).
    public static func date(of id: String) -> Date? {
        let hex = id.replacingOccurrences(of: "-", with: "").prefix(12)
        guard hex.count == 12, let ms = UInt64(hex, radix: 16) else { return nil }
        return Date(timeIntervalSince1970: Double(ms) / 1000)
    }

    /// Where the ids made at a time (to the millisecond) or later start, for comparing ids.
    static func floor(_ date: Date) -> String {
        let hex = String(UInt64(max(0, date.timeIntervalSince1970 * 1000)), radix: 16)
        let ms = String(repeating: "0", count: max(0, 12 - hex.count)) + hex
        return ms.prefix(8) + "-" + ms.dropFirst(8)
    }

    /// The last millisecond and 12-bit counter handed out, so ids made in the
    /// same millisecond still sort in the order they were made (RFC 9562,
    /// method 1: the counter lives in rand_a). Things copied one after another
    /// (comments, subtasks) keep their order.
    private static let last = NSLock()
    nonisolated(unsafe) private static var lastMS: UInt64 = 0
    nonisolated(unsafe) private static var lastCounter: UInt16 = 0

    /// Forgets the last millisecond (tests that use a made-up date call this after).
    static func resetCounter() { last.withLock { lastMS = 0; lastCounter = 0 } }

    public static func generate(now: Date = Date()) -> String {
        let ms = UInt64(max(0, now.timeIntervalSince1970 * 1000))
        var bytes = [UInt8](repeating: 0, count: 16)
        for i in 0..<6 { bytes[i] = UInt8((ms >> (8 * (5 - UInt64(i)))) & 0xFF) }
        var generator = SystemRandomNumberGenerator()
        for i in 6..<16 { bytes[i] = UInt8.random(in: 0...255, using: &generator) }
        // rand_a (12 bits): a fresh random start each millisecond, below 0x800 so it can count up.
        // An earlier time (a test's made-up date, or the clock stepping back) gets
        // plain random bits and leaves the counter alone.
        let counter: UInt16 = last.withLock {
            if ms < lastMS { return UInt16.random(in: 0..<0x1000, using: &generator) }
            if ms == lastMS, lastCounter < 0xFFF {
                lastCounter += 1
            } else {
                lastMS = ms
                lastCounter = UInt16.random(in: 0..<0x800, using: &generator)
            }
            return lastCounter
        }
        bytes[6] = UInt8(counter >> 8)
        bytes[7] = UInt8(counter & 0xFF)
        bytes[6] = (bytes[6] & 0x0F) | 0x70 // version 7
        bytes[8] = (bytes[8] & 0x3F) | 0x80 // RFC 4122 variant

        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        let parts = [hex.prefix(8), hex.dropFirst(8).prefix(4), hex.dropFirst(12).prefix(4), hex.dropFirst(16).prefix(4), hex.dropFirst(20)]
        return parts.joined(separator: "-")
    }
}
