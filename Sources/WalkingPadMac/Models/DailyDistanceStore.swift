import Combine
import Foundation
import WalkingPadCore

struct DailyDistancePoint: Identifiable, Equatable {
    let date: Date
    let distanceKilometers: Double

    var id: Date { date }
}

final class DailyDistanceStore: ObservableObject {
    @Published private(set) var lastSevenDays: [DailyDistancePoint] = []
    @Published private(set) var todayDistanceKilometers = 0.0

    private struct Snapshot: Codable {
        var totalsByDay: [String: Int]
        var cursorsByDevice: [String: WalkingPadCounterSample]
        var pendingResetsByDevice: [String: WalkingPadCounterSample]

        private enum CodingKeys: String, CodingKey {
            case totalsByDay
            case cursorsByDevice
            case pendingResetsByDevice
        }

        init(
            totalsByDay: [String: Int],
            cursorsByDevice: [String: WalkingPadCounterSample],
            pendingResetsByDevice: [String: WalkingPadCounterSample] = [:]
        ) {
            self.totalsByDay = totalsByDay
            self.cursorsByDevice = cursorsByDevice
            self.pendingResetsByDevice = pendingResetsByDevice
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            totalsByDay = try container.decode([String: Int].self, forKey: .totalsByDay)
            cursorsByDevice = try container.decode(
                [String: WalkingPadCounterSample].self,
                forKey: .cursorsByDevice
            )
            pendingResetsByDevice = try container.decodeIfPresent(
                [String: WalkingPadCounterSample].self,
                forKey: .pendingResetsByDevice
            ) ?? [:]
        }
    }

    private enum PreferenceKey {
        static let snapshot = "walkingPad.dailyDistance.snapshot.v1"
    }

    private let preferences: UserDefaults
    private var calendar: Calendar
    private var snapshot: Snapshot
    private var dayRefreshTimer: Timer?

    init(
        preferences: UserDefaults = .standard,
        calendar: Calendar = .autoupdatingCurrent
    ) {
        self.preferences = preferences
        self.calendar = calendar

        if
            let data = preferences.data(forKey: PreferenceKey.snapshot),
            let decoded = try? JSONDecoder().decode(Snapshot.self, from: data)
        {
            snapshot = decoded
        } else {
            snapshot = Snapshot(totalsByDay: [:], cursorsByDevice: [:])
        }

        refreshPublishedValues(at: Date())
        scheduleDayRefresh()
    }

    deinit {
        dayRefreshTimer?.invalidate()
    }

    func record(
        status: WalkingPadStatus,
        deviceIdentifier: UUID,
        at date: Date = Date()
    ) {
        let deviceKey = deviceIdentifier.uuidString
        let current = WalkingPadCounterSample(
            distanceHundredths: Int((status.distanceKilometers * 100).rounded()),
            elapsedSeconds: status.elapsedSeconds,
            steps: status.steps
        )
        let previous = snapshot.cursorsByDevice[deviceKey]
        let previousPendingReset = snapshot.pendingResetsByDevice[deviceKey]
        let update = WalkingPadDistanceAccumulator.update(
            previous: previous,
            pendingReset: previousPendingReset,
            current: current
        )

        if update.cursor != previous {
            snapshot.cursorsByDevice[deviceKey] = update.cursor
        }
        if let pendingReset = update.pendingReset {
            snapshot.pendingResetsByDevice[deviceKey] = pendingReset
        } else {
            snapshot.pendingResetsByDevice.removeValue(forKey: deviceKey)
        }

        var needsPersistence = previous == nil
            || update.startedNewSession
            || update.pendingReset != previousPendingReset

        if update.addedDistanceHundredths > 0 {
            let key = dayKey(for: date)
            snapshot.totalsByDay[key, default: 0] += update.addedDistanceHundredths
            pruneHistory(relativeTo: date)
            needsPersistence = true
        }

        if needsPersistence {
            persistSnapshot()
        }
        refreshPublishedValues(at: date)
    }

    private func refreshPublishedValues(at date: Date) {
        let today = calendar.startOfDay(for: date)
        lastSevenDays = (0..<7).reversed().compactMap { offset in
            guard let day = calendar.date(byAdding: .day, value: -offset, to: today) else {
                return nil
            }
            return DailyDistancePoint(
                date: day,
                distanceKilometers: Double(snapshot.totalsByDay[dayKey(for: day), default: 0]) / 100
            )
        }
        todayDistanceKilometers = Double(snapshot.totalsByDay[dayKey(for: today), default: 0]) / 100
    }

    private func pruneHistory(relativeTo date: Date) {
        guard let oldestDate = calendar.date(byAdding: .day, value: -370, to: date) else { return }
        let oldestKey = dayKey(for: oldestDate)
        snapshot.totalsByDay = snapshot.totalsByDay.filter { $0.key >= oldestKey }
    }

    private func dayKey(for date: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day], from: date)
        return String(
            format: "%04d-%02d-%02d",
            components.year ?? 0,
            components.month ?? 0,
            components.day ?? 0
        )
    }

    private func persistSnapshot() {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        preferences.set(data, forKey: PreferenceKey.snapshot)
    }

    private func scheduleDayRefresh(from date: Date = Date()) {
        dayRefreshTimer?.invalidate()
        let startOfToday = calendar.startOfDay(for: date)
        guard let startOfTomorrow = calendar.date(byAdding: .day, value: 1, to: startOfToday) else {
            return
        }

        let interval = max(1, startOfTomorrow.timeIntervalSince(date) + 1)
        dayRefreshTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: false) { [weak self] _ in
            guard let self else { return }
            let now = Date()
            self.refreshPublishedValues(at: now)
            self.scheduleDayRefresh(from: now)
        }
    }
}
