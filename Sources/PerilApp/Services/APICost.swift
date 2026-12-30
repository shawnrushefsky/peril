import Combine
import Foundation
import os

public struct APICost: Codable, Equatable, Sendable {
    private(set) var dollars: Double = 0
    private(set) var pricedRequests = 0
    private(set) var unpricedRequests = 0
    private(set) var planRequests = 0

    static func request(dollars: Double?) -> Self {
        if let dollars { return Self(dollars: dollars, pricedRequests: 1) }
        return Self(unpricedRequests: 1)
    }

    static let chatGPTPlan = Self(planRequests: 1)

    mutating func add(_ other: Self) {
        dollars += other.dollars
        pricedRequests += other.pricedRequests
        unpricedRequests += other.unpricedRequests
        planRequests += other.planRequests
    }

    var label: String {
        if pricedRequests == 0 && unpricedRequests > 0 { return "Cost unavailable" }
        if pricedRequests == 0 && planRequests > 0 { return "Included in ChatGPT plan" }
        if pricedRequests == 0 { return "Free ($0 API cost)" }
        let amount = dollars.formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
        return unpricedRequests > 0 ? "Est. \(amount) + unpriced usage" : "Est. \(amount)"
    }
}

enum APICostActivity: String, CaseIterable, Codable, Sendable {
    case board = "Board generation"
    case judging = "Answer judging"
    case transcription = "Speech transcription"
    case voice = "Generated speech"
    case studio = "Studio audio"
}

struct APICostEntry: Identifiable, Codable, Sendable {
    var id = UUID()
    var date = Date()
    let title: String
    let cost: APICost
}

@MainActor
final class APICostHistory: ObservableObject {
    static let shared = APICostHistory()
    static var current: APICostHistory { APICostTracking.history ?? shared }

    struct Activity: Codable {
        var total = APICost()
        var recent: [APICostEntry] = []
    }

    @Published private(set) var activities: [APICostActivity: Activity]
    private let defaults: UserDefaults
    private let key = "peril.apiCostHistory.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        activities = defaults.data(forKey: key).flatMap {
            try? JSONDecoder().decode([APICostActivity: Activity].self, from: $0)
        } ?? [:]
    }

    func record(_ entry: APICostEntry, activity: APICostActivity) {
        var summary = activities[activity, default: Activity()]
        summary.total.add(entry.cost)
        summary.recent = Array(([entry] + summary.recent).prefix(15))
        activities[activity] = summary
        if let data = try? JSONEncoder().encode(activities) {
            defaults.set(data, forKey: key)
        }
    }
}

enum APICostTracking {
    final class Meter: Sendable {
        let activity: APICostActivity
        private let cost = OSAllocatedUnfairLock(initialState: APICost())

        init(activity: APICostActivity) { self.activity = activity }

        func add(_ usage: APICost) { cost.withLock { $0.add(usage) } }
        var snapshot: APICost { cost.withLock { $0 } }
    }

    @TaskLocal static var meter: Meter?
    @TaskLocal static var history: APICostHistory?

    /// Child tasks inherit the meter. A series can give each board its own subtotal
    /// while recording only the combined series total in history.
    static func track<T>(
        _ activity: APICostActivity,
        title: String,
        separate: Bool = false,
        recordFree: Bool = true,
        isolation: isolated (any Actor)? = #isolation,
        operation: () async throws -> T
    ) async rethrows -> T {
        let parent = meter?.activity == activity ? meter : nil
        if parent != nil && !separate { return try await operation() }

        let current = Meter(activity: activity)
        do {
            let result = try await $meter.withValue(current, operation: operation)
            let snapshot = current.snapshot
            if recordFree || snapshot != APICost() {
                await finish(snapshot, parent: parent, activity: activity, title: title)
            }
            return result
        } catch {
            let snapshot = current.snapshot
            if snapshot != APICost() {
                await finish(snapshot, parent: parent, activity: activity, title: "\(title) (incomplete)")
            }
            throw error
        }
    }

    private static func finish(_ cost: APICost, parent: Meter?, activity: APICostActivity, title: String) async {
        if let parent {
            parent.add(cost)
        } else {
            await APICostHistory.current.record(APICostEntry(title: title, cost: cost), activity: activity)
        }
    }
}
