import Foundation
import SwiftData
import UIKit

/// Export und Import aller Daten (Spezifikation Phase 18.6). Ein Import ersetzt den ganzen Bestand.
enum BackupStore {
    // MARK: Export

    static func export(
        from context: ModelContext, defaults: UserDefaults = .standard, timeZone: TimeZone = .current
    ) throws -> Backup {
        let dates = BackupDates(timeZone: timeZone)
        let habits = Habit.inSavedOrder(try context.fetch(FetchDescriptor<Habit>())).map { habit in
            // Nach einem Wechsel der Zeitzone können zwei Einträge auf denselben Tag fallen. Die App zählt sie zusammen.
            let counts = Dictionary(habit.completions.map { (dates.dayText($0.day), $0.count) }, uniquingKeysWith: +)
            return Backup.HabitEntry(
                id: habit.id,
                name: habit.name,
                iconName: habit.iconName,
                colorKey: habit.colorKey,
                rhythm: habit.rhythm.rawValue,
                targetCount: habit.targetCount,
                weekdays: habit.weekdays,
                monthDay: habit.monthDay,
                detail: habit.detail,
                sortOrder: habit.sortOrder,
                createdAt: dates.momentText(habit.createdAt),
                endedAt: habit.endedAt.map(dates.dayText),
                completions: counts.sorted { $0.key < $1.key }.map { Backup.CompletionEntry(day: $0.key, count: $0.value) }
            )
        }
        let pauses = try context.fetch(FetchDescriptor<Pause>(sortBy: [SortDescriptor(\.startDay)]))
            .filter { !$0.habits.isEmpty }
            .map { pause in
                Backup.PauseEntry(
                    id: pause.id,
                    startDay: dates.dayText(pause.startDay),
                    endDay: dates.dayText(pause.endDay),
                    habitIDs: pause.habits.map(\.id).sorted { $0.uuidString < $1.uuidString }
                )
            }
        let settings = Backup.Settings(
            appearance: defaults.string(forKey: SettingsKey.appearance),
            firstWeekday: defaults.string(forKey: SettingsKey.firstWeekday),
            periods: defaults.string(forKey: SettingsKey.periods),
            showStatusMark: defaults.string(forKey: SettingsKey.showStatusMark)
        )
        return Backup(habits: habits, pauses: pauses, settings: settings)
    }

    // MARK: Import

    /// Eine vollständig geprüfte Datei, bereit zum Ersetzen. Die Modelle stehen noch in keinem Kontext.
    struct Prepared {
        fileprivate var habits: [(habit: Habit, completions: [Completion])]
        fileprivate var pauses: [(pause: Pause, habits: [Habit])]
        fileprivate var settings: Backup.Settings?

        var habitCount: Int { habits.count }
    }

    /// Liest und prüft eine Datei, ohne etwas am Bestand zu ändern.
    static func prepare(_ data: Data, timeZone: TimeZone = .current) throws -> Prepared {
        let backup = try Backup.decoded(from: data)
        let dates = BackupDates(timeZone: timeZone)

        var byID: [UUID: Habit] = [:]
        var habits: [(habit: Habit, completions: [Completion])] = []
        for entry in backup.habits {
            guard byID[entry.id] == nil else { throw BackupError.invalid }
            let habit = try makeHabit(entry, dates: dates)
            byID[entry.id] = habit

            var days = Set<Date>()
            let completions = try entry.completions.map { completion in
                let day = try dates.day(completion.day)
                guard days.insert(day).inserted, (1...1000).contains(completion.count) else { throw BackupError.invalid }
                return Completion(day: day, count: completion.count)
            }
            habits.append((habit, completions))
        }

        let pauses = try backup.pauses.map { entry in
            let start = try dates.day(entry.startDay)
            let end = try dates.day(entry.endDay)
            let pausedHabits = Set(entry.habitIDs).compactMap { byID[$0] }
            guard start <= end, !pausedHabits.isEmpty, pausedHabits.count == Set(entry.habitIDs).count else {
                throw BackupError.invalid
            }
            return (pause: Pause(id: entry.id, startDay: start, endDay: end), habits: pausedHabits)
        }
        return Prepared(habits: habits, pauses: pauses, settings: backup.settings)
    }

    private static func makeHabit(_ entry: Backup.HabitEntry, dates: BackupDates) throws -> Habit {
        let name = entry.name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let rhythm = Rhythm(rawValue: entry.rhythm) else { throw BackupError.invalid }
        if let range = rhythm.targetRange, !range.contains(entry.targetCount) { throw BackupError.invalid }
        guard entry.weekdays.allSatisfy((1...7).contains) else { throw BackupError.invalid }
        if rhythm == .weekdays, entry.weekdays.isEmpty { throw BackupError.invalid }
        if let monthDay = entry.monthDay {
            guard (1...31).contains(monthDay) else { throw BackupError.invalid }
        } else if rhythm == .monthDay {
            throw BackupError.invalid
        }
        return Habit(
            id: entry.id,
            name: name,
            // Ein Symbol, das es auf diesem iPhone nicht gibt, bliebe leer.
            iconName: UIImage(systemName: entry.iconName) == nil ? HabitIcons.default : entry.iconName,
            colorKey: HabitColor(key: entry.colorKey).rawValue,
            rhythm: rhythm,
            targetCount: rhythm.targetRange == nil ? 1 : entry.targetCount,
            weekdays: entry.weekdays,
            monthDay: entry.monthDay,
            detail: entry.detail,
            sortOrder: entry.sortOrder,
            createdAt: try dates.moment(entry.createdAt),
            endedAt: try entry.endedAt.map(dates.day)
        )
    }

    /// Ersetzt alle Habits, Erledigungen und Pausen in einem Schritt. Klappt das Speichern nicht, bleibt der alte Bestand.
    static func replaceAll(
        with prepared: Prepared, in context: ModelContext, defaults: UserDefaults = .standard
    ) throws {
        do {
            // Einzeln statt per Batch, weil ein Batch Delete an der Beziehung zwischen Pausen und Habits scheitert.
            for pause in try context.fetch(FetchDescriptor<Pause>()) { context.delete(pause) }
            for habit in try context.fetch(FetchDescriptor<Habit>()) { context.delete(habit) }
            for completion in try context.fetch(FetchDescriptor<Completion>()) { context.delete(completion) }

            for entry in prepared.habits {
                context.insert(entry.habit)
                entry.completions.forEach(context.insert)
                entry.habit.completions = entry.completions
            }
            for entry in prepared.pauses {
                context.insert(entry.pause)
                entry.pause.habits = entry.habits
            }
            try context.save()
        } catch {
            context.rollback()
            throw error
        }
        if let settings = prepared.settings { apply(settings, to: defaults) }
    }

    /// Unbekannte Werte und fehlende Werte führen zur Voreinstellung.
    private static func apply(_ settings: Backup.Settings, to defaults: UserDefaults) {
        func set(_ value: String?, forKey key: String) {
            if let value {
                defaults.set(value, forKey: key)
            } else {
                defaults.removeObject(forKey: key)
            }
        }
        set(settings.appearance.flatMap(AppearanceSetting.init)?.rawValue, forKey: SettingsKey.appearance)
        set(settings.firstWeekday.flatMap(FirstWeekdaySetting.init)?.rawValue, forKey: SettingsKey.firstWeekday)
        set(settings.periods.flatMap(Periods.init)?.rawValue, forKey: SettingsKey.periods)
        set(settings.showStatusMark.flatMap(StatusMarkSetting.init)?.rawValue, forKey: SettingsKey.showStatusMark)
    }
}
