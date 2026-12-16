import SwiftUI
import UIKit
import AVFoundation
import Security

// 설계 전 검증용 시험 앱 (2026-11-08).
// ① 같은 기기 안의 iosctl 조작 서버(127.0.0.1:8200)에 붙는가
// ② 뒤로 간 채 얼마나 버티는가 (none · bgtask · audio)
// ③ 토큰 넘기기 (faprobe://token?t=… → 키체인)
// 기록: Documents/hb.log (devicectl copy from 으로 꺼낸다)

@main
struct ProbeApp: App {
    @StateObject var m = Probe()
    var body: some Scene {
        WindowGroup {
            ProbeView().environmentObject(m)
                .onOpenURL { m.handle($0) }
        }
    }
}

struct ProbeView: View {
    @EnvironmentObject var m: Probe
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("FAProbe").font(.title.bold())
            Text("token: \(m.tokenInfo)").accessibilityIdentifier("tokenInfo")
            Text("hb: \(m.hbMode ?? "off")  count=\(m.count)").accessibilityIdentifier("hbInfo")
            HStack {
                Button("ping") { Task { await m.ping() } }.accessibilityIdentifier("btnPing")
                Button("status") { Task { await m.status() } }.accessibilityIdentifier("btnStatus")
                Button("hb none") { m.startHB("none") }.accessibilityIdentifier("hbNone")
                Button("hb bgtask") { m.startHB("bgtask") }.accessibilityIdentifier("hbBgtask")
                Button("hb audio") { m.startHB("audio") }.accessibilityIdentifier("hbAudio")
                Button("stop") { m.stopHB() }.accessibilityIdentifier("hbStop")
            }.buttonStyle(.bordered)
            Text(m.last).font(.system(.body, design: .monospaced)).accessibilityIdentifier("lastResult")
            Spacer()
        }.padding(24)
    }
}

@MainActor
final class Probe: ObservableObject {
    @Published var last = "-"
    @Published var tokenInfo = "none"
    @Published var hbMode: String?
    @Published var count = 0
    private var hbTask: Task<Void, Never>?
    private var bgID: UIBackgroundTaskIdentifier = .invalid
    private var engine: AVAudioEngine?
    private let logURL = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("hb.log")

    init() { tokenInfo = Keychain.get().map { "len \($0.count)" } ?? "none" }

    func handle(_ url: URL) {
        guard url.host == "token",
              let t = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "t" })?.value
        else { return }
        Keychain.set(t)
        tokenInfo = "len \(t.count) (url)"
        log("token received len=\(t.count)")
    }

    func ping() async { last = await call("GET", "/ping", nil) }
    func status() async { last = String(await call("POST", "/cmd", ["op": "status"]).prefix(300)) }

    func call(_ method: String, _ path: String, _ body: [String: Any]?) async -> String {
        var r = URLRequest(url: URL(string: "http://127.0.0.1:8200\(path)")!)
        r.httpMethod = method; r.timeoutInterval = 8
        if let t = Keychain.get() { r.setValue(t, forHTTPHeaderField: "X-Iosctl-Token") }
        if let body { r.httpBody = try? JSONSerialization.data(withJSONObject: body); r.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let t0 = Date()
        do {
            let (d, resp) = try await URLSession.shared.data(for: r)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            return "HTTP \(code) \(Int(Date().timeIntervalSince(t0) * 1000))ms \(String(data: d, encoding: .utf8) ?? "")"
        } catch { return "ERR \(error.localizedDescription)" }
    }

    func startHB(_ mode: String) {
        stopHB()
        hbMode = mode; count = 0
        log("=== start mode=\(mode)")
        if mode == "audio" { startSilentAudio() }
        if mode == "bgtask" {
            bgID = UIApplication.shared.beginBackgroundTask(withName: "hb") { [weak self] in
                Task { @MainActor in self?.log("bgtask EXPIRED"); self?.endBG() }
            }
        }
        hbTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                self.count += 1
                let st = UIApplication.shared.applicationState
                let s = st == .active ? "active" : st == .background ? "bg" : "inactive"
                let p = await self.call("GET", "/ping", nil)
                let rem = UIApplication.shared.backgroundTimeRemaining
                self.log("hb \(self.count) \(s) rem=\(rem > 1e6 ? "inf" : String(Int(rem))) ping=\(p.prefix(20))")
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
    }

    func stopHB() {
        hbTask?.cancel(); hbTask = nil
        engine?.stop(); engine = nil
        endBG()
        if hbMode != nil { log("=== stop") }
        hbMode = nil
    }

    private func endBG() {
        if bgID != .invalid { UIApplication.shared.endBackgroundTask(bgID); bgID = .invalid }
    }

    private func startSilentAudio() {
        do {
            let s = AVAudioSession.sharedInstance()
            try s.setCategory(.playback, options: [.mixWithOthers])
            try s.setActive(true)
            let e = AVAudioEngine()
            let p = AVAudioPlayerNode()
            e.attach(p)
            let fmt = e.mainMixerNode.outputFormat(forBus: 0)
            e.connect(p, to: e.mainMixerNode, format: fmt)
            let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount(fmt.sampleRate))!
            buf.frameLength = buf.frameCapacity   // 0 으로 채워진 1초 = 무음
            try e.start()
            p.scheduleBuffer(buf, at: nil, options: .loops)
            p.play()
            engine = e
            log("audio started")
        } catch { log("audio ERR \(error)") }
    }

    func log(_ s: String) {
        let line = "\(ISO8601DateFormatter().string(from: Date())) \(s)\n"
        NSLog("FAPROBE %@", s)
        if let h = try? FileHandle(forWritingTo: logURL) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }
}

enum Keychain {
    static let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "faprobe", kSecAttrAccount as String: "iosctl"]
    static func set(_ v: String) {
        SecItemDelete(q as CFDictionary)
        var a = q; a[kSecValueData as String] = Data(v.utf8); a[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(a as CFDictionary, nil)
    }
    static func get() -> String? {
        var a = q; a[kSecReturnData as String] = true
        var out: AnyObject?
        guard SecItemCopyMatching(a as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }
}
