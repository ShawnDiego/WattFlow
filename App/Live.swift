import ActivityKit
import SwiftUI

@MainActor final class Live: ObservableObject {
    typealias Session = Activity<PowerActivity>
    @Published var active = false
    @Published var error: String?
    private var session: Session?
    private var last = Date.distantPast
    func sync() {
        session = Session.activities.first { $0.activityState == .active || $0.activityState == .stale }
        active = session != nil
        last = .distantPast
    }
    private func content(_ m: Meter) -> ActivityContent<PowerActivity.ContentState> {
        let s = m.sample
        return ActivityContent(state:.init(watts:s.plotted,label:s.title,level:m.level,time:s.id),staleDate:s.id.addingTimeInterval(12))
    }
    func toggle(_ m: Meter) {
        sync()
        error = nil
        if let old = session {
            session = nil
            active = false
            Task { await old.end(nil,dismissalPolicy:.immediate) }
            return
        }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            error = "请在系统设置中允许「充电功率」使用实时活动。"
            return
        }
        do {
            session = try Session.request(attributes:PowerActivity(),content:content(m),pushType:nil)
            active = true
            last = m.sample.id
        } catch { self.error = error.localizedDescription }
    }
    func update(_ m: Meter) async {
        guard let current = session else { return }
        guard [.active,.stale].contains(current.activityState) else { sync(); return }
        guard m.sample.id.timeIntervalSince(last) >= 3 || current.content.state.label != m.sample.title else { return }
        last = m.sample.id
        await current.update(content(m))
    }
}
