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
    var temperatures: [HIDSensors.Reading] = []
    var watts: Double? {
        guard let voltage, let current else { return nil }
        return voltage * current
    }
    init(_ readings: [HIDSensors.Reading] = [], connected: Bool = false) {
        temperatures = readings.filter { $0.usage == 5 }.sorted {
            if $0.key != $1.key { return $0.key < $1.key }
            if $0.name != $1.name { return $0.name < $1.name }
            return $0.id < $1.id
        }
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

struct TemperatureSnapshot: Identifiable, Codable {
    var reading: HIDSensors.Reading
    var lastSeen: Date
    var available: Bool
    var id: String { reading.identity }
}

struct TemperatureCatalog {
    private(set) var sensors: [TemperatureSnapshot] = []
    init(previous:[TemperatureSnapshot] = []) {
        sensors = previous.map { TemperatureSnapshot(reading:$0.reading,lastSeen:$0.lastSeen,available:false) }
    }
    mutating func update(_ readings:[HIDSensors.Reading], at time:Date) {
        var byID = Dictionary(uniqueKeysWithValues:sensors.map { ($0.id,$0) })
        for id in byID.keys { byID[id]?.available = false }
        for reading in readings where reading.usage == 5 {
            byID[reading.identity] = TemperatureSnapshot(reading:reading,lastSeen:time,available:true)
        }
        sensors = byID.values.sorted {
            if $0.reading.key != $1.reading.key { return $0.reading.key < $1.reading.key }
            if $0.reading.name != $1.reading.name { return $0.reading.name < $1.reading.name }
            return $0.id < $1.id
        }
    }
}

@MainActor final class Meter: ObservableObject {
    private let source = HIDSensors()
    @Published var sample = Sample()
    @Published var temperatureCatalog = TemperatureCatalog()
    @Published var history = [Sample]()
    @Published var status = "正在检测"
    @Published var level = ""
    private var total = 0.0
    private var count = 0
    private var lastTemperatureSave = Date.distantPast
    private static let temperatureCacheKey = "temperatureSensorCacheV1"
    @Published var peak: Double?
    init() {
        if let data = UserDefaults.standard.data(forKey:Self.temperatureCacheKey),
           let previous = try? JSONDecoder().decode([TemperatureSnapshot].self,from:data) {
            temperatureCatalog = TemperatureCatalog(previous:previous)
        }
    }
    func persistTemperatures() {
        guard !temperatureCatalog.sensors.isEmpty,
              let data = try? JSONEncoder().encode(temperatureCatalog.sensors) else { return }
        UserDefaults.standard.set(data,forKey:Self.temperatureCacheKey)
        lastTemperatureSave = Date()
    }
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
        temperatureCatalog.update(next.temperatures,at:next.id)
        if next.id.timeIntervalSince(lastTemperatureSave) >= 15 { persistTemperatures() }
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
            let temperatures = next.temperatures.map { "\($0.id) | \($0.key) | \($0.name) | \($0.formatted)" }.joined(separator:"\n")
            let info = "V=\(String(describing: next.voltage)) A=\(String(describing: next.current)) W=\(String(describing: next.watts)) battery=\(String(describing: next.battery)) temp=\(String(describing: next.temp))\n\(temperatures)"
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
    var body: some Scene { WindowGroup { RootView().preferredColorScheme(.dark) } }
}

struct RootView: View {
    @StateObject private var m = Meter()
    @Environment(\.scenePhase) var phase
    @StateObject private var live = Live()
    @State private var awake = false
    var body: some View {
        TabView {
            Dashboard(m:m,live:live,awake:$awake)
                .tabItem { Label("充电",systemImage:"bolt.fill") }
            Temperatures(m:m)
                .tabItem { Label("温度",systemImage:"thermometer.medium") }
        }
        .tint(Color(red:0.35,green:0.96,blue:0.76))
        .task(id:phase) { if phase == .active { await m.watch(live) } }
        .onChange(of:phase) { _,newPhase in if newPhase != .active { m.persistTemperatures() } }
        .onChange(of:awake && phase == .active) { _,enabled in UIApplication.shared.isIdleTimerDisabled = enabled }
    }
}

struct Dashboard: View {
    @ObservedObject var m: Meter
    @ObservedObject var live: Live
    @Binding var awake: Bool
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
        .confirmationDialog("清除本次统计？",isPresented:$reset) { Button("清除曲线和统计",role:.destructive){ m.clear() } }
    }
}

