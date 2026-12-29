import Foundation
import SwiftData
import Testing
@testable import Hestia

/// Export und Import (Phase 18.6) gegen eine In Memory Datenbank und eigene UserDefaults.
@MainActor
struct BackupTests {
    let berlin = TimeZone(identifier: "Europe/Berlin")!
    let defaults: UserDefaults
    let container: ModelContainer
    let context: ModelContext

    init() throws {
        let suite = "BackupTests-\(UUID().uuidString)"
        defaults = try #require(UserDefaults(suiteName: suite))
        container = try ModelContainer.hestia(configuration: ModelConfiguration(isStoredInMemoryOnly: true))
        context = container.mainContext
        context.autosaveEnabled = false
    }

    func date(_ day: Int, hour: Int = 0, in zone: TimeZone? = nil) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone ?? berlin
        return calendar.date(from: DateComponents(year: 2026, month: 10, day: day, hour: hour))!
    }

    /// Zwei Habits (einer beendet), Erledigungen, eine gemeinsame Pause und geänderte Einstellungen.
    func fill() throws {
        let sport = Habit(name: "Sport", iconName: "figure.run", colorKey: "orange", rhythm: .weekly, targetCount: 3,
                          detail: "20 Min", sortOrder: 1, createdAt: date(1, hour: 23))
        let miete = Habit(name: "Miete", iconName: "banknote.fill", colorKey: "green", rhythm: .monthDay, monthDay: 31,
                          sortOrder: 0, createdAt: date(2, hour: 8).addingTimeInterval(0.123), endedAt: date(20))
        context.insert(sport)
        context.insert(miete)
        for (day, count) in [(1, 1), (5, 2)] {
            let completion = Completion(day: date(day), count: count)
            context.insert(completion)
            sport.completions.append(completion)
        }
        let pause = Pause(startDay: date(8), endDay: date(10))
        context.insert(pause)
        pause.habits = [sport, miete]
        try context.save()
        defaults.set("dark", forKey: SettingsKey.appearance)
        defaults.set("calendar", forKey: SettingsKey.periods)
    }

    func export(_ zone: TimeZone? = nil) throws -> Backup {
        try BackupStore.export(from: context, defaults: defaults, timeZone: zone ?? berlin)
    }

    func count<T: PersistentModel>(_ type: T.Type) throws -> Int {
        try context.fetchCount(FetchDescriptor<T>())
    }

    @Test func importRestoresTheExportedStateAndReplacesEverythingElse() throws {
        try fill()
        let original = try export()
        let data = try original.encoded()

        // Seit dem Export geändert: ein Habit gelöscht, ein neuer angelegt, Einstellungen anders.
        let habits = try context.fetch(FetchDescriptor<Habit>())
        try #require(habits.first { $0.name == "Sport" }).deleteWithHistory(in: context)
        context.insert(Habit(name: "Neu", iconName: "drop.fill", colorKey: "teal"))
        try context.save()
        defaults.set("light", forKey: SettingsKey.appearance)
        defaults.set("hide", forKey: SettingsKey.showStatusMark)

        let prepared = try BackupStore.prepare(data, timeZone: berlin)
        #expect(prepared.habitCount == 2)
        try BackupStore.replaceAll(with: prepared, in: context, defaults: defaults)

        #expect(try export() == original)
        #expect(try count(Habit.self) == 2)
        #expect(try count(Completion.self) == 2)
        #expect(try count(Pause.self) == 1)
        #expect(defaults.string(forKey: SettingsKey.appearance) == "dark")
        #expect(defaults.string(forKey: SettingsKey.showStatusMark) == nil, "Voreinstellung wie beim Export")

        // Noch einmal über den eigenen Bestand: nichts doppelt.
        try BackupStore.replaceAll(with: BackupStore.prepare(data, timeZone: berlin), in: context, defaults: defaults)
        #expect(try export() == original)
        #expect(try count(Completion.self) == 2)
    }

    @Test func daysStayTheSameInAnotherTimeZone() throws {
        try fill()
        let original = try export()
        for name in ["America/Los_Angeles", "Pacific/Auckland"] {
            let zone = try #require(TimeZone(identifier: name))
            let prepared = try BackupStore.prepare(original.encoded(), timeZone: zone)
            try BackupStore.replaceAll(with: prepared, in: context, defaults: defaults)
            let days = try context.fetch(FetchDescriptor<Completion>(sortBy: [SortDescriptor(\.day)])).map(\.day)
            #expect(days == [date(1, in: zone), date(5, in: zone)])
            #expect(try export(zone) == original)
        }
    }

    @Test func brokenFilesAreRejected() throws {
        try fill()
        let valid = try export()

        func error(_ data: Data) -> BackupError? {
            #expect(throws: BackupError.self) { try BackupStore.prepare(data, timeZone: berlin) }
        }
        func error(_ change: (inout Backup) -> Void) throws -> BackupError? {
            var backup = valid
            change(&backup)
            return error(try backup.encoded())
        }

        #expect(error(Data("kein JSON".utf8)) == .invalid)
        #expect(error(Data("{}".utf8)) == .invalid)
        #expect(error(Data(#"{"version": 2, "ganz": "anders"}"#.utf8)) == .newerVersion)
        #expect(try error { $0.habits[0].id = $0.habits[1].id } == .invalid)
        #expect(try error { $0.habits[0].name = " " } == .invalid)
        #expect(try error { $0.habits[0].rhythm = "yearly" } == .invalid)
        #expect(try error { $0.habits[0].monthDay = nil } == .invalid)
        #expect(try error { $0.habits[1].targetCount = 8 } == .invalid)
        #expect(try error { $0.habits[1].weekdays = [0] } == .invalid)
        #expect(try error { $0.habits[1].createdAt = "0001-01-01T00:00:00.000" } == .invalid)
        #expect(try error { $0.habits[1].completions[0].day = "2026-02-30" } == .invalid)
        #expect(try error { $0.habits[1].completions[0].count = 0 } == .invalid)
        #expect(try error { $0.habits[1].completions[1].day = $0.habits[1].completions[0].day } == .invalid)
        #expect(try error { $0.pauses[0].endDay = "2026-10-01" } == .invalid)
        #expect(try error { $0.pauses[0].habitIDs = [UUID()] } == .invalid)
    }

    @Test func fileWithoutSettingsKeepsTheCurrentOnes() throws {
        try fill()
        var backup = try export()
        backup.settings = nil
        try BackupStore.replaceAll(with: BackupStore.prepare(backup.encoded(), timeZone: berlin), in: context, defaults: defaults)
        #expect(defaults.string(forKey: SettingsKey.appearance) == "dark")
    }
}
