import WidgetKit
import SwiftUI
import ActivityKit

@main struct PowerWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PowerActivity.self) { context in
            let s = context.state
            HStack {
                Image(systemName:"bolt.circle.fill").font(.largeTitle).foregroundStyle(.mint)
                VStack(alignment:.leading) {
                    Text(s.label).font(.headline)
                    Text((context.isStale ? "上次采样 " : "采样 ") + s.time.formatted(date:.omitted,time:.standard) + "  ·  " + s.level).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(s.display).font(.title2.bold()).monospacedDigit().foregroundStyle(context.isStale ? Color.secondary : .mint)
            }.padding().activityBackgroundTint(.black).environment(\.colorScheme,.dark)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) { Label(s.label,systemImage:"bolt.fill").font(.caption).foregroundStyle(.mint) }
                DynamicIslandExpandedRegion(.trailing) { Text(s.level).font(.headline) }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Text(s.display).font(.title.bold()).monospacedDigit()
                        Spacer()
                        Text(context.isStale ? "上次采样" : "采样时间")
                        Text(s.time.formatted(date:.omitted,time:.standard))
                    }.font(.caption).padding(.horizontal,6)
                }
            } compactLeading: {
                Image(systemName:context.isStale ? "clock" : "bolt.fill").foregroundStyle(.mint)
            } compactTrailing: {
                Text(context.isStale ? "已暂停" : s.display).font(.caption.bold()).monospacedDigit()
            } minimal: {
                Image(systemName:context.isStale ? "clock" : "bolt.fill").foregroundStyle(.mint)
            }.keylineTint(.mint)
        }
    }
}