struct TemperatureSelection: Identifiable {
    let id: String
}

struct Temperatures: View {
    @ObservedObject var m: Meter
    @AppStorage("temperatureFavoritesV1") private var favoritesJSON = "[]"
    @AppStorage("temperatureGroupsV1") private var groupsJSON = "{}"
    @State private var selected: TemperatureSelection?
    private let mint = Color(red:0.35,green:0.96,blue:0.76)

    private var favorites: Set<String> {
        Set((try? JSONDecoder().decode([String].self,from:Data(favoritesJSON.utf8))) ?? [])
    }
    private var groups: [String:Bool] {
        (try? JSONDecoder().decode([String:Bool].self,from:Data(groupsJSON.utf8))) ?? [:]
    }
    private func toggleFavorite(_ id:String) {
        var updated = favorites
        if updated.contains(id) { updated.remove(id) } else { updated.insert(id) }
        if let data = try? JSONEncoder().encode(updated.sorted()), let value = String(data:data,encoding:.utf8) { favoritesJSON = value }
    }
    private func isOpen(_ group:TemperatureGroup) -> Bool {
        groups[group.rawValue] ?? (group == .battery || group == .charging)
    }
    private func toggleGroup(_ group:TemperatureGroup) {
        var updated = groups
        updated[group.rawValue] = !isOpen(group)
        if let data = try? JSONEncoder().encode(updated), let value = String(data:data,encoding:.utf8) { groupsJSON = value }
    }
    private func sensorRow(_ sensor:TemperatureSnapshot) -> some View {
        HStack(alignment:.center,spacing:12) {
            Button { selected = TemperatureSelection(id:sensor.id) } label: {
                HStack(alignment:.center,spacing:10) {
                    VStack(alignment:.leading,spacing:5) {
                        Text(sensor.reading.chineseTemperatureName)
                            .font(.subheadline.weight(.semibold)).frame(maxWidth:.infinity,alignment:.leading)
                        Text(sensor.reading.key.isEmpty ? sensor.reading.name : "\(sensor.reading.key) · \(sensor.reading.name)")
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        if !sensor.available {
                            Text("暂不可用 · 上次 \(sensor.lastSeen.formatted(date:.abbreviated,time:.shortened))")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    if sensor.available {
                        Text(String(format:"%.1f °C",sensor.reading.value))
                            .font(.system(.body,design:.rounded,weight:.semibold)).monospacedDigit().foregroundStyle(mint)
                    } else {
                        Text("—").foregroundStyle(.secondary)
                    }
                    Image(systemName:"chevron.right").font(.caption).foregroundStyle(.tertiary)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain)
            Button { toggleFavorite(sensor.id) } label: {
                Image(systemName:favorites.contains(sensor.id) ? "star.fill" : "star")
                    .foregroundStyle(favorites.contains(sensor.id) ? mint : Color.secondary)
                    .frame(width:32,height:44)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain)
                .accessibilityLabel(favorites.contains(sensor.id) ? "取消收藏\(sensor.reading.chineseTemperatureName)" : "收藏\(sensor.reading.chineseTemperatureName)")
        }.panel()
    }
    var body: some View {
        let sensors = m.temperatureCatalog.sensors
        let favoriteSensors = sensors.filter { favorites.contains($0.id) }
        ScrollView {
            VStack(alignment:.leading,spacing:16) {
                Label("温度传感器",systemImage:"thermometer.medium").font(.title2.bold())
                Text("前台每秒更新 · \(sensors.filter(\.available).count) 个可读取 · 点击星标收藏")
                    .font(.subheadline).foregroundStyle(.secondary)
                if sensors.isEmpty {
                    VStack(spacing:10) {
                        Image(systemName:"thermometer.medium.slash").font(.title).foregroundStyle(.secondary)
                        Text("暂时没有可用的温度读数").font(.headline)
                        Text("实际可读取的传感器取决于设备和系统。")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.frame(maxWidth:.infinity).padding(.vertical,24).panel()
                } else {
                    LazyVStack(alignment:.leading,spacing:16) {
                        if !favoriteSensors.isEmpty {
                            VStack(alignment:.leading,spacing:10) {
                                Label("我的收藏",systemImage:"star.fill").font(.headline).foregroundStyle(mint).padding(.horizontal,4)
                                ForEach(favoriteSensors) { sensor in sensorRow(sensor) }
                            }
                        }
                        ForEach(TemperatureGroup.allCases) { group in
                            let items = sensors.filter { $0.reading.temperatureGroup == group }
                            if !items.isEmpty {
                                VStack(alignment:.leading,spacing:10) {
                                    Button { toggleGroup(group) } label: {
                                        HStack {
                                            Text(group.rawValue).font(.headline)
                                            Spacer()
                                            Text("\(items.count) 项").font(.caption).foregroundStyle(.secondary)
                                            Image(systemName:isOpen(group) ? "chevron.up" : "chevron.down")
                                                .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                        }.contentShape(Rectangle()).padding(.vertical,8)
                                    }.buttonStyle(.plain).padding(.horizontal,4)
                                        .accessibilityLabel("\(group.rawValue)，\(items.count) 项，\(isOpen(group) ? "已展开" : "已收起")")
                                    if isOpen(group) {
                                        ForEach(items) { sensor in sensorRow(sensor) }
                                    }
                                }
                            }
                        }
                    }
                }
                Text("中文说明和分组依据原始名称推测。相同测温点可能由多个服务报告，部分读数可能是固定值。")
                    .font(.footnote).foregroundStyle(.secondary)
            }.padding(18)
        }.background(Color(red:0.035,green:0.06,blue:0.075))
        .sheet(item:$selected) { selection in
            TemperatureDetails(m:m,sensorID:selection.id)
        }
    }
}

struct TemperatureDetails: View {
    @ObservedObject var m: Meter
    let sensorID: String
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        NavigationStack {
            Group {
            if let sensor = m.temperatureCatalog.sensors.first(where: { $0.id == sensorID }) {
                ScrollView {
                VStack(alignment:.leading,spacing:18) {
                    VStack(alignment:.leading,spacing:8) {
                        Text(sensor.reading.chineseTemperatureName).font(.title3.bold())
                        if sensor.available {
                            Text(String(format:"%.1f °C",sensor.reading.value)).font(.largeTitle.bold()).monospacedDigit()
                        } else {
                            Text("暂不可用").font(.title2.bold()).foregroundStyle(.secondary)
                            Text(String(format:"上次读数 %.1f °C",sensor.reading.value)).foregroundStyle(.secondary)
                        }
                    }
                    VStack(alignment:.leading,spacing:12) {
                        LabeledContent("原始名称",value:sensor.reading.name.isEmpty ? "未知" : sensor.reading.name)
                        LabeledContent("传感器标识",value:sensor.reading.key.isEmpty ? "未知" : sensor.reading.key)
                        LabeledContent("上次更新",value:sensor.lastSeen.formatted(date:.abbreviated,time:.standard))
                    }.font(.subheadline).textSelection(.enabled)
                    Text(sensor.reading.temperatureDescription).font(.body)
                    Text("温度来自非公开传感器接口，数据可能因设备和系统版本变化。不要将未确认的测温点当作其他硬件的温度。")
                        .font(.footnote).foregroundStyle(.secondary)
                }.frame(maxWidth:.infinity,alignment:.leading).padding(20)
                }
            }
            }.navigationTitle("传感器详情").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
        }
        .presentationDetents([.medium,.large])
    }
}
extension View {
    func panel() -> some View { padding(18).background(.white.opacity(0.065),in:RoundedRectangle(cornerRadius:22)) }
}
