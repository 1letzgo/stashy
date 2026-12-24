//
//  ButtplugManager.swift
//  stashy
//

import SwiftUI
import Combine

#if !os(tvOS)
class ButtplugManager: ObservableObject {
    static let shared = ButtplugManager()
    
    @AppStorage("intiface_server_address") var serverAddress: String = "ws://127.0.0.1:12345"
    @AppStorage("intiface_enabled") var isEnabled: Bool = false {
        didSet {
            if !isEnabled && isConnected {
                disconnect()
            }
        }
    }
    @Published var isConnected: Bool = false
    @Published var isScanning: Bool = false
    @Published var statusMessage: String = tr("not_connected")
    @Published var devices: [ButtplugDevice] = []
    
    private var webSocket: URLSessionWebSocketTask?
    private var messageId: Int = 1
    
    @Published var isStashSyncMode: Bool = false {
        didSet {
            if isStashSyncMode {
                isSyncing = false
                setupStashSync()
            } else {
                stashCancellable = nil
                // Only stop if we are not switching to Funscript (isSyncing) mode
                if !isSyncing {
                    stopAllDevices()
                }
            }
        }
    }
    var stashCancellable: AnyCancellable?
    var lastAudioCommandTime: Date = .distantPast
    
    // Funscript Sync
    var currentScript: Funscript?
    var syncTimer: CADisplayLink?
    var lastPlaybackTime: Double = 0
    var playStartUptime: TimeInterval = 0
    var playStartPosition: Double = 0
    var lastCommandSentAt: Double = 0
    @Published var isPlayingScript: Bool = false
    @Published var isSyncing: Bool = false
    
    private init() {
        // Optional: Auto-connect if desirable
    }
    
    func setupStashSync() {
        AppLog.debug("📱 Buttplug: setupStashSync() initiated")
        #if !os(tvOS)
        stashCancellable = StashSyncManager.shared.currentIntensityPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] intensity in
                guard let self = self, self.isStashSyncMode, self.isConnected, self.isEnabled, !self.devices.isEmpty else { return }
                
                if Date().timeIntervalSince(self.lastAudioCommandTime) < 0.05 { return }
                
