import Foundation

enum TemperatureGroup: String, CaseIterable, Identifiable {
    case battery = "电池"
    case charging = "充电相关"
    case flash = "闪存"
    case powerDie = "电源管理芯片"
    case powerOther = "电源管理其他传感器"
    case haptics = "触感反馈"
    case other = "其他"
    var id: String { rawValue }
}

/// Reads Apple's vendor power and temperature sensors through the private
/// `IOHIDEventSystemClient` API. A sandboxed app can create one client and copy sensor
/// events from it; additional clients in the same process return NaN, so a single
/// instance is created once and reused.
///
/// Each service is an `AppleSMCKeysEndpoint` whose `LocationID` is the four-letter SMC key
/// in ASCII (0x49513075 = "IQ0u"). Keys are the stable identifier: product names repeat
/// across different keys ("PMU tdie1" is both TP1b and TP1l), and iOS 27 publishes every key
/// through two services.
///
/// Keys the app uses (usage 2 = current in A, 3 = voltage in V, 5 = temperature in °C):
///   VQ0u / IQ0u   USB-C input voltage / current ("Charger")
///   VQ1u          wireless input rail voltage
///   IQ0B          charge current into the battery; reads 0 on battery power
///   VQ0l, VP0u    battery-side voltages
///   TG0B/C/H/V    the four "gas gauge battery" temperatures
final class HIDSensors {
    struct Reading: Identifiable, Codable {
        let id: Int
        let name: String
        /// SMC key from the service's LocationID, e.g. "IQ0u". Empty when not published.
        let key: String
        /// HID usage: 2 = current (A), 3 = voltage (V), 5 = temperature (°C).
        let usage: Int
        let value: Double
        /// Stable within a device when the same sensor services are enumerated again.
        let identity: String

        init(id:Int, name:String, key:String, usage:Int, value:Double, identity:String? = nil) {
            self.id = id
            self.name = name
            self.key = key
            self.usage = usage
            self.value = value
            self.identity = identity ?? Self.identity(name:name,key:key,usage:usage,ordinal:id)
        }

        static func identity(name:String,key:String,usage:Int,ordinal:Int) -> String {
            "\(usage)|\(key.utf8.count):\(key)|\(name.utf8.count):\(name)|\(ordinal)"
        }

        var temperatureGroup: TemperatureGroup {
            if name == "gas gauge battery" { return .battery }
            if name.hasPrefix("Charger ") { return .charging }
            if name == "NAND CH0 temp" { return .flash }
            if name.hasPrefix("PMU tdie") { return .powerDie }
            if name.hasPrefix("PMU ") { return .powerOther }
            if name == "AppleHapticsSupportTemperatureReporter" { return .haptics }
            return .other
        }

        var chineseTemperatureName: String {
            if name == "gas gauge battery" { return "电池电量计温度" }
            if name == "NAND CH0 temp" { return "闪存通道 0 温度" }
            if name.hasPrefix("PMU tdie") { return "电源管理芯片温度 \(name.dropFirst(8))" }
            if name.hasPrefix("PMU tdev") { return "电源管理传感器 tdev\(name.dropFirst(8))" }
            if name == "PMU tcal" { return "电源管理传感器 tcal" }
            if name.hasPrefix("Charger ") { return "充电相关温度传感器" }
            if name == "AppleHapticsSupportTemperatureReporter" { return "触感反馈温度报告" }
            return "其他温度传感器"
        }

        var temperatureDescription: String {
            switch temperatureGroup {
            case .battery: return "名称显示它与电池电量计有关。不同测温点的具体位置和含义没有公开说明。"
            case .charging: return "名称显示它与充电相关；不能据此判断为外部充电器的温度。"
            case .flash: return "名称显示它与闪存通道有关，具体测温位置没有公开说明。"
            case .powerDie: return "名称显示它与电源管理芯片有关，具体芯片和测温位置没有公开说明。"
            case .powerOther:
                if name == "PMU tcal" { return "名称中的 tcal 可能代表参考或校准数据，不一定是实时温度，具体含义未知。" }
                return "名称显示它与电源管理有关，具体测温位置和用途没有公开说明。"
            case .haptics: return "名称显示它与触感反馈温度报告有关，具体测温位置没有公开说明。"
            case .other: return "暂未识别该传感器的用途或具体测温位置。"
            }
        }

        var formatted: String {
            switch usage {
            case 2: return String(format: "%.3f A", value)
            case 3: return String(format: "%.3f V", value)
            case 5: return Formatting.temperature(value)
            default: return String(format: "%.3f", value)
            }
        }
    }

    private typealias CreateFn = @convention(c) (CFAllocator?) -> Unmanaged<CFTypeRef>?
    private typealias SetMatchingFn = @convention(c) (CFTypeRef, CFDictionary) -> Void
    private typealias CopyServicesFn = @convention(c) (CFTypeRef) -> Unmanaged<CFArray>?
    private typealias CopyPropertyFn = @convention(c) (CFTypeRef, CFString) -> Unmanaged<CFTypeRef>?
    private typealias CopyEventFn = @convention(c) (CFTypeRef, Int64, Int32, Int64) -> Unmanaged<CFTypeRef>?
    private typealias GetFloatFn = @convention(c) (CFTypeRef, Int32) -> Double

