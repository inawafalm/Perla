import Foundation

// Wake-ups: a bot comes back to something by itself, in a while, at a time, or again and again,
// instead of waiting for you to write. One with a check costs nothing while all is well: the Mac
// runs the command and wakes the bot only when it has something to say.

/// When a wake-up is due.
public enum BotWakeTime: Codable, Sendable, Hashable {
    /// Once, at this moment.
    case once(Date)
    /// Again and again, this many seconds apart.
    case every(seconds: Double)
    /// Every day at this time. With a weekday (1 is Sunday), that day of every week.
    case daily(hour: Int, minute: Int, weekday: Int?)
}

/// Something a bot told itself to come back to.
public struct BotWake: Codable, Sendable, Hashable, Identifiable {
    /// A small number the bot names it by: `perla wake rm 3`.
    public var id: Int
    public var time: BotWakeTime
    /// What the bot told itself to do then.
    public var note: String
    /// A command the Mac runs first. Silent and successful, the bot isn't woken.
    public var check: String?
    /// Where the check runs.
    public var folder: String?
    public var next: Date
    /// What the check last said, so the same trouble wakes the bot once and not every round.
    public var lastSaid: String?

    public init(id: Int, time: BotWakeTime, note: String, check: String? = nil, folder: String? = nil, next: Date, lastSaid: String? = nil) {
        self.id = id
        self.time = time
        self.note = note
        self.check = check
        self.folder = folder
        self.next = next
        self.lastSaid = lastSaid
    }
}

/// Why a wake-up couldn't be understood, in words for the bot that asked.
public struct BotWakeProblem: Error, CustomStringConvertible, Equatable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

extension BotWakeTime {
    /// The shortest time between two rounds.
    public static let shortest: Double = 60

    public static let usage = """
        usage: perla wake in 15m "what to do then"
               perla wake at 23:00 "…"          (or: at 2026-12-09 23:00)
               perla wake every 2h "…"
               perla wake every day 09:00 "…"   (or: every sunday 09:00)
               perla wake --check "command" every 5m "…"   wakes you only when the command prints something or fails
               perla wake ls
               perla wake rm <number>
        """

    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// Reads `in 15m`, `at 23:00`, `every day 09:00` and the like from the front of `words`.
    /// What's left is the note.
    public static func parse(_ words: [String], now: Date, calendar: Calendar = .current) throws -> (time: BotWakeTime, rest: [String]) {
        var rest = words[...]
        guard let verb = rest.popFirst()?.lowercased() else { throw BotWakeProblem(usage) }
        switch verb {
        case "in":
            let seconds = try duration(&rest)
            return (.once(now.addingTimeInterval(seconds)), Array(rest))
        case "at":
            guard let first = rest.popFirst() else { throw BotWakeProblem("perla wake at needs a time, such as 23:00 or 2026-12-09 23:00.") }
            // A day and a time, as two words or joined by a T.
            var day: String?, clock = first
            if first.contains("T"), let cut = first.firstIndex(of: "T") {
                day = String(first[..<cut])
                clock = String(first[first.index(after: cut)...])
            } else if first.split(separator: "-").count == 3 {
                day = first
                guard let time = rest.popFirst() else { throw BotWakeProblem("perla wake at \(first) needs a time too, such as \(first) 23:00.") }
                clock = time
            }
            let (hour, minute) = try self.clock(clock)
            if let day {
                let parts = day.split(separator: "-").compactMap { Int($0) }
                guard parts.count == 3,
                      let date = calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2], hour: hour, minute: minute)) else {
                    throw BotWakeProblem("\(day) isn't a day I can read. Write it as 2026-12-09.")
                }
                guard date > now else { throw BotWakeProblem("\(day) \(clock) has passed already.") }
                return (.once(date), Array(rest))
            }
            let date = calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute), matchingPolicy: .nextTime) ?? now
            return (.once(date), Array(rest))
        case "every", "daily":
            if verb == "every", let first = rest.first?.lowercased(), first != "day", !weekdays.contains(first) {
                let seconds = try duration(&rest)
                guard seconds >= shortest else { throw BotWakeProblem("Rounds can't be closer than a minute apart.") }
                return (.every(seconds: seconds), Array(rest))
            }
            var weekday: Int?
            if verb == "every", let first = rest.popFirst()?.lowercased(), let index = weekdays.firstIndex(of: first) { weekday = index + 1 }
            if rest.first?.lowercased() == "at" { rest.removeFirst() }
            guard let time = rest.popFirst() else { throw BotWakeProblem("It needs a time of day, such as: perla wake every day 09:00 \"…\"") }
            let (hour, minute) = try self.clock(time)
            return (.daily(hour: hour, minute: minute, weekday: weekday), Array(rest))
        default:
            throw BotWakeProblem(usage)
        }
    }

    /// `15m`, `1h30m`, `90s`, `2d`, or a number and a word: `15 minutes`.
    private static func duration(_ words: inout ArraySlice<String>) throws -> Double {
        guard var word = words.popFirst()?.lowercased() else { throw BotWakeProblem("It needs a length of time, such as 15m, 2h or 1d.") }
        // "15 minutes": the unit is the next word.
        if Double(word) != nil, let unit = words.first?.lowercased(), let letter = unit.first, "smhd".contains(letter), Double(unit) == nil {
            word += String(letter)
            words.removeFirst()
        }
        var total = 0.0, digits = "", sawUnit = false
        for character in word {
            if character.isNumber || character == "." {
                // A unit's other letters ("min") are over once a number starts again.
                sawUnit = false
                digits.append(character)
            } else if !digits.isEmpty, let size = ["s": 1.0, "m": 60, "h": 3600, "d": 86400][character], let count = Double(digits) {
                total += count * size
                digits = ""
                sawUnit = true
            } else if !sawUnit || !character.isLetter {
                throw BotWakeProblem("\(word) isn't a length of time I can read. Write it as 15m, 2h, 1h30m or 1d.")
            }
        }
        guard digits.isEmpty, total > 0 else { throw BotWakeProblem("\(word) isn't a length of time I can read. Write it as 15m, 2h, 1h30m or 1d.") }
        return total
    }

    /// `09:00` or `9:05`.
    private static func clock(_ word: String) throws -> (Int, Int) {
        let parts = word.split(separator: ":").map { Int($0) }
        guard parts.count == 2, let hour = parts[0], let minute = parts[1], (0..<24).contains(hour), (0..<60).contains(minute) else {
            throw BotWakeProblem("\(word) isn't a time of day I can read. Write it as 09:00 or 23:30.")
        }
        return (hour, minute)
    }

    /// When it's next due after `now`. Nil for one that was only ever due once.
    public func next(after now: Date, calendar: Calendar = .current) -> Date? {
        switch self {
        case .once: nil
        case .every(let seconds): now.addingTimeInterval(max(seconds, Self.shortest))
        case .daily(let hour, let minute, let weekday):
            calendar.nextDate(after: now, matching: DateComponents(hour: hour, minute: minute, weekday: weekday), matchingPolicy: .nextTime)
        }
    }

    /// "every 15 minutes", "every Sunday at 09:00", "once".
    public var words: String {
        switch self {
        case .once: return "once"
        case .every(let seconds):
            let minutes = Int((seconds / 60).rounded())
            if seconds < 60 { return "every \(Int(seconds)) seconds" }
            if minutes % 1440 == 0 { return minutes == 1440 ? "every day" : "every \(minutes / 1440) days" }
            if minutes % 60 == 0 { return minutes == 60 ? "every hour" : "every \(minutes / 60) hours" }
            return minutes == 1 ? "every minute" : "every \(minutes) minutes"
        case .daily(let hour, let minute, let weekday):
            let time = String(format: "%02d:%02d", hour, minute)
            guard let weekday, (1...7).contains(weekday) else { return "every day at \(time)" }
            return "every \(Self.weekdays[weekday - 1].capitalized) at \(time)"
        }
    }
}