                if intensity > 0.05 {
                    self.sendMovement(position: Double(intensity * 100), duration: 50)
                    self.lastAudioCommandTime = Date()
                } else if Date().timeIntervalSince(self.lastAudioCommandTime) > 0.3 {
                    self.stopAllDevices()
                    self.lastAudioCommandTime = Date()
                }
            }
        #endif
    }
    
    func connect() {
        guard let url = URL(string: serverAddress) else {
            statusMessage = tr("invalid_url")
            return
        }
        
        // Reset state
        DispatchQueue.main.async {
            self.isConnected = false
            self.devices.removeAll()
            self.statusMessage = tr("loading_connecting")
        }
        
        // Cancel a previous socket so its callbacks don't pile up on the new one
        webSocket?.cancel(with: .goingAway, reason: nil)
        
        let request = URLRequest(url: url)
        let task = URLSession.shared.webSocketTask(with: request)
        webSocket = task
        task.resume()
        
        sendHandshake()
        receiveMessage(on: task)
    }
    
    func disconnect() {
        webSocket?.cancel(with: .goingAway, reason: "User request".data(using: .utf8))
        webSocket = nil
        DispatchQueue.main.async {
            self.isConnected = false
            self.statusMessage = tr("disconnected")
            self.devices.removeAll()
        }
    }
    
    private func sendHandshake() {
        let handshake: [[String: Any]] = [
            ["RequestServerInfo": [
                "Id": getNextMessageId(),
                "ClientName": "Stashy",
                "MessageVersion": 3
            ]]
        ]
        sendMessage(handshake)
    }
    
    func startScanning() {
        sendMessage([["StartScanning": ["Id": getNextMessageId()]]])
        isScanning = true
    }
    
    private func getNextMessageId() -> Int {
        let id = messageId
        messageId += 1
        return id
    }
    
    private func sendMessage(_ message: [[String: Any]]) {
        guard let data = try? JSONSerialization.data(withJSONObject: message),
              let string = String(data: data, encoding: .utf8) else { return }
        
        webSocket?.send(.string(string)) { error in
            if let error = error {
                AppLog.error("❌ Buttplug: Send failed: \(error)")
                // Do not disconnect immediately on send failure to avoid UI flickering during sync
            }
        }
    }
    
    // MARK: - Funscript Sync Logic
    
    func setupScene(funscriptURL: URL, at seconds: Double? = nil) {
        isStashSyncMode = false // EXCLUSIVITY
        
        if !isConnected {
            connect()
            // We'll return and wait for connection, user can tap again or we could improve this later
            return
        }
        
        statusMessage = tr("loading_script")
        URLSession.shared.dataTask(with: authenticatedStashRequest(for: funscriptURL)) { [weak self] data, response, error in
            guard let self = self, let data = data else { return }
            
            do {
                let script = try JSONDecoder().decode(Funscript.self, from: data)
                DispatchQueue.main.async {
                    self.currentScript = script
                    self.isSyncing = true
                    self.isStashSyncMode = false // EXCLUSIVITY
                    self.statusMessage = tr("script_loaded")
                    AppLog.debug("✅ Buttplug: Loaded script with \(script.actions?.count ?? 0) actions")
                    if let seconds = seconds {
                        self.play(at: seconds)
                    }
                }
            } catch {
                AppLog.error("❌ Buttplug: Failed to parse Funscript: \(error)")
                DispatchQueue.main.async {
                    self.statusMessage = tr("error_script")
                }
            }
        }.resume()
    }
    
    func play(at seconds: Double) {
        isPlayingScript = true
        guard isConnected, (isSyncing || isStashSyncMode) else {
            AppLog.debug("📱 Buttplug: Play ignored - Connected: \(isConnected), Mode: \(isSyncing ? "Sync" : "Stash")")
            return
        }
        
        if isSyncing, currentScript != nil {
            lastPlaybackTime = seconds
            playStartPosition = seconds
            playStartUptime = ProcessInfo.processInfo.systemUptime
            lastCommandSentAt = 0
            
            syncTimer?.invalidate()
            syncTimer = makeDisplayLink(target: self, selector: #selector(updateSync))
            syncTimer?.add(to: .main, forMode: .common)
        }
    }
    
    func pause() {
        isPlayingScript = false
        syncTimer?.invalidate()
        syncTimer = nil
        stopAllDevices()
    }
    
    func stopAllDevices() {
        guard isConnected else { return }
        sendMessage([["StopAllDevices": ["Id": getNextMessageId()]]])
    }
    
    func stop() {
        pause()
        isSyncing = false
        currentScript = nil
    }
    
    @objc func updateSync() {
        guard isPlayingScript, let script = currentScript, let actions = script.actions, !actions.isEmpty else { return }
        
        // Playback time follows real elapsed time since play(at:), independent of the display refresh rate.
        lastPlaybackTime = playStartPosition + (ProcessInfo.processInfo.systemUptime - playStartUptime)
        
        let currentMs = Int(lastPlaybackTime * 1000)
        
        // Find the index of the next action after currentMs
        // Simplified search:
        guard let nextIndex = actions.firstIndex(where: { $0.at > currentMs }) else {
            // End of script reached
            pause()
            return
        }
        
        // Only send a new command if we haven't sent one for this segment yet
        // A segment is defined by its target time 'at'
        let nextAction = actions[nextIndex]
        if Double(nextAction.at) != lastCommandSentAt {
            
            // Calculate duration from NOW to the next point
            let duration = nextAction.at - currentMs
            if duration > 0 {
                AppLog.debug("🎬 Buttplug Sync: Target \(nextAction.pos)% in \(duration)ms (Index: \(nextIndex))")
                sendMovement(position: Double(nextAction.pos), duration: duration)
                lastCommandSentAt = Double(nextAction.at)
            }
        }
    }
    
    private func sendMovement(position: Double, duration: Int) {
        guard isConnected else { return }
        if devices.isEmpty { return }
        
        var messages: [[String: Any]] = []
        for device in devices {
            // Filter LoveSpouse devices from Buttplug if native is handling them or they are deactivated
            if device.name.lowercased().contains("lovespouse") {
                if isStashSyncMode {
                    // In StashSync mode, check if LoveSpouse card button is ON
                    if !LoveSpouseManager.shared.isStashSyncMode { continue }
                } else {
                    // In Funscript mode, check if LoveSpouse global toggle is ON
                    if !LoveSpouseManager.shared.isEnabled { continue }
                }
            }
            
            if device.supportsLinear {
                messages.append([
                    "LinearCmd": [
                        "Id": getNextMessageId(),
                        "DeviceIndex": device.id,
                        "Vectors": [["Index": 0, "Duration": duration, "Position": position / 100.0]]
                    ]
                ])
            }
            if device.supportsScalar {
                messages.append([
                    "ScalarCmd": [
                        "Id": getNextMessageId(),
                        "DeviceIndex": device.id,
                        "Scalars": [["Index": 0, "Scalar": position / 100.0, "ActuatorType": "Vibrate"]]
                    ]
                ])
            }
        }
        
        if !messages.isEmpty {
            sendMessage(messages)
        }
    }
    
    private func receiveMessage(on task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            guard let self = self, self.webSocket === task else { return }
            switch result {
            case .success(let message):
                switch message {
                case .string(let text):
                    self.handleMessage(text)
                default: break
                }
                self.receiveMessage(on: task)
            case .failure(let error):
                AppLog.error("❌ Buttplug: Receive failed: \(error)")
                DispatchQueue.main.async {
                    self.isConnected = false
                    self.statusMessage = tr("offline")
                }
            }
        }
    }
    
    private func handleMessage(_ text: String) {
        guard let data = text.data(using: .utf8),
              let array = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] else { return }
        
        for dict in array {
            if let _ = dict["ServerInfo"] as? [String: Any] {
                DispatchQueue.main.async {
                    self.isConnected = true
                    self.statusMessage = tr("connected")
                    self.startScanning()
                    self.requestDeviceList()
                }
            } else if let deviceAdded = dict["DeviceAdded"] as? [String: Any] {
                DispatchQueue.main.async {
                    if let id = deviceAdded["DeviceIndex"] as? Int,
                       let name = deviceAdded["DeviceName"] as? String,
                       let messages = deviceAdded["DeviceMessages"] as? [String: Any] {
                        if !self.devices.contains(where: { $0.id == id }) {
                            let supportsLinear = messages["LinearCmd"] != nil
                            let supportsScalar = messages["ScalarCmd"] != nil || messages["VibrateCmd"] != nil
                            self.devices.append(ButtplugDevice(id: id, name: name, supportsScalar: supportsScalar, supportsLinear: supportsLinear))
                            AppLog.debug("📱 Buttplug: Device Added: \(name) (Scalar: \(supportsScalar), Linear: \(supportsLinear))")
                        }
                    }
                }
            } else if let deviceRemoved = dict["DeviceRemoved"] as? [String: Any] {
                DispatchQueue.main.async {
                    if let id = deviceRemoved["DeviceIndex"] as? Int {
                        self.devices.removeAll(where: { $0.id == id })
                        AppLog.debug("📱 Buttplug: Device Removed (ID: \(id))")
                    }
                }
            } else if let deviceList = dict["DeviceList"] as? [String: Any],
                      let list = deviceList["Devices"] as? [[String: Any]] {
                DispatchQueue.main.async {
                    self.devices = list.compactMap { d -> ButtplugDevice? in
                        guard let id = d["DeviceIndex"] as? Int,
                              let name = d["DeviceName"] as? String,
                              let messages = d["DeviceMessages"] as? [String: Any] else { return nil }
                        let supportsLinear = messages["LinearCmd"] != nil
                        let supportsScalar = messages["ScalarCmd"] != nil || messages["VibrateCmd"] != nil
                        return ButtplugDevice(id: id, name: name, supportsScalar: supportsScalar, supportsLinear: supportsLinear)
                    }
                    AppLog.debug("📱 Buttplug: Found \(self.devices.count) devices")
                }
            } else if let _ = dict["Ok"] as? [String: Any] {
                // Acknowledgement
            } else if let error = dict["Error"] as? [String: Any] {
                AppLog.error("⚠️ Buttplug Error: \(error["ErrorMessage"] ?? "Unknown")")
            }
        }
    }
    
    func requestDeviceList() {
        sendMessage([["RequestDeviceList": ["Id": getNextMessageId()]]])
    }
    
    // Command sending logic will be added here
}

struct ButtplugDevice: Identifiable, Equatable {
    let id: Int
    let name: String
    let supportsScalar: Bool
    let supportsLinear: Bool
}
#endif
