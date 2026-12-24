//
//  LoveSpouseManager.swift
//  stashy
//

import SwiftUI
import Combine
import CoreBluetooth

#if !os(tvOS)
class LoveSpouseManager: NSObject, ObservableObject {
    static let shared = LoveSpouseManager()

    // MARK: - Published State
    @Published var isConnected: Bool = false
    @AppStorage("lovespouse_enabled") var isEnabled: Bool = false {
        didSet {
            if !isEnabled {
                stop()
            }
        }
    }
    /// Currently active program (0 = stopped, 1–3 = speeds, 4–9 = patterns)
    @Published var activeProgram: Int = 0 {
        didSet {
            // Ensure we never have an active program if disabled
            if !isEnabled && activeProgram != 0 {
                activeProgram = 0
            }
        }
    }
    @Published var isSyncing: Bool = false {
        didSet {
            if isSyncing {
                isConnected = true
            }
        }
    }
    @Published var statusMessage: String = tr("not_connected")
    @Published var isAdvertising: Bool = false
    
    @Published var isStashSyncMode: Bool = false {
        didSet {
            if isStashSyncMode {
                isSyncing = false
                setupStashSync()
            } else {
                stashCancellable = nil
                // Only stop if we are not switching to Funscript (isSyncing) mode
                if !isSyncing {
                    selectProgram(0)
                }
            }
        }
    }
    var stashCancellable: AnyCancellable?
    var lastAudioCommandTime: Date = .distantPast

    // MARK: - Funscript Sync
    var currentScript: Funscript?
    var syncTimer: CADisplayLink?
    var lastPlaybackTime: Double = 0
    var playStartUptime: TimeInterval = 0
    var playStartPosition: Double = 0
    var lastCommandSentAt: Double = 0
    @Published var isPlayingScript: Bool = false

    // MARK: - Private
    private var peripheralManager: CBPeripheralManager!
    private var burstTimer: Timer?
    private let bleQueue = DispatchQueue(label: "com.stashy.lovespouse", qos: .userInitiated)
    private var isAdvertisingActive = false
    
    func setupStashSync() {
        AppLog.debug("📱 LoveSpouse: setupStashSync() initiated")
        #if !os(tvOS)
        stashCancellable = StashSyncManager.shared.currentIntensityPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] intensity in
                guard let self = self, self.isStashSyncMode, self.isConnected, self.isEnabled else { return }

                if Date().timeIntervalSince(self.lastAudioCommandTime) < 0.4 { return }
                
