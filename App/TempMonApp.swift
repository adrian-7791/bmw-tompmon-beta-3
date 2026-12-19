import SwiftUI

let bmwLight = Color(red: 0.29, green: 0.62, blue: 0.84)
let bmwBlue = Color(red: 0.21, green: 0.19, blue: 0.54)
let bmwRed = Color(red: 0.84, green: 0.23, blue: 0.22)

@main
struct TempMonApp: App {
    var body: some Scene { WindowGroup { ContentView() } }
}

struct MStripe: View {
    var body: some View {
        HStack(spacing: 0) { bmwLight; bmwBlue; bmwRed }.frame(height: 6)
    }
}

// MARK: bara de stare a conexiunii (mereu vizibila)
struct StatusBar: View {
    @ObservedObject var obd: OBDManager
    var color: Color {
        switch obd.conn {
        case .connected: return .green
        case .connecting: return .orange
        case .disconnected: return .red
        }
    }
    var title: String {
        switch obd.conn {
        case .connected: return "Conectat"
        case .connecting: return "Se conectează…"
        case .disconnected: return "Deconectat"
        }
    }
    var body: some View {
        VStack(spacing: 0) {
            MStripe()
            HStack(spacing: 10) {
                Circle().fill(color).frame(width: 12, height: 12)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.subheadline.weight(.semibold)).foregroundColor(.white)
                    Text(obd.statusLine).font(.caption).foregroundColor(.white.opacity(0.6)).lineLimit(2)
                }
                Spacer()
                Button { obd.reconnect() } label: {
                    Image(systemName: "arrow.clockwise").font(.body.weight(.semibold))
                }.foregroundColor(.white.opacity(0.8))
            }
            .padding(.horizontal).padding(.vertical, 8)
            .background(Color(white: 0.1))
        }
    }
}

// MARK: pagina temperaturi
struct TempCard: View {
    let title: String
    let value: Int
    let target: Int
    var text: String { value == -2 ? "n/a" : (value < 0 ? "--" : "\(value)") }
    var done: Bool { value >= 0 && value >= target }
    var progress: Double { value < 0 ? 0 : min(1, Double(value) / Double(max(target, 1))) }
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.footnote.weight(.semibold)).foregroundColor(bmwLight)
                Spacer()
                Text("Țintă \(target)°").font(.caption).foregroundColor(.white.opacity(0.6))
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(text).font(.system(size: 44, weight: .heavy, design: .rounded)).foregroundColor(.white)
                Text("°C").foregroundColor(.white.opacity(0.6))
            }
            ProgressView(value: progress).tint(done ? .green : .orange)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(Color(white: 0.12)).cornerRadius(14)
    }
}

struct TempPage: View {
    @ObservedObject var obd: OBDManager
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("Temperaturi").font(.title2.bold()).foregroundColor(.white)
                Text(obd.warm ? "Motor cald" : "Se așteaptă temperaturile…")
                    .font(.headline).foregroundColor(obd.warm ? .green : .orange)
                TempCard(title: "Ulei motor", value: obd.oil, target: obd.oilTarget)
                TempCard(title: "Lichid răcire", value: obd.coolant, target: obd.coolantTarget)
                TempCard(title: "Ulei transmisie", value: obd.trans, target: obd.transTarget)
                VStack(spacing: 4) {
                    Stepper("Țintă ulei motor: \(obd.oilTarget)°", value: $obd.oilTarget, in: 30...130)
                    Stepper("Țintă lichid răcire: \(obd.coolantTarget)°", value: $obd.coolantTarget, in: 30...120)
                    Stepper("Țintă ulei transmisie: \(obd.transTarget)°", value: $obd.transTarget, in: 20...100)
                }.foregroundColor(.white)
                Button("Pornește Live Activity") { obd.startActivity() }
                    .buttonStyle(.borderedProminent).tint(bmwBlue)
                Text("BMW TempMon · beta 2").font(.caption).foregroundColor(.white.opacity(0.4))
            }
            .padding().padding(.bottom, 34)
        }
        .background(Color.black)
    }
}

// MARK: pagina baterie si presiuni
struct ValueCard: View {
    let title: String
    let value: String
    let unit: String
    let progress: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.footnote.weight(.semibold)).foregroundColor(bmwLight)
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(value).font(.system(size: 44, weight: .heavy, design: .rounded)).foregroundColor(.white)
                Text(unit).foregroundColor(.white.opacity(0.6))
            }
            ProgressView(value: max(0, min(1, progress))).tint(bmwLight)
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(14)
        .background(Color(white: 0.12)).cornerRadius(14)
    }
}

struct ExtraPage: View {
    @ObservedObject var obd: OBDManager
    var volt: String { obd.voltage.map { String(format: "%.1f", $0) } ?? "--" }
    var turbo: String {
        if obd.boostNA { return "n/a" }
        return obd.boost.map { String(format: "%.2f", max(0, $0)) } ?? "--"
    }
    var body: some View {
        ScrollView {
            VStack(spacing: 12) {
                Text("Baterie și presiuni").font(.title2.bold()).foregroundColor(.white)
                ValueCard(title: "Tensiune baterie", value: volt, unit: "V",
                          progress: ((obd.voltage ?? 10) - 10) / 5)
                ValueCard(title: "Presiune ulei", value: "n/a", unit: "bar", progress: 0)
                ValueCard(title: "Presiune turbo (boost)", value: turbo, unit: "bar",
                          progress: max(0, obd.boost ?? 0) / 2)
                Text("Presiunile nu sunt încă configurate. Le căutăm din tabul Terminal.")
                    .font(.footnote).foregroundColor(.white.opacity(0.5)).multilineTextAlignment(.center)
            }
            .padding().padding(.bottom, 34)
        }
        .background(Color.black)
    }
}

// MARK: terminal
struct TerminalView: View {
    @ObservedObject var obd: OBDManager
    @State private var cmd = ""
    var body: some View {
        VStack(spacing: 10) {
            Text("Terminal OBD").font(.title2.bold()).foregroundColor(.white)
            Toggle("Oprește citirea automată", isOn: Binding(get: { obd.paused }, set: { obd.setPaused($0) }))
                .foregroundColor(.white)
            HStack {
                TextField("ex: ATSH6F1", text: $cmd)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled()
                    .textFieldStyle(.roundedBorder)
                Button("Trimite") { obd.sendRaw(cmd); cmd = "" }.disabled(!obd.paused)
            }
            ScrollView {
                Text(obd.terminalLog).font(.system(.footnote, design: .monospaced))
                    .foregroundColor(.green).frame(maxWidth: .infinity, alignment: .leading)
            }
            Button("Șterge") { obd.terminalLog = "" }.foregroundColor(.white.opacity(0.7))
        }
        .padding()
        .background(Color.black)
    }
}

struct ContentView: View {
    @StateObject private var obd = OBDManager()
    var body: some View {
        VStack(spacing: 0) {
            StatusBar(obd: obd)
            TabView {
                TabView {
                    TempPage(obd: obd)
                    ExtraPage(obd: obd)
                }
                .tabViewStyle(.page(indexDisplayMode: .always))
                .indexViewStyle(.page(backgroundDisplayMode: .always))
                .tabItem { Label("Date", systemImage: "thermometer.medium") }
                TerminalView(obd: obd).tabItem { Label("Terminal", systemImage: "terminal") }
            }
        }
        .background(Color.black.ignoresSafeArea())
        .preferredColorScheme(.dark)
    }
}
