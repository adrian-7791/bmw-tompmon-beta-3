import WidgetKit
import SwiftUI
import ActivityKit

let mLight = Color(red: 0.29, green: 0.62, blue: 0.84)
let mBlue = Color(red: 0.21, green: 0.19, blue: 0.54)
let mRed = Color(red: 0.84, green: 0.23, blue: 0.22)

func fmt(_ v: Int) -> String { v == -2 ? "n/a" : (v < 0 ? "--" : "\(v)°") }

struct Stripe: View {
    var body: some View {
        HStack(spacing: 0) { mLight; mBlue; mRed }.frame(height: 5).clipShape(Capsule())
    }
}

struct StatusRow: View {
    let connected: Bool
    let stale: Bool
    var ok: Bool { connected && !stale }
    var text: String { stale ? "Fără date" : (connected ? "Conectat" : "Deconectat") }
    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(ok ? Color.green : Color.red).frame(width: 9, height: 9)
            Text(text).font(.system(size: 12, weight: .semibold)).foregroundColor(.white.opacity(0.85))
            Spacer()
            Text("BMW TempMon").font(.system(size: 11)).foregroundColor(.white.opacity(0.5))
        }
    }
}

struct LiveCol: View {
    let title: String
    let value: Int
    let target: Int
    var progress: Double { value < 0 ? 0 : min(1, Double(value) / Double(max(target, 1))) }
    var body: some View {
        VStack(spacing: 3) {
            Text(fmt(value)).font(.system(size: 24, weight: .heavy, design: .rounded)).foregroundColor(.white)
            ProgressView(value: progress).tint(value >= 0 && value >= target ? Color.green : Color.orange)
            Text(title).font(.system(size: 10, weight: .semibold)).foregroundColor(mLight)
                .lineLimit(1).minimumScaleFactor(0.6)
        }.frame(maxWidth: .infinity)
    }
}

struct LiveRow: View {
    let state: OBDAttributes.ContentState
    var body: some View {
        HStack(spacing: 10) {
            LiveCol(title: "Ulei motor", value: state.oil, target: state.oilTarget)
            LiveCol(title: "Lichid răcire", value: state.coolant, target: state.coolantTarget)
            LiveCol(title: "Ulei transmisie", value: state.trans, target: state.transTarget)
        }
    }
}

struct TempMonLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: OBDAttributes.self) { context in
            VStack(spacing: 8) {
                Stripe()
                StatusRow(connected: context.state.connected, stale: context.isStale)
                LiveRow(state: context.state)
            }
            .padding(12).activityBackgroundTint(.black)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 6) {
                        StatusRow(connected: context.state.connected, stale: context.isStale)
                        LiveRow(state: context.state)
                    }
                }
            } compactLeading: {
                Text(fmt(context.state.oil)).foregroundColor(.white)
            } compactTrailing: {
                Text(fmt(context.state.coolant)).foregroundColor(mLight)
            } minimal: {
                Circle().fill(context.state.connected ? Color.green : Color.red).frame(width: 10, height: 10)
            }
        }
    }
}

@main
struct TempMonBundle: WidgetBundle {
    var body: some Widget {
        TempMonLiveActivity()
    }
}
