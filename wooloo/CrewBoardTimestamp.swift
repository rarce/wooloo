import Foundation

/// An instant, read as jiff's `Timestamp::from_str` reads it (herdr-crew's board dates) and
/// written as its `Display` does: UTC, with `Z`, and only the fractional digits that are not zero.
struct CrewBoardTimestamp: Equatable, Comparable, Sendable, CustomStringConvertible {
    /// Whole seconds since 1970-01-01T00:00:00Z, rounded down.
    let seconds: Int64
    let nanoseconds: Int32

    static func < (lhs: CrewBoardTimestamp, rhs: CrewBoardTimestamp) -> Bool {
        (lhs.seconds, lhs.nanoseconds) < (rhs.seconds, rhs.nanoseconds)
    }

    /// The range jiff accepts: `Timestamp::MIN` and `MAX`, chosen so every instant also fits
    /// any offset up to ±25:59:59 as a civil date.
    private static let secondsRange: ClosedRange<Int64> = (-377_705_116_800 + 93_599)...(253_402_300_799 - 93_599)

    /// Nil when jiff would reject `text` as a timestamp: it needs a date, a time and an offset
    /// (`Z` or numeric); annotations such as `[UTC]` follow and change nothing.
    init?(parsing text: String) {
        var reader = Reader(bytes: Array(text.utf8))
        guard let parsed = reader.datetime(requireOffset: true), let offset = parsed.offset else { return nil }
        let seconds = parsed.local - Int64(offset)
        guard Self.secondsRange.contains(seconds) else { return nil }
        self.init(seconds: seconds, nanoseconds: parsed.nanoseconds)
    }

    /// A civil date and time (`2026-12-14T09:00:00`), read as jiff's `DateTime::from_str` reads
    /// it: a numeric offset is read and ignored, `Z` is refused. The seconds are counted as if
    /// the date were UTC.
    static func civilSeconds(parsing text: String) -> (seconds: Int64, nanoseconds: Int32)? {
        var reader = Reader(bytes: Array(text.utf8))
        guard let parsed = reader.datetime(requireOffset: false) else { return nil }
        return (parsed.local, parsed.nanoseconds)
    }

    /// `TimeZone::to_ambiguous_zoned(..).compatible()`: a local time that occurs twice is the
    /// earlier; one that does not occur is read with the offset before the gap.
    static func resolve(localSeconds: Int64, nanoseconds: Int32, in zone: TimeZone) -> CrewBoardTimestamp {
        func offset(at seconds: Int64) -> Int { zone.secondsFromGMT(for: Date(timeIntervalSince1970: TimeInterval(seconds))) }
        let before = offset(at: localSeconds - 86_400), after = offset(at: localSeconds + 86_400)
        let early = localSeconds - Int64(before), late = localSeconds - Int64(after)
        let earlyValid = offset(at: early) == before, lateValid = offset(at: late) == after
        let chosen: Int64
        switch (earlyValid, lateValid) {
        case (true, true): chosen = min(early, late)
        case (true, false): chosen = early
        case (false, true): chosen = late
        case (false, false): chosen = early
        }
        return CrewBoardTimestamp(seconds: chosen, nanoseconds: nanoseconds)
    }

    init(seconds: Int64, nanoseconds: Int32) {
        self.seconds = seconds
        self.nanoseconds = nanoseconds
    }

    var description: String {
        let days = seconds.floorDiv(86_400)
        let secondOfDay = Int(seconds - days * 86_400)
        let (year, month, day) = Self.civil(fromDays: days)
        var out = year < 0 ? "-00" : ""
        out += Self.pad(abs(year), 4) + "-" + Self.pad(month, 2) + "-" + Self.pad(day, 2)
        out += "T" + Self.pad(secondOfDay / 3600, 2) + ":" + Self.pad(secondOfDay % 3600 / 60, 2) + ":" + Self.pad(secondOfDay % 60, 2)
        if nanoseconds != 0 {
            var fraction = Self.pad(Int(nanoseconds), 9)
            while fraction.hasSuffix("0") { fraction.removeLast() }
            out += "." + fraction
        }
        return out + "Z"
    }

