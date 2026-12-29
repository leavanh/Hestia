import Foundation

/// Inhalt einer Exportdatei (Spezifikation Phase 18.6): alle Habits mit Erledigungen, Pausen und Einstellungen als JSON.
/// Tage stehen als Kalendertag ohne Zeitzone in der Datei ("2026-10-12"), damit sie beim Import in einer anderen
/// Zeitzone nicht verrutschen.
nonisolated struct Backup: Codable, Equatable, Sendable {
    /// Version des Formats. Sie steigt nur, wenn ältere Fassungen der App die Datei nicht mehr richtig lesen können.
    static let currentVersion = 1

    var version = Backup.currentVersion
    var habits: [HabitEntry]
    var pauses: [PauseEntry]
    /// Fehlen Einstellungen in der Datei, bleiben die der App unverändert.
    var settings: Settings?

    struct HabitEntry: Codable, Equatable, Sendable {
        var id: UUID
        var name: String
        var iconName: String
        var colorKey: String
        /// `Rhythm.rawValue`.
        var rhythm: String
        var targetCount: Int
        var weekdays: [Int]
        var monthDay: Int?
        var detail: String
        var sortOrder: Int
        /// Ortszeit ohne Zeitzone ("2026-10-12T08:30:00.000").
        var createdAt: String
        var endedAt: String?
        var completions: [CompletionEntry]
    }

    struct CompletionEntry: Codable, Equatable, Sendable {
        var day: String
        var count: Int
    }

    struct PauseEntry: Codable, Equatable, Sendable {
        var id: UUID
        var startDay: String
        var endDay: String
        var habitIDs: [UUID]
    }

    /// Die gespeicherten Rohwerte aus `SettingsKey`. `nil` heißt Voreinstellung.
    struct Settings: Codable, Equatable, Sendable {
        var appearance: String?
        var firstWeekday: String?
        var periods: String?
        var showStatusMark: String?
    }
}

nonisolated enum BackupError: Error, Equatable {
    /// Keine Exportdatei von Hestia oder beschädigt.
    case invalid
    /// Mit einer neueren Fassung der App erstellt.
    case newerVersion
}

extension Backup {
    nonisolated func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }

    /// Liest eine Datei. Die Version wird zuerst geprüft, weil eine neuere Datei anders aufgebaut sein kann.
    nonisolated static func decoded(from data: Data) throws -> Backup {
        struct Header: Decodable { var version: Int }
        let decoder = JSONDecoder()
        guard let header = try? decoder.decode(Header.self, from: data), header.version >= 1 else {
            throw BackupError.invalid
        }
        guard header.version <= currentVersion else { throw BackupError.newerVersion }
        guard let backup = try? decoder.decode(Backup.self, from: data) else { throw BackupError.invalid }
        return backup
    }
}

/// Tage und Zeitpunkte in der Exportdatei, immer gregorianisch und in Ortszeit.
nonisolated struct BackupDates {
    /// Jahre, die ein Import annimmt. Weit entfernte Daten würden die Statistik über zu viele Tage rechnen lassen.
    private static let years = 2000...2200

    private let calendar: Calendar

    init(timeZone: TimeZone) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        self.calendar = calendar
    }

    func dayText(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    func momentText(_ date: Date) -> String {
        // Auf ganze Millisekunden, damit ein Zeitpunkt nach dem Import wieder denselben Text ergibt.
        let date = Date(timeIntervalSince1970: (date.timeIntervalSince1970 * 1000).rounded() / 1000)
        let parts = calendar.dateComponents([.hour, .minute, .second, .nanosecond], from: date)
        let milliseconds = min(Int((Double(parts.nanosecond ?? 0) / 1_000_000).rounded()), 999)
        return dayText(date) + String(
            format: "T%02d:%02d:%02d.%03d", parts.hour ?? 0, parts.minute ?? 0, parts.second ?? 0, milliseconds
        )
    }

    /// Tagesbeginn. Wirft bei Tagen, die es nicht gibt ("2026-02-30").
    func day(_ text: String) throws -> Date {
        guard let match = text.wholeMatch(of: /(\d{4})-(\d{2})-(\d{2})/),
              let year = Int(match.1), let month = Int(match.2), let day = Int(match.3),
              Self.years.contains(year),
              // Mittags, weil es Mitternacht am Tag einer Zeitumstellung nicht in jeder Zeitzone gibt.
              let noon = calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)),
              dayText(noon) == text
        else { throw BackupError.invalid }
        return calendar.startOfDay(for: noon)
    }

    func moment(_ text: String) throws -> Date {
        guard let match = text.wholeMatch(of: /(\d{4}-\d{2}-\d{2})T(\d{2}):(\d{2}):(\d{2})\.(\d{3})/),
              let hour = Int(match.2), let minute = Int(match.3), let second = Int(match.4), let milliseconds = Int(match.5),
              hour < 24, minute < 60, second < 60
        else { throw BackupError.invalid }
        var parts = calendar.dateComponents([.year, .month, .day], from: try day(String(match.1)))
        parts.hour = hour
        parts.minute = minute
        parts.second = second
        guard let date = calendar.date(from: parts) else { throw BackupError.invalid }
        return date.addingTimeInterval(Double(milliseconds) / 1000)
    }
}
