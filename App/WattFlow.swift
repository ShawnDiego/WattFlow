import SwiftUI
import Charts

struct Sample: Identifiable {
    let id = Date()
    var voltage: Double?
    var current: Double?
    var battery: Double?
    var wirelessV: Double?
    var cellV: Double?
    var cellA: Double?
    var useCell = false
    var plotted: Double? { useCell ? battery : watts }
    var title: String { useCell ? (wirelessV == nil ? "电池充入" : "无线充电 · 电池充入") : "USB-C 输入" }
    var temp: Double?
    var watts: Double? {
        guard let voltage, let current else { return nil }
        return voltage * current
    }
    init(_ readings: [HIDSensors.Reading] = [], connected: Bool = false) {
        func value(_ key: String, _ range: ClosedRange<Double>) -> Double? {
            let a = readings.filter { ($0.key == key || ($0.key.isEmpty && $0.name.hasSuffix(" "+key))) && range.contains($0.value) }.map(\.value)
            return a.isEmpty ? nil : a.reduce(0,+) / Double(a.count)
        }
        voltage = value("VQ0u", 1...24)
        if voltage != nil { current = value("IQ0u", 0...6) }
        wirelessV = value("VQ1u", 1...24)
        useCell = voltage == nil && (connected || wirelessV != nil)
        cellV = value("VQ0l", 2...5) ?? value("VP0u", 2...5)
        if connected || useCell {
            cellA = value("IQ0B", 0...14)
            if let v = cellV, let i = cellA { battery = v*i }
        }
        let temps = ["TG0B","TG0C","TG0H","TG0V"].compactMap { value($0, -20...75) }.sorted()
        if !temps.isEmpty { temp = (temps[(temps.count-1)/2]+temps[temps.count/2])/2 }
    }
}

@MainActor final class Meter: ObservableObject {
    private let source = HIDSensors()
    @Published var sample = Sample()
    @Published var history = [Sample]()
    @Published var status = "正在检测"
    @Published var level = ""
    private var total = 0.0
    private var count = 0
    @Published var peak: Double?
    var average: Double? { count > 0 ? total/Double(count) : nil }
    func clear() {
        history.removeAll()
        peak = nil
        count = 0
        total = 0
    }
    func tick() {
        let device = UIDevice.current
        device.isBatteryMonitoringEnabled = true
        let state = device.batteryState
        let plugged = state == .charging || state == .full
        level = device.batteryLevel < 0 ? "" : "\(Int(round(device.batteryLevel*100)))%"
        let next = Sample(source?.read() ?? [], connected: plugged)
        if next.title != sample.title || (next.voltage != nil && sample.voltage == nil) { clear() }
        sample = next
        status = state == .full ? "已充满" : state == .charging ? "充电中" : state == .unplugged ? "使用电池" : "状态未知"
        if let w = next.plotted {
            peak = max(peak ?? 0,w)
            total += w
            count += 1
            history.append(next)
        }
        history.removeAll { next.id.timeIntervalSince($0.id) > 120 }
        #if !targetEnvironment(simulator)
        if ProcessInfo.processInfo.arguments.contains("-verify") {
            let info = "V=\(String(describing: next.voltage)) A=\(String(describing: next.current)) W=\(String(describing: next.watts)) battery=\(String(describing: next.battery)) temp=\(String(describing: next.temp))"
            try? info.write(to: URL.documentsDirectory.appending(path:"check.txt"), atomically:true, encoding:.utf8)
        }
        #endif
    }
    func watch(_ live: Live) async {
        live.sync()
        source?.rescan()
        while !Task.isCancelled {
            tick()
            #if targetEnvironment(simulator)
            if !live.active && ProcessInfo.processInfo.arguments.contains("-testLive") { live.toggle(self) }
            #endif
            await live.update(self)
            try? await Task.sleep(for:.seconds(1))
        }
    }
}

@main struct WattFlowApp: App {
    var body: some Scene { WindowGroup { Dashboard().preferredColorScheme(.dark) } }
}