                if intensity > 0.05 {
                    self.setLevel(Double(intensity * 100))
                    self.lastAudioCommandTime = Date()
                } else if Date().timeIntervalSince(self.lastAudioCommandTime) > 0.8 {
                    self.selectProgram(0)
                    self.lastAudioCommandTime = Date()
                }
            }
        #endif
    }
    
    // Extracted UUID pairs [UUID5, UUID6] mapped to 0-9
    // Order based on binary sequence 0x6E down to 0x66 observed in PacketLogger
    private let commandUUIDs: [Int: (String, String)] = [
        0: ("9C6E", "0B3D"), // Stop
        1: ("156F", "0B2C"), // Speed 1
        2: ("8E6C", "0B1E"), // Speed 2
        3: ("076D", "0B0F"), // Speed 3
        4: ("B86A", "0B7B"), // Pattern 1 (Button 4)
        5: ("316B", "0B6A"), // Pattern 2 (Button 5)
        6: ("AA68", "0B58"), // Pattern 3 (Button 6)
        7: ("2369", "0B49"), // Pattern 4 (Button 7)
        8: ("D466", "0BB1"), // Pattern 5 (Button 8)
        9: ("5D67", "0BA0")  // Pattern 6 (Button 9)
    ]

    private override init() {
        super.init()
        peripheralManager = CBPeripheralManager(delegate: self, queue: bleQueue)
    }

    // MARK: - Funscript Integration

    func setupScene(funscriptURL: URL, at seconds: Double? = nil) {
        isStashSyncMode = false // EXCLUSIVITY
        guard isEnabled else { return }
        statusMessage = tr("loading_script")
        URLSession.shared.dataTask(with: authenticatedStashRequest(for: funscriptURL)) { [weak self] data, response, error in
            guard let self = self else { return }

            if let error = error {
                AppLog.error("❌ LoveSpouse: Network error fetching funscript: \(error)")
                DispatchQueue.main.async { self.statusMessage = tr("network_error") }
                return
            }

            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                AppLog.error("❌ LoveSpouse: Funscript fetch returned HTTP \(http.statusCode) for \(redactedURLString(funscriptURL))")
                DispatchQueue.main.async { self.statusMessage = tr("script_error_arg", http.statusCode) }
                return
            }

            guard let data = data, !data.isEmpty else {
                AppLog.error("❌ LoveSpouse: Funscript data empty for \(redactedURLString(funscriptURL))")
                DispatchQueue.main.async { self.statusMessage = tr("script_empty") }
                return
            }

            do {
                let script = try JSONDecoder().decode(Funscript.self, from: data)
                DispatchQueue.main.async {
                    self.currentScript = script
                    self.isSyncing = true
                    self.statusMessage = tr("script_loaded")
                    AppLog.debug("✅ LoveSpouse: Loaded script with \(script.actions?.count ?? 0) actions")
                    if let seconds = seconds {
                        self.play(at: seconds)
                    }
                }
            } catch {
                AppLog.error("❌ LoveSpouse: Failed to parse Funscript: \(error)")
                if let raw = String(data: data, encoding: .utf8)?.prefix(200) {
                    AppLog.error("❌ LoveSpouse: Raw response: \(raw)")
                }
                DispatchQueue.main.async { self.statusMessage = tr("error_script") }
            }
        }.resume()
    }

    func play(at seconds: Double) {
        isPlayingScript = true
        guard isConnected, (isSyncing || isStashSyncMode) else {
            AppLog.debug("📱 LoveSpouse: Play ignored - Connected: \(isConnected), Mode: \(isSyncing ? "Sync" : "Stash")")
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
        selectProgram(0) // RESTORED: Ensure device stops physically when video pauses
    }
    
    func stop() {
        isPlayingScript = false
        syncTimer?.invalidate()
        syncTimer = nil
        isSyncing = false
        currentScript = nil
        stopAll()
    }

    @objc func updateSync() {
        guard isEnabled, isPlayingScript, let script = currentScript, let actions = script.actions, !actions.isEmpty else { return }
        
        // Real elapsed time since play(at:), independent of the display refresh rate
        lastPlaybackTime = playStartPosition + (ProcessInfo.processInfo.systemUptime - playStartUptime)
        
        let currentMs = Int(lastPlaybackTime * 1000)
        
        // Find the index of the next action after currentMs
        guard let nextIndex = actions.firstIndex(where: { $0.at > currentMs }) else {
            // End of script reached
            pause()
            return
        }
        
        // Only send a new command if we haven't sent one for this segment yet
        let nextAction = actions[nextIndex]
        if Double(nextAction.at) != lastCommandSentAt {
            // Map 0-100 position to speed bucket
            setLevel(Double(nextAction.pos))
            lastCommandSentAt = Double(nextAction.at)
        }
    }

    // MARK: - Public API

    /// Direct program selection. Sends a 500ms burst.
    func selectProgram(_ index: Int, force: Bool = false) {
        guard isEnabled else { return }
        if !force && activeProgram == index && isAdvertisingActive {
            return
        }

        guard let uuids = commandUUIDs[index] else { return }
        
        DispatchQueue.main.async {
            self.activeProgram = index
            self.isConnected = true
        }
        
        NSLog("🔵 LoveSpouseManager: Selecting program \(index)")
        startBurst(u5: uuids.0, u6: uuids.1)
    }

    /// Helper for legacy level control (0-100)
    func setLevel(_ level: Double) {
        guard isEnabled else { return }
        let clamped = max(0, min(100, level))
        let targetProgram: Int
        
        if clamped == 0 {
            targetProgram = 0
        } else if clamped < 34 {
            targetProgram = 1
        } else if clamped < 67 {
            targetProgram = 2
        } else {
            targetProgram = 3
        }
        
        // Only send if the program bucket changed
        if targetProgram != activeProgram {
            selectProgram(targetProgram)
        }
    }

    func stopAll() {
        NSLog("🔵 LoveSpouseManager: Ultra-Aggressive Stop Sequence Start")
        isPlayingScript = false
        syncTimer?.invalidate()
        syncTimer = nil
        
        selectProgram(0, force: true) 
        
        // Repeated bursts over a longer period to ensure delivery
        // The toy might be busy or in a state where it missed the first pulse
        let delays = [0.2, 0.5, 1.0, 2.0, 4.0, 6.0, 8.0]
        for delay in delays {
            bleQueue.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self = self, !self.isPlayingScript else { return }
                self.selectProgram(0, force: true)
            }
        }
    }

    func checkConnection(completion: @escaping (Bool) -> Void) {
        completion(peripheralManager.state == .poweredOn)
    }

    // MARK: - Private Burst Logic

    private var pendingBurst: DispatchWorkItem?

    private func startBurst(u5: String, u6: String) {
        bleQueue.async { [weak self] in
            guard let self = self, self.isEnabled else { return }
            
            self.pendingBurst?.cancel()

            DispatchQueue.main.async {
                self.burstTimer?.invalidate()
                self.burstTimer = nil
            }

            if self.isAdvertisingActive {
                self.peripheralManager.stopAdvertising()
                self.isAdvertisingActive = false
                DispatchQueue.main.async { self.isAdvertising = false }
            }

            let workItem = DispatchWorkItem { [weak self] in
                guard let self = self, !(self.pendingBurst?.isCancelled ?? true) else { return }

                let services: [CBUUID] = [
                    CBUUID(string: "08F9"),
                    CBUUID(string: "2349"),
                    CBUUID(string: "CBAE"),
                    CBUUID(string: "D1C1"),
                    CBUUID(string: u5),
                    CBUUID(string: u6),
                    // Constant Padding
                    CBUUID(string: "0D0C"), CBUUID(string: "0F0E"), CBUUID(string: "1110"),
                    CBUUID(string: "1312"), CBUUID(string: "1514"), CBUUID(string: "1716"),
                    CBUUID(string: "1918")
                ]

                self.peripheralManager.startAdvertising([CBAdvertisementDataServiceUUIDsKey: services])
                self.isAdvertisingActive = true
                DispatchQueue.main.async { self.isAdvertising = true }

                if self.activeProgram == 0 {
                    // For "Stop", we advertise for a much longer period (10s) to be safe
                    DispatchQueue.main.async {
                        self.burstTimer = Timer.scheduledTimer(withTimeInterval: 10.0, repeats: false) { [weak self] _ in
                            self?.bleQueue.async {
                                guard let self = self else { return }
                                if self.isAdvertisingActive && self.activeProgram == 0 {
                                    self.peripheralManager.stopAdvertising()
                                    self.isAdvertisingActive = false
                                    DispatchQueue.main.async { self.isAdvertising = false }
                                    NSLog("🔵 LoveSpouseManager: Ultra stop burst finished, radio off")
                                }
                            }
                        }
                    }
                } else {
                    NSLog("🔵 LoveSpouseManager: Continuous advertising on (Keep-Alive)")
                }
            }

            self.pendingBurst = workItem
            self.bleQueue.asyncAfter(deadline: .now() + 0.05, execute: workItem)
        }
    }
}

// MARK: - CBPeripheralManagerDelegate

extension LoveSpouseManager: CBPeripheralManagerDelegate {
    func peripheralManagerDidUpdateState(_ peripheral: CBPeripheralManager) {
        let isPoweredOn = (peripheral.state == .poweredOn)
        NSLog("🔵 LoveSpouseManager: BLE State – \(peripheral.state.rawValue)")
        
        DispatchQueue.main.async {
            self.isConnected = isPoweredOn
            self.statusMessage = isPoweredOn ? tr("ready") : tr("radio_off")
            
            if isPoweredOn && self.isEnabled {
                self.selectProgram(self.activeProgram)
            }
        }
    }

    func peripheralManagerDidStartAdvertising(_ peripheral: CBPeripheralManager, error: Error?) {
        if let error = error {
            NSLog("🔵 LoveSpouseManager: ADV Failed – \(error.localizedDescription)")
        }
    }
}
#endif
