import ActivityKit
import Foundation

struct PowerActivity: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        let watts: Double?
        let label: String
        let level: String
        let time: Date
        var display: String { watts.map { String(format: "%.1f W", $0) } ?? "—" }
    }
}
