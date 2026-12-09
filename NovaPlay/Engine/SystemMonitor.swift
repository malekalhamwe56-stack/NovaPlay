import Foundation
import Network
import GameController
import UIKit
import AVFoundation

/// يراقب الحرارة، الشبكة، أيادي التحكم، الصوت، والشاشة الخارجية (النظارة).
final class SystemMonitor: ObservableObject {
    static let shared = SystemMonitor()

    struct ExternalDisplay: Equatable {
        var width: Int
        var height: Int
        var maxFPS: Int
    }

    @Published private(set) var thermal: ProcessInfo.ThermalState = .nominal
    @Published private(set) var network = "—"
    @Published private(set) var controllers: [String] = []
    @Published private(set) var audioRoute = ""
    @Published private(set) var battery: Float = -1
    @Published var externalDisplay: ExternalDisplay?
    @Published private(set) var maxFPS = 60

    var isThermallyLimited: Bool { thermal == .serious || thermal == .critical }

    var thermalText: String {
        switch thermal {
        case .nominal: return "طبيعية"
        case .fair: return "دافئة"
        case .serious: return "مرتفعة"
        case .critical: return "حرجة"
        @unknown default: return "—"
        }
    }

    private let pathMonitor = NWPathMonitor()
    private var started = false

    /// Current network for the connection log (plain English, e.g. "satisfied,cellular,expensive").
    static var networkDescription: String {
        let p = shared.pathMonitor.currentPath
        var parts = ["\(p.status)"]
        if p.usesInterfaceType(.wifi) { parts.append("wifi") }
        if p.usesInterfaceType(.cellular) { parts.append("cellular") }
        if p.usesInterfaceType(.wiredEthernet) { parts.append("wired") }
        if p.isExpensive { parts.append("expensive") }
        return parts.joined(separator: ",")
    }

    func start() {
        guard !started else { return }
        started = true
        let nc = NotificationCenter.default

        thermal = ProcessInfo.processInfo.thermalState
        nc.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.thermal = ProcessInfo.processInfo.thermalState
        }

        pathMonitor.pathUpdateHandler = { [weak self] path in
            let text: String
            if path.status != .satisfied { text = "غير متصل" }
            else if path.usesInterfaceType(.wifi) { text = "Wi‑Fi" }
            else if path.usesInterfaceType(.cellular) { text = "شبكة خلوية" }
            else if path.usesInterfaceType(.wiredEthernet) { text = "سلكي" }
            else { text = "متصل" }
            DispatchQueue.main.async { self?.network = text }
        }
        pathMonitor.start(queue: DispatchQueue(label: "nova.net"))

        nc.addObserver(forName: .GCControllerDidConnect, object: nil, queue: .main) { [weak self] _ in self?.refreshControllers() }
        nc.addObserver(forName: .GCControllerDidDisconnect, object: nil, queue: .main) { [weak self] _ in self?.refreshControllers() }
        refreshControllers()

        UIDevice.current.isBatteryMonitoringEnabled = true
        battery = UIDevice.current.batteryLevel
        nc.addObserver(forName: UIDevice.batteryLevelDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            self?.battery = UIDevice.current.batteryLevel
        }

        refreshAudio()
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in self?.refreshAudio() }

        maxFPS = UIScreen.main.maximumFramesPerSecond
    }

    func refreshControllers() {
        controllers = GCController.controllers().map { c in
            var name = c.vendorName ?? "يد تحكم"
            if let b = c.battery, b.batteryState != .unknown { name += " · \(Int(b.batteryLevel * 100))%" }
            return name
        }
    }

    private func refreshAudio() {
        audioRoute = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName ?? "سماعة الآيفون"
    }
}