    private static func pad(_ value: Int, _ width: Int) -> String {
        let digits = String(value)
        return String(repeating: "0", count: max(0, width - digits.count)) + digits
    }

    // MARK: Calendar

    /// Days since 1970-01-01 of a proleptic Gregorian date.
    static func days(year: Int, month: Int, day: Int) -> Int64 {
        let y = Int64(month <= 2 ? year - 1 : year)
        let era = y.floorDiv(400)
        let yearOfEra = y - era * 400
        let shifted = Int64(month > 2 ? month - 3 : month + 9)
        let dayOfYear = (153 * shifted + 2) / 5 + Int64(day) - 1
        let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
        return era * 146_097 + dayOfEra - 719_468
    }

    static func civil(fromDays days: Int64) -> (year: Int, month: Int, day: Int) {
        let shifted = days + 719_468
        let era = shifted.floorDiv(146_097)
        let dayOfEra = shifted - era * 146_097
        let yearOfEra = (dayOfEra - dayOfEra / 1460 + dayOfEra / 36_524 - dayOfEra / 146_096) / 365
        let dayOfYear = dayOfEra - (365 * yearOfEra + yearOfEra / 4 - yearOfEra / 100)
        let mp = (5 * dayOfYear + 2) / 153
        let day = Int(dayOfYear - (153 * mp + 2) / 5 + 1)
        let month = Int(mp < 10 ? mp + 3 : mp - 9)
        let year = Int(yearOfEra + era * 400) + (month <= 2 ? 1 : 0)
        return (year, month, day)
    }

    private static func daysIn(month: Int, year: Int) -> Int {
        switch month {
        case 2: return (year % 4 == 0 && (year % 100 != 0 || year % 400 == 0)) ? 29 : 28
        case 4, 6, 9, 11: return 30
        default: return 31
        }
    }

    // MARK: Reading

    /// jiff's `DateTimeParser::parse_temporal_datetime`, `Offset` parser and RFC 9557 annotations.
    private struct Reader {
        let bytes: [UInt8]
        var index = 0

        init(bytes: [UInt8]) { self.bytes = bytes }

        private func peek(_ offset: Int = 0) -> UInt8? { index + offset < bytes.count ? bytes[index + offset] : nil }

        private mutating func take(_ count: Int) -> ArraySlice<UInt8>? {
            guard index + count <= bytes.count else { return nil }
            defer { index += count }
            return bytes[index..<index + count]
        }

        /// `parse::i64` then the bounds of the unit; nil on a non-digit or a value out of bounds.
        private static func number(_ digits: ArraySlice<UInt8>, _ range: ClosedRange<Int>) -> Int? {
            var value = 0
            for byte in digits {
                guard (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) else { return nil }
                value = value * 10 + Int(byte - UInt8(ascii: "0"))
            }
            return range.contains(value) ? value : nil
        }

        private mutating func fixed(_ count: Int, _ range: ClosedRange<Int>) -> Int? {
            guard let digits = take(count) else { return nil }
            return Self.number(digits, range)
        }

