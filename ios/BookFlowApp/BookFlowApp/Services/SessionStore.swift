import Foundation
import Observation

struct ReadingDayStatus: Identifiable, Hashable {
    let id: String
    let label: String
    var isCompleted: Bool
    let isToday: Bool
    let date: Date
}

@Observable
@MainActor
final class SessionStore {
    private let defaults: UserDefaults?
    var currentUser: User? {
        didSet { defaults?.set(try? JSONEncoder().encode(currentUser), forKey: "session.user") }
    }
    var hasCompletedOnboarding: Bool {
        didSet { defaults?.set(hasCompletedOnboarding, forKey: "session.onboarded") }
    }
    var showWeeklyRhythm: Bool {
        didSet { defaults?.set(showWeeklyRhythm, forKey: "session.rhythmVisible") }
    }
    private var completedDates: Set<String> {
        didSet { defaults?.set(Array(completedDates), forKey: "session.readingDates") }
    }

    init(defaults: UserDefaults? = nil) {
        self.defaults = defaults
        currentUser = defaults?.data(forKey: "session.user").flatMap { try? JSONDecoder().decode(User.self, from: $0) }
        hasCompletedOnboarding = defaults?.bool(forKey: "session.onboarded") ?? false
        showWeeklyRhythm = defaults?.object(forKey: "session.rhythmVisible") as? Bool ?? true
        completedDates = Set(defaults?.stringArray(forKey: "session.readingDates") ?? [])
    }

    func readingDays(now: Date = Date(), calendar: Calendar = .current) -> [ReadingDayStatus] {
        // Keep the Monday-first rail stable across locale-specific week starts.
        let today = calendar.startOfDay(for: now)
        let offset = (calendar.component(.weekday, from: today) + 5) % 7
        guard let monday = calendar.date(byAdding: .day, value: -offset, to: today) else { return [] }
        return (0..<7).compactMap { index in
            guard let date = calendar.date(byAdding: .day, value: index, to: monday) else { return nil }
            let key = dateKey(date, calendar: calendar)
            return ReadingDayStatus(id: key, label: ["M", "T", "W", "T", "F", "S", "S"][index],
                                    isCompleted: completedDates.contains(key), isToday: calendar.isDate(date, inSameDayAs: today), date: date)
        }
    }

    func toggleReading(on date: Date, now: Date = Date(), calendar: Calendar = .current) {
        guard calendar.startOfDay(for: date) <= calendar.startOfDay(for: now) else { return }
        let key = dateKey(date, calendar: calendar)
        if completedDates.contains(key) {
            completedDates.remove(key)
        } else {
            completedDates.insert(key)
        }
    }

    private func dateKey(_ date: Date, calendar: Calendar) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return "\(parts.year ?? 0)-\(parts.month ?? 0)-\(parts.day ?? 0)"
    }
}