struct Dashboard: View {
    @StateObject private var m = Meter()
    @Environment(\.scenePhase) var phase
    @StateObject private var live = Live()
    @State private var awake = false
    @State private var reset = false
    let mint = Color(red:0.35,green:0.96,blue:0.76)
    func number(_ n:Double?) -> String { n.map { String(format:"%.2f",$0) } ?? "—" }
    func stat(_ title:String,_ n:Double?,_ unit:String) -> some View {
        VStack(alignment:.leading,spacing:6) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(alignment:.firstTextBaseline,spacing:4) {
                Text(number(n)).font(.system(size:22,weight:.semibold,design:.rounded)).monospacedDigit()
                Text(unit).font(.caption).foregroundStyle(.secondary)
            }.lineLimit(1).minimumScaleFactor(0.7)
        }.frame(maxWidth:.infinity,alignment:.leading)
    }
    var graph: some View {
        VStack(spacing:18) {
            HStack {
                Text(m.sample.useCell ? "电池充入功率" : "输入功率").bold()
                Spacer()
                Text("最近 2 分钟 · W").font(.caption).foregroundStyle(.secondary)
            }
            Chart(m.history) { point in
                if let w = point.plotted {
                    AreaMark(x:.value("时间",point.id),y:.value("功率",w)).foregroundStyle(LinearGradient(colors:[mint.opacity(0.3),.clear],startPoint:.top,endPoint:.bottom))
                    LineMark(x:.value("时间",point.id),y:.value("功率",w)).foregroundStyle(mint)
                }
            }
            .chartXScale(domain:m.sample.id.addingTimeInterval(-120)...m.sample.id)
            .chartYScale(domain:0...max(5,ceil((m.history.compactMap(\.plotted).max() ?? 0)/5)*5))
            .chartXAxis(.hidden).frame(height:112)
            .overlay { if m.history.isEmpty { Text("等待功率数据").font(.caption).foregroundStyle(.secondary) } }
            HStack {
                stat("峰值",m.peak,"W")
                stat("平均",m.average,"W")
                Button("重置") { reset = true }.font(.subheadline).tint(mint).disabled(m.peak == nil)
            }
        }.panel()
    }
    var body: some View {
        ScrollView {
            VStack(spacing:16) {
                HStack {
                    Label("充电功率",systemImage:"bolt.fill").font(.title2.bold())
                    Spacer()
                    Text(m.status+"  "+m.level).font(.subheadline).foregroundStyle(mint)
                }
                VStack(spacing:12) {
                    Text(m.sample.title).font(.subheadline).foregroundStyle(.secondary)
                    HStack(alignment:.firstTextBaseline,spacing:8) {
                        Text(number(m.sample.plotted)).font(.system(size:72,weight:.semibold,design:.rounded)).monospacedDigit().minimumScaleFactor(0.6).lineLimit(1)
                        Text("W").font(.title2.bold())
                    }.foregroundStyle(mint)
                    if m.sample.useCell {
                        HStack { stat("电池电压",m.sample.cellV,"V"); stat("充入电流",m.sample.cellA,"A") }
                        Text("显示电池端充入功率，充电器输出功率未知。").font(.caption).foregroundStyle(.secondary)
                    } else { HStack { stat("输入电压",m.sample.voltage,"V"); stat("输入电流",m.sample.current,"A") } }
                }.panel()
                HStack { stat(m.sample.useCell ? "无线接收电压" : "电池充入",m.sample.useCell ? m.sample.wirelessV : m.sample.battery,m.sample.useCell ? "V" : "W"); stat("电池温度",m.sample.temp,"°C") }.panel()
                VStack(alignment:.leading,spacing:8) {
                    Toggle("灵动岛与锁屏实时活动",isOn:Binding(get:{live.active},set:{ _ in live.toggle(m) })).tint(mint)
                    Text(live.error ?? "前台约每 3 秒更新。锁屏或切到后台后保留上次采样，回到应用恢复。").font(.caption).foregroundStyle(.secondary)
                }.panel()
                graph
                Toggle("前台保持亮屏",isOn:$awake).tint(mint).panel()
                Text("前台每秒采样，重新接入 USB-C 时重置统计。输入功率由手机端电压和电流计算，电池充入功率单独测算。无线充电时显示电池端功率。切换数据来源会重置统计。")
                    .font(.footnote).foregroundStyle(.secondary).frame(maxWidth:.infinity,alignment:.leading)
            }.padding(18)
        }.background(Color(red:0.035,green:0.06,blue:0.075))
        .task(id:phase) { if phase == .active { await m.watch(live) } }
        .onChange(of:awake && phase == .active) { _,enabled in UIApplication.shared.isIdleTimerDisabled = enabled }
        .confirmationDialog("清除本次统计？",isPresented:$reset) { Button("清除曲线和统计",role:.destructive){ m.clear() } }
    }
}
extension View {
    func panel() -> some View { padding(18).background(.white.opacity(0.065),in:RoundedRectangle(cornerRadius:22)) }
}