    private static let powerEventType: Int64 = 25        // kIOHIDEventTypePower
    private static let temperatureEventType: Int64 = 15  // kIOHIDEventTypeTemperature

    private struct Service {
        let ref: CFTypeRef
        let name: String
        let key: String
        let usage: Int
        let eventType: Int64
    }

    private let client: CFTypeRef
    private let setMatching: SetMatchingFn
    private let copyServices: CopyServicesFn
    private let copyProperty: CopyPropertyFn
    private let copyEvent: CopyEventFn
    private let getFloat: GetFloatFn
    private var services: [Service] = []

    init?() {
        guard let handle = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_NOW) else { return nil }
        func sym<T>(_ name: String, _ type: T.Type) -> T? {
            guard let p = dlsym(handle, name) else { return nil }
            return unsafeBitCast(p, to: type)
        }
        guard let create = sym("IOHIDEventSystemClientCreate", CreateFn.self),
              let setMatching = sym("IOHIDEventSystemClientSetMatching", SetMatchingFn.self),
              let copyServices = sym("IOHIDEventSystemClientCopyServices", CopyServicesFn.self),
              let copyProperty = sym("IOHIDServiceClientCopyProperty", CopyPropertyFn.self),
              let copyEvent = sym("IOHIDServiceClientCopyEvent", CopyEventFn.self),
              let getFloat = sym("IOHIDEventGetFloatValue", GetFloatFn.self),
              let client = create(kCFAllocatorDefault)?.takeRetainedValue()
        else { return nil }
        self.client = client
        self.setMatching = setMatching
        self.copyServices = copyServices
        self.copyProperty = copyProperty
        self.copyEvent = copyEvent
        self.getFloat = getFloat
        rescan()
    }

    /// Re-enumerates sensor services. Cheap enough to call occasionally.
    func rescan() {
        var found: [Service] = []
        // Apple vendor power sensors (usage page 0xff08): usage 2 = current, 3 = voltage.
        found += discover(matching: ["PrimaryUsagePage": 0xff08], eventType: Self.powerEventType)
        // Temperature sensors: usage page 0xff00, usage 5.
        found += discover(matching: ["PrimaryUsagePage": 0xff00, "PrimaryUsage": 5], eventType: Self.temperatureEventType)
        services = found
    }

    var isEmpty: Bool { services.isEmpty }

    private func discover(matching: [String: Any], eventType: Int64) -> [Service] {
        setMatching(client, matching as CFDictionary)
        let refs = copyServices(client)?.takeRetainedValue() as? [CFTypeRef] ?? []
        return refs.map { ref in
            let name = copyProperty(ref, "Product" as CFString)?.takeRetainedValue() as? String ?? "?"
            let usage = (copyProperty(ref, "PrimaryUsage" as CFString)?.takeRetainedValue() as? NSNumber)?.intValue ?? 0
            let location = (copyProperty(ref, "LocationID" as CFString)?.takeRetainedValue() as? NSNumber)?.uint32Value ?? 0
            return Service(ref: ref, name: name, key: Self.smcKey(location), usage: usage, eventType: eventType)
        }
    }

    /// Four-character SMC key from a LocationID, or "" when it is not printable ASCII.
    private static func smcKey(_ location: UInt32) -> String {
        let bytes = withUnsafeBytes(of: location.bigEndian) { Array($0) }
        guard location != 0, bytes.allSatisfy({ (32...126).contains($0) }) else { return "" }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Current keys averaged over several reads per refresh. Each read returns a fresh sample, and
    /// on an 18 Pro Max reads 2 ms apart vary by up to 10 % (IQ0B) while charging. In a 90 s test,
    /// four reads halved the tick-to-tick spread of battery watts; voltages barely vary.
    private static let oversampledKeys: Set<String> = ["IQ0u", "IQ0B"]
    private static let oversampleCount = 4

    private func sample(_ service: Service) -> Double? {
        guard let event = copyEvent(service.ref, service.eventType, 0, 0)?.takeRetainedValue() else { return nil }
        return getFloat(event, Int32(service.eventType << 16))
    }

    /// Current values of every discovered sensor. Sensors that return NaN are skipped.
    func read() -> [Reading] {
        var ordinals: [String:Int] = [:]
        return services.enumerated().compactMap { index, service in
            let base = Reading.identity(name:service.name,key:service.key,usage:service.usage,ordinal:0)
            let ordinal = ordinals[base,default:0]
            ordinals[base] = ordinal + 1
            let identity = Reading.identity(name:service.name,key:service.key,usage:service.usage,ordinal:ordinal)
            let count = Self.oversampledKeys.contains(service.key) ? Self.oversampleCount : 1
            let samples = (0..<count).compactMap { _ in sample(service) }.filter(\.isFinite)
            guard !samples.isEmpty else { return nil }
            let value = samples.reduce(0, +) / Double(samples.count)
            // On iOS 27 several PMU rail keys (IP3l, IP5l, VP0b, VP2l, ...) read between 14,800 and
            // 16,450, or below -17,000, on every sample. No current, voltage, or temperature here is that large.
            guard value.isFinite, abs(value) < 1000 else { return nil }
            return Reading(id:index,name:service.name,key:service.key,usage:service.usage,value:value,identity:identity)
        }
    }
}