        mutating func datetime(requireOffset: Bool) -> (local: Int64, nanoseconds: Int32, offset: Int?)? {
            // The year: four digits, or a sign and six.
            let year: Int
            if peek() == UInt8(ascii: "+") || peek() == UInt8(ascii: "-") {
                let negative = peek() == UInt8(ascii: "-")
                index += 1
                guard let value = fixed(6, 0...9999) else { return nil }
                if value == 0 && negative { return nil }
                year = negative ? -value : value
            } else {
                guard let value = fixed(4, 0...9999) else { return nil }
                year = value
            }
            // The separators are all there or all absent, by the first one.
            let extended = peek() == UInt8(ascii: "-")
            func dateSeparator(_ reader: inout Reader) -> Bool {
                if !extended { return reader.peek() != UInt8(ascii: "-") }
                guard reader.peek() == UInt8(ascii: "-") else { return false }
                reader.index += 1
                return true
            }
            guard dateSeparator(&self), let month = fixed(2, 1...12), dateSeparator(&self),
                  let day = fixed(2, 1...31), day <= CrewBoardTimestamp.daysIn(month: month, year: year) else { return nil }
            guard let separator = peek(), separator == UInt8(ascii: " ") || separator == UInt8(ascii: "T") || separator == UInt8(ascii: "t") else {
                return nil
            }
            index += 1
            // The time: hour, then minute and second, and a fraction after the second.
            guard let hour = fixed(2, 0...23) else { return nil }
            var minute = 0, second = 0
            var nanoseconds = 0
            let timeExtended = peek() == UInt8(ascii: ":")
            func timeSeparator(_ reader: inout Reader) -> Bool {
                if !timeExtended {
                    guard let first = reader.peek(), let second = reader.peek(1) else { return false }
                    return (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first) && (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(second)
                }
                guard reader.peek() == UInt8(ascii: ":") else { return false }
                reader.index += 1
                return true
            }
            if timeSeparator(&self) {
                guard let value = fixed(2, 0...59) else { return nil }
                minute = value
                if timeSeparator(&self) {
                    guard let value = fixed(2, 0...60) else { return nil }
                    second = min(value, 59)
                    guard let parsed = fraction() else { return nil }
                    nanoseconds = parsed ?? 0
                }
            }
            var eastOfUTC: Int?
            if let first = peek(), [UInt8(ascii: "z"), UInt8(ascii: "Z"), UInt8(ascii: "+"), UInt8(ascii: "-")].contains(first) {
                // A civil datetime cannot be Zulu.
                guard let parsed = offset(zulu: requireOffset, subminute: true) else { return nil }
                eastOfUTC = parsed
            } else if requireOffset {
                return nil
            }
            guard annotations() else { return nil }
            guard index == bytes.count else { return nil }
            let local = days(year: year, month: month, day: day) * 86_400 + Int64(hour * 3600 + minute * 60 + second)
            return (local, Int32(nanoseconds), eastOfUTC)
        }

        /// `parse_temporal_fraction`: `.` or `,`, then one to nine digits; the outer nil is an error.
        private mutating func fraction() -> Int?? {
            guard let first = peek(), first == UInt8(ascii: ".") || first == UInt8(ascii: ",") else { return .some(nil) }
            index += 1
            var digits: [UInt8] = []
            while digits.count <= 8, let byte = peek(), (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) {
                digits.append(byte)
                index += 1
            }
            guard !digits.isEmpty else { return nil }
            var value = 0
            for byte in digits { value = value * 10 + Int(byte - UInt8(ascii: "0")) }
            for _ in digits.count..<9 { value *= 10 }
            return .some(value)
        }

        /// A `Z` or numeric offset, in seconds east of UTC; nil when it does not parse or is out of range.
        private mutating func offset(zulu: Bool, subminute: Bool) -> Int? {
            guard let first = peek() else { return nil }
            if first == UInt8(ascii: "Z") || first == UInt8(ascii: "z") {
                guard zulu else { return nil }
                index += 1
                return 0
            }
            guard first == UInt8(ascii: "+") || first == UInt8(ascii: "-") else { return nil }
            index += 1
            let sign = first == UInt8(ascii: "-") ? -1 : 1
            guard let hours = fixed(2, 0...25) else { return nil }
            var seconds = hours * 3600
            let extended = peek() == UInt8(ascii: ":")
            func separator(_ reader: inout Reader) -> Bool {
                if !extended {
                    guard let first = reader.peek(), let second = reader.peek(1) else { return false }
                    return (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(first) && (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(second)
                }
                guard reader.peek() == UInt8(ascii: ":") else { return false }
                reader.index += 1
                return true
            }
            guard separator(&self) else { return checked(sign * seconds) }
            guard let minutes = fixed(2, 0...59) else { return nil }
            seconds += minutes * 60
            // Without sub-minute precision a colon after the minutes is an error.
            guard subminute else { return peek() == UInt8(ascii: ":") ? nil : checked(sign * seconds) }
            guard separator(&self) else { return checked(sign * seconds) }
            guard let wholeSeconds = fixed(2, 0...59) else { return nil }
            seconds += wholeSeconds
            guard let parsed = fraction() else { return nil }
            if let nanoseconds = parsed, nanoseconds >= 500_000_000 { seconds += 1 }
            return checked(sign * seconds)
        }

        private func checked(_ seconds: Int) -> Int? { abs(seconds) <= 93_599 ? seconds : nil }

        // MARK: Annotations

        private static func isNameStart(_ byte: UInt8) -> Bool {
            byte == UInt8(ascii: "_") || byte == UInt8(ascii: ".") || isLetter(byte)
        }

        private static func isLetter(_ byte: UInt8) -> Bool {
            (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
        }

        private static func isDigit(_ byte: UInt8) -> Bool { (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) }

        /// The optional bracketed annotations after the offset; false when they are malformed.
        /// A time zone name or offset comes first; the others are `key=value`, none critical.
        private mutating func annotations() -> Bool {
            guard peek() == UInt8(ascii: "[") else { return true }
            guard timeZoneAnnotation() else { return false }
            while peek() == UInt8(ascii: "[") {
                index += 1
                var critical = false
                if peek() == UInt8(ascii: "!") { critical = true; index += 1 }
                // The key: `_` or a lowercase letter, then those, digits and `-`.
                guard let first = peek(), first == UInt8(ascii: "_") || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(first) else { return false }
                index += 1
                while let byte = peek(), byte == UInt8(ascii: "_") || byte == UInt8(ascii: "-") || Self.isDigit(byte)
                    || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) { index += 1 }
                guard peek() == UInt8(ascii: "=") else { return false }
                index += 1
                // Values: alphanumeric runs joined by `-`.
                repeat {
                    guard let byte = peek(), Self.isDigit(byte) || Self.isLetter(byte) else { return false }
                    index += 1
                    while let next = peek(), Self.isDigit(next) || Self.isLetter(next) { index += 1 }
                    if peek() == UInt8(ascii: "-") { index += 1 } else { break }
                } while true
                guard peek() == UInt8(ascii: "]") else { return false }
                index += 1
                if critical { return false }
            }
            return true
        }

        /// `[Name/Part]`, `[+HH:MM]` or none when the first annotation is a `key=value`.
        private mutating func timeZoneAnnotation() -> Bool {
            let start = index
            index += 1
            if peek() == UInt8(ascii: "!") { index += 1 }
            if peek() == UInt8(ascii: "+") || peek() == UInt8(ascii: "-") {
                guard offsetComponents() else { return false }
                guard peek() == UInt8(ascii: "]") else { return false }
                index += 1
                return true
            }
            func name(_ reader: inout Reader) -> Bool {
                guard let first = reader.peek(), Reader.isNameStart(first) else { return false }
                reader.index += 1
                while let byte = reader.peek(),
                      Reader.isNameStart(byte) || byte == UInt8(ascii: "+") || byte == UInt8(ascii: "-") || Reader.isDigit(byte) { reader.index += 1 }
                return true
            }
            guard name(&self) else { return false }
            if peek() == UInt8(ascii: "=") {
                // A `key=value` annotation, not a time zone: read it again as one.
                index = start
                return true
            }
            while peek() == UInt8(ascii: "/") {
                index += 1
                guard name(&self) else { return false }
            }
            guard peek() == UInt8(ascii: "]") else { return false }
            index += 1
            return true
        }

        /// The numeric offset of an annotation, which allows no seconds.
        private mutating func offsetComponents() -> Bool { offset(zulu: false, subminute: false) != nil }
    }
}

extension Int64 {
    /// Division rounded toward negative infinity.
    fileprivate func floorDiv(_ divisor: Int64) -> Int64 {
        let quotient = self / divisor
        return (self % divisor != 0 && (self < 0) != (divisor < 0)) ? quotient - 1 : quotient
    }
}
