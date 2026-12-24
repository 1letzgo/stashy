//
//  HandyManager.swift
//  stashy
//

import SwiftUI
import Combine

#if !os(tvOS)
class HandyManager: ObservableObject {
    static let shared = HandyManager()

    @AppStorage("handy_connection_key") var connectionKey: String = ""
    @AppStorage("handy_public_url") var publicUrl: String = ""
    @AppStorage("handy_device_type") var deviceType: String = "The Handy" // "The Handy" or "Oh."
    /// HAMP: stroke range 0–100 (min position and max position, symmetric around 50)
    @AppStorage("handy_stroke_length") var strokeLength: Double = 100.0  // 0–100%
    /// HAMP: max velocity cap 0–100%
    @AppStorage("handy_max_velocity") var maxVelocity: Double = 100.0    // 0–100%
    /// HVP (Oh.): max amplitude cap 0–1
    @AppStorage("handy_max_amplitude") var maxAmplitude: Double = 1.0    // 0–1
    @AppStorage("handy_enabled") var isEnabled: Bool = false {
        didSet {
            if !isEnabled && isConnected {
                pause()
                isConnected = false
            }
        }
    }

    @Published var isConnected: Bool = false
    @Published var isStashSyncMode: Bool = false {
        didSet {
            if isStashSyncMode {
                isSyncing = false
                setupStashSync()
            } else {
                stashCancellable = nil
                // Send explicit stop before clearing state
                if isConnected {
                    if deviceType == "Oh." {
                        sendRequest(path: "/hvp/stop", method: "PUT") { _ in }
                    } else {
                        sendRequest(path: "/hamp/stop", method: "PUT") { _ in }
                    }
                }
                hampIsRunning = false
                if !isSyncing { stop() }
            }
        }
    }
    @Published var isSyncing: Bool = false
    @Published var isPlayingScript: Bool = false
    @Published var statusMessage: String = tr("not_configured")

    // API v3
    let baseURL = "https://www.handyfeeling.com/api/handy-rest/v3"
    private let handyApiKey = "Wu8AA1nDwSJl_P_pQiCdQkOnjNQjLVBL"

    var cancellables = Set<AnyCancellable>()
    var stashCancellable: AnyCancellable?
    private var currentTask: URLSessionDataTask?
    var lastAudioCommandTime: Date = .distantPast

    private init() {
        if !connectionKey.isEmpty { checkConnection() }
    }

    // MARK: - StashSync (video-reactive mode)

