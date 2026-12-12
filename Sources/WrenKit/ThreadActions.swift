import Foundation

/// What Thread/act can do besides moving to a tab: Wren's mute, merge and "remind me if no reply".
public enum ThreadAction: Equatable, Sendable {
    case pin, unpin, mute, unmute, merge, cancelFollowUp
    case followUp(Date)

    var json: JSON {
        switch self {
        case .pin: ["type": "pin"]
        case .unpin: ["type": "unpin"]
        case .mute: ["type": "mute"]
        case .unmute: ["type": "unmute"]
        case .merge: ["type": "merge"]
        case .cancelFollowUp: ["type": "cancelFollowUp"]
        case .followUp(let at): ["type": "followUp", "at": .string(utcDate(at))]
        }
    }
}

/// The times of "Remind Me If No Reply": 8:00 local, as the web's.
public enum FollowUpTime {
    public static func choices(now: Date = .now, calendar: Calendar = .current) -> [(title: String, date: Date)] {
        func at(_ days: Int) -> Date {
            let day = calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now))!
            return calendar.date(bySettingHour: 8, minute: 0, second: 0, of: day)!
        }
        return [("Tomorrow", at(1)), ("In 3 Days", at(3)), ("In a Week", at(7))]
    }
}

extension JMAPClient {
    /// Run a conversation action on conversations (Thread/act); needs Feature.threadActions.
    public func threadAct(_ action: ThreadAction, threads: [String], account: String) async throws {
        guard !threads.isEmpty else { return }
        _ = try await call([("Thread/act", [
            "accountId": .string(account), "threadIds": .array(threads.map(JSON.string)), "action": action.json,
        ])])
    }
}
