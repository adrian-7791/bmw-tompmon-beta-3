import ActivityKit

struct OBDAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var coolant: Int        // -1 = necunoscut, -2 = nesuportat
        var oil: Int
        var trans: Int
        var coolantTarget: Int
        var oilTarget: Int
        var transTarget: Int
        var connected: Bool
    }
    var name: String
}