    func setupStashSync() {
        let modeStr = deviceType == "Oh." ? "HVP" : "HAMP"
        AppLog.debug("📲 Handy v3: setupStashSync() — starting \(modeStr)")
        // Put device in HAMP/HVP mode (mode2 = 0) then start motion
        sendRequest(path: "/mode2", method: "PUT", params: ["mode": 0]) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .success(let data):
                let body = String(data: data, encoding: .utf8) ?? "(empty)"
                AppLog.debug("📲 Handy /mode2 response: \(body)")
            case .failure(let e):
                AppLog.error("❌ Handy /mode2 failed: \(e.localizedDescription)")
            }
            if self.deviceType == "Oh." {
                self.sendRequest(path: "/hvp/start", method: "PUT") { r in
                    if case .success(let d) = r { AppLog.debug("📲 Handy /hvp/start: \(String(data: d, encoding: .utf8) ?? "")") }
                    else if case .failure(let e) = r { AppLog.error("❌ Handy /hvp/start failed: \(e)") }
                }
            } else {
                // Set stroke range before starting
                let halfStroke = self.strokeLength / 2.0
                let slideMin = max(0, 50.0 - halfStroke)
                let slideMax = min(100, 50.0 + halfStroke)
                self.sendRequest(path: "/hamp/slide", method: "PUT", params: ["min": slideMin, "max": slideMax]) { _ in }
                self.sendRequest(path: "/hamp/start", method: "PUT") { r in
                    if case .success(let d) = r { AppLog.debug("📲 Handy /hamp/start: \(String(data: d, encoding: .utf8) ?? "")") }
                    else if case .failure(let e) = r { AppLog.error("❌ Handy /hamp/start failed: \(e)") }
                }
            }
        }

        #if !os(tvOS)
        stashCancellable = StashSyncManager.shared.currentIntensityPublisher
            .receive(on: DispatchQueue.main)
            .sink { [weak self] intensity in
                guard let self = self else { return }
                if !self.isStashSyncMode || !self.isConnected || !self.isEnabled {
                    if intensity > 0.05 {
                        AppLog.debug("📲 Handy StashSync BLOCKED — isStashSyncMode:\(self.isStashSyncMode) isConnected:\(self.isConnected) isEnabled:\(self.isEnabled) intensity:\(intensity)")
                    }
                    return
                }
                if Date().timeIntervalSince(self.lastAudioCommandTime) < 0.05 { return }
                self.setStashSyncVelocity(intensity)
                self.lastAudioCommandTime = Date()
            }
        #endif
    }

    private var hampIsRunning: Bool = false

    private func setStashSyncVelocity(_ intensity: Float) {
        if deviceType == "Oh." {
            if intensity <= 0.05 {
                sendRequest(path: "/hvp/stop", method: "PUT") { _ in }
            } else {
                let amplitude = Double(max(0.0, min(maxAmplitude, Double(intensity) * maxAmplitude)))
                sendRequest(path: "/hvp/state", method: "PUT", params: [
                    "amplitude": amplitude,
                    "frequency": 75,
                    "position": 50
                ]) { _ in }
            }
        } else {
            // HAMP: velocity scaled by maxVelocity cap
            let rawVelocity = Double(intensity) * (maxVelocity / 100.0)
            if intensity <= 0.05 {
                if hampIsRunning {
                    sendRequest(path: "/hamp/velocity", method: "PUT", params: ["velocity": 0.0]) { _ in }
                    sendRequest(path: "/hamp/stop", method: "PUT") { _ in }
                    hampIsRunning = false
                }
            } else {
                let velocity = max(0.01, min(maxVelocity / 100.0, rawVelocity))
                sendRequest(path: "/hamp/velocity", method: "PUT", params: ["velocity": velocity]) { _ in }
                if !hampIsRunning {
                    self.sendRequest(path: "/hamp/start", method: "PUT") { _ in }
                    self.hampIsRunning = true
                }
            }
        }
    }

    // MARK: - Connection

    func checkConnection(completion: ((Bool) -> Void)? = nil) {
        guard !connectionKey.isEmpty else {
            statusMessage = tr("empty_connection_key")
            isConnected = false
            completion?(false)
            return
        }

        sendRequest(path: "/connected") { [weak self] result in
            DispatchQueue.main.async {
                guard let self = self else { return }
                switch result {
                case .success(let data):
                    if let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                       let resultObj = json["result"] as? [String: Any],
                       let connected = resultObj["connected"] as? Bool {
                        self.isConnected = connected
                        self.statusMessage = connected ? tr("connected") : tr("device_offline")
                        AppLog.debug("📲 Handy v3: connected=\(connected)")
                        completion?(connected)
                    } else {
                        self.isConnected = false
                        self.statusMessage = tr("offline")
                        completion?(false)
                    }
                case .failure(let error):
                    self.isConnected = false
                    self.statusMessage = tr("offline")
                    AppLog.error("❌ Handy v3: checkConnection failed: \(error.localizedDescription)")
                    completion?(false)
                }
            }
        }
    }

    // MARK: - Funscript / HSSP

    func setupScene(funscriptURL: URL, at seconds: Double? = nil) {
        #if DEBUG
        AppLog.debug("📲 Handy v3: setupScene \(redactedURLString(funscriptURL))")
        #endif
        isStashSyncMode = false

        guard isConnected else {
            checkConnection { [weak self] connected in
                if connected { self?.setupScene(funscriptURL: funscriptURL, at: seconds) }
                else { DispatchQueue.main.async { self?.statusMessage = tr("action_connect_device_first") } }
            }
            return
        }

        isSyncing = false
        // Always download with ApiKey header and upload to Handy Cloud.
        // Never send Stash URLs (especially with ?apikey=) to handyfeeling.com.
        statusMessage = tr("uploading_script_menu")
        uploadToHandyCloud(sourceUrl: funscriptURL) { [weak self] publicUrl in
            if let publicUrl = publicUrl {
                self?.executeHSSPSetup(url: publicUrl, at: seconds)
            } else {
                DispatchQueue.main.async { self?.statusMessage = tr("error_upload") }
            }
        }
    }

    private func executeHSSPSetup(url: URL, at seconds: Double?) {
        #if DEBUG
        AppLog.debug("📲 Handy v3: HSSP setup → \(redactedURLString(url))")
        #endif
        sendRequest(path: "/mode2", method: "PUT", params: ["mode": 1]) { [weak self] result in
            guard let self = self else { return }
            switch result {
            case .failure:
                DispatchQueue.main.async { self.statusMessage = tr("mode_error") }
                return
            case .success:
                self.sendRequest(path: "/hssp/setup", method: "PUT", params: ["url": url.absoluteString, "timeout": 5000]) { [weak self] result in
                    guard let self = self else { return }
                    DispatchQueue.main.async {
                        switch result {
                        case .success(let data):
                            #if DEBUG
                            if let str = String(data: data, encoding: .utf8) {
                                AppLog.debug("📲 Handy v3: HSSP setup response: \(str)")
                            }
                            #endif
                            self.isSyncing = true
                            self.statusMessage = tr("synced_and_ready")
                            #if DEBUG
                            AppLog.debug("✅ Handy v3: HSSP setup successful")
                            #endif
                            if let seconds = seconds { self.play(at: seconds) }
                        case .failure(let error):
                            self.statusMessage = tr("error_sync")
                            #if DEBUG
                            AppLog.error("❌ Handy v3: HSSP setup failed: \(error.localizedDescription)")
                            #endif
                        }
                    }
                }
            }
        }
    }

    /// Downloads funscript with ApiKey header (never relies on query secrets for third-party handoff).
    private func authenticatedFunscriptRequest(from url: URL) -> URLRequest {
        authenticatedStashRequest(for: url)
    }

    private func uploadToHandyCloud(sourceUrl: URL, completion: @escaping (URL?) -> Void) {
        #if DEBUG
        AppLog.debug("📲 Handy v3 Bridge: downloading \(redactedURLString(sourceUrl))...")
        #endif
        let request = authenticatedFunscriptRequest(from: sourceUrl)
        URLSession.shared.dataTask(with: request) { data, response, error in
            guard let data = data, error == nil else {
                #if DEBUG
                let errMsg = error?.localizedDescription ?? "no data"
                AppLog.error("❌ Handy v3 Bridge: download failed: \(errMsg)")
                #endif
                completion(nil)
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                #if DEBUG
                AppLog.error("❌ Handy v3 Bridge: download HTTP \(http.statusCode)")
                #endif
                completion(nil)
                return
            }
            let boundary = "Boundary-\(UUID().uuidString)"
            var uploadRequest = URLRequest(url: URL(string: "https://www.handyfeeling.com/api/sync/upload")!)
            uploadRequest.httpMethod = "POST"
            uploadRequest.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            var body = Data()
            body.append("--\(boundary)\r\n".data(using: .utf8)!)
            body.append("Content-Disposition: form-data; name=\"syncFile\"; filename=\"script.funscript\"\r\n".data(using: .utf8)!)
            body.append("Content-Type: application/json\r\n\r\n".data(using: .utf8)!)
            body.append(data)
            body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
            uploadRequest.httpBody = body
            URLSession.shared.dataTask(with: uploadRequest) { data, response, _ in
                guard let data = data,
                      (response as? HTTPURLResponse)?.statusCode == 200,
                      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let urlStr = json["url"] as? String,
                      let remoteUrl = URL(string: urlStr) else {
                    #if DEBUG
                    AppLog.error("❌ Handy v3 Bridge: upload failed")
                    #endif
                    completion(nil)
                    return
                }
                completion(remoteUrl)
            }.resume()
        }.resume()
    }

    // MARK: - Playback Control

    func play(at seconds: Double) {
        isPlayingScript = true
        guard isConnected, isSyncing else { return }

        sendRequest(path: "/hssp/play", method: "PUT", params: [
            "startTime": Int(seconds * 1000),
            "serverTime": Int64(Date().timeIntervalSince1970 * 1000)
        ]) { result in
            switch result {
            case .success: AppLog.debug("✅ Handy v3: play acknowledged")
            case .failure(let e): AppLog.error("❌ Handy v3: play failed: \(e.localizedDescription)")
            }
        }
    }

    func pause() {
        isPlayingScript = false

        if isStashSyncMode {
            setStashSyncVelocity(0)
        }

        guard isConnected && isSyncing else { return }
        sendRequest(path: "/hssp/stop", method: "PUT") { result in
            if case .failure(let e) = result { AppLog.error("❌ Handy v3: pause failed: \(e.localizedDescription)") }
            else { AppLog.debug("✅ Handy v3: pause acknowledged") }
        }
    }

    func stop() {
        pause()
        isSyncing = false
    }

    // MARK: - Generic v3 Request

    private func sendRequest(path: String, method: String = "GET", params: [String: Any] = [:], completion: @escaping (Result<Data, Error>) -> Void = { _ in }) {
        guard !connectionKey.isEmpty else { return }

        if path == "/hvp/state" || path == "/hamp/velocity" {
            currentTask?.cancel()
        }

        var urlString = baseURL + path
        if method == "GET", !params.isEmpty, var comps = URLComponents(string: urlString) {
            comps.queryItems = params.map { URLQueryItem(name: $0.key, value: "\($0.value)") }
            urlString = comps.url?.absoluteString ?? urlString
        }

        guard let url = URL(string: urlString) else { return }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = 7.0
        request.addValue(connectionKey, forHTTPHeaderField: "X-Connection-Key")
        request.addValue(handyApiKey, forHTTPHeaderField: "X-Api-Key")

        if method != "GET", !params.isEmpty {
            request.httpBody = try? JSONSerialization.data(withJSONObject: params)
            request.addValue("application/json", forHTTPHeaderField: "Content-Type")
        }

        let task = URLSession.shared.dataTask(with: request) { data, response, error in
            if let error = error {
                if (error as NSError).code == NSURLErrorCancelled { return }
                AppLog.error("❌ Handy v3: \(method) \(path) error: \(error.localizedDescription)")
                completion(.failure(error))
                return
            }
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                let msg = data.flatMap { String(data: $0, encoding: .utf8) } ?? "unknown"
                if path != "/hvp/state" && path != "/hamp/velocity" {
                    AppLog.error("❌ Handy v3: \(method) \(path) [\(http.statusCode)] \(msg)")
                }
                completion(.failure(NSError(domain: "HandyManager", code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: msg])))
                return
            }
            completion(.success(data ?? Data()))
        }

        if path == "/hvp/state" || path == "/hamp/velocity" { currentTask = task }
        task.resume()
    }
}
#endif