extension BotText {
    /// `2026-12-09 23:00`, as a bot reads and writes times.
    public static func minute(_ date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        return day(date, calendar: calendar) + String(format: " %02d:%02d", parts.hour ?? 0, parts.minute ?? 0)
    }

    /// A wake-up as a line of `perla wake ls`.
    public static func line(_ wake: BotWake, calendar: Calendar = .current) -> String {
        var line = "\(wake.id)  \(wake.time.words), next \(minute(wake.next, calendar: calendar))"
        if let check = wake.check { line += "  check: \(check)" }
        if !wake.note.isEmpty { line += "  \(wake.note)" }
        return line
    }

    /// A wake-up came due: what the bot told itself, and under it how its projects stand right now,
    /// from their status commands.
    public static func woke(_ wake: BotWake, standing: String = "") -> String {
        note("Wake-up \(wake.id) (\(wake.time.words)): \(wake.note.isEmpty ? "it's time." : wake.note)" + (standing.isEmpty ? "" : "\n\(standing)"),
             event: "wake")
    }

    /// A wake-up's check had something to say, or stopped having it.
    public static func alarm(_ wake: BotWake, said: String?, status: Int32) -> String {
        let about = "Wake-up \(wake.id)\(wake.note.isEmpty ? "" : " (\(wake.note))"): the check `\(wake.check ?? "")`"
        guard let said else { return note("\(about) is quiet again.", event: "alarm") }
        let failed = status == 0 ? "" : " ended with status \(status) and"
        // One that was due once has run for the last time.
        var after = ""
        if case .once = wake.time {} else { after = "\nIt runs again \(wake.time.words); you hear again when what it says changes." }
        return note("\(about)\(failed) said:\n\(said.isEmpty ? "(nothing)" : said)\(after)", event: "alarm")
    }
}
