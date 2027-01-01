//
//  StashDBViewModel+Connection.swift
//  stashy
//

import Foundation
import Combine
import Synchronization

extension StashDBViewModel {
    /// Main entry point for starting/refreshing a server connection
    func initializeServerConnection() {
        guard !isInitializing else { return }
        isInitializing = true
        
        AppLog.debug("🚀 Starting staggered server initialization...")
        // A server seen for the first time: what it understands decides the first queries.
        if let id = ServerConfigManager.shared.activeConfig?.id, ServerAccess.stored(for: id) == nil {
            Task { @MainActor in
                await StashServerCapabilities.refresh()
                self.loadInitialData()
            }
        } else {
            Task { await StashServerCapabilities.refresh() }
            loadInitialData()
        }
    }

    private func loadInitialData() {
        // 1. First, fetch saved filters as they are needed for dashboard row queries
        fetchSavedFilters { [weak self] success in
            guard let self = self else { return }
            
            // 2. Once filters are done (or failed), fetch statistics
            self.fetchStatistics { [weak self] success in
                guard let self = self else { return }
                
                // 3. Mark initialization as done so rows can start loading
                // Fetching rows will happen automatically via HomeRowView's .onChange(of: savedFilters)
                // but we can also trigger a broad reload if needed.
                DispatchQueue.main.async {
                    self.isLoading = false
                    self.isInitializing = false
                    AppLog.debug("✅ Staggered initialization sequence completed")
                    NotificationCenter.default.post(name: .stashServerInitializationFinished, object: nil)
                }
            }
        }
    }
    
    @objc func handleServerChange() {
        Task { @MainActor in
            await GraphQLClient.shared.cancelAllRequests()
            self.isLoading = true
            self.resetData()
            AppLog.debug("🔄 StashDBViewModel reset due to server change")
            self.initializeServerConnection()
        }
    }
    
    func testConnection(force: Bool = false) {
        guard let config = ServerConfigManager.shared.loadConfig(),
              config.hasValidConfig else {
            errorMessage = tr("hint_server_configuration_is_missing_or")
            AppLog.error("❌ Test connection: No valid server configuration found")
            return
        }

        // Passive checks (onAppear / init across many VM instances) are throttled
        // per server — the version does not change within a session.
        if !force {
            if let last = Self.lastConnectionCheckByServer[config.id],
               Date().timeIntervalSince(last) < Self.connectionCheckInterval {
                AppLog.debug("📱 Skipping throttled connection check (\(Int(Date().timeIntervalSince(last)))s ago)")
                return
            }
            Self.lastConnectionCheckByServer[config.id] = Date()
        }

        testConnection(with: config)
    }

    nonisolated private static let connectionCheckInterval: TimeInterval = 300
    nonisolated private static let lastConnectionCheckStore = Mutex<[UUID: Date]>([:])
    nonisolated private static var lastConnectionCheckByServer: [UUID: Date] {
        get { lastConnectionCheckStore.withLock { $0 } }
        set { lastConnectionCheckStore.withLock { $0 = newValue } }
    }

    func testConnection(with customConfig: ServerConfig) {
        isLoading = true // Show loading state during connection test
        errorMessage = nil

        // GraphQL query for version
        let versionQuery = GraphQLQueries.serverVersionQuery

        let urlString = "\(customConfig.baseURL)/graphql"
        // AppLog.debug("📱 Testing connection with custom config to: \(urlString)")
        // AppLog.debug("📱 Server config: Type=\(customConfig.connectionType), Domain=\(customConfig.domain), IP=\(customConfig.ipAddress), Port=\(customConfig.port)")

        guard let url = URL(string: urlString) else {
            errorMessage = tr("invalid_url_arg", urlString)
            // isLoading = false
            return
        }

        var request = stashRequest(to: url, config: customConfig)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        // Add API Key if available
        if let apiKey = customConfig.secureApiKey, !apiKey.isEmpty {
            AppLog.debug("📱 Test connection using \(AppLog.redacted(apiKey, label: "ApiKey"))")
        }

        request.httpBody = versionQuery.data(using: .utf8)
        AppLog.debug("📱 Testing version query against \(urlString)")

        StashNetworking.session.dataTaskPublisher(for: request)
            .tryMap { data, response in
                // Debug: Show server response
                if let httpResponse = response as? HTTPURLResponse {
                    AppLog.debug("📱 Test Status Code: \(httpResponse.statusCode)")
                }
                #if DEBUG
                if let responseString = String(data: data, encoding: .utf8) {
                    AppLog.debug("📱 Server response: \(responseString.prefix(500))")
                }
                #endif
                // A reachable host is not a connection: only Stash's version answer passes.
                if case .failure(let message) = StashConnectionProbe.evaluate(data: data, response: response, error: nil) {
                    throw StashConnectionProbeError(message: message)
                }
                return data
            }
            .decode(type: VersionResponse.self, decoder: JSONDecoder())
            .receive(on: DispatchQueue.main)
            .sink { [weak self] completion in
                self?.isLoading = false
                switch completion {
                case .finished:
                    break
                case .failure(let error):
                    // Handle Timeout specifically
                    if let urlError = error as? URLError, urlError.code == .timedOut {
                         self?.serverStatus = tr("not_connected_timeout")
                         self?.isServerConnected = false
                         self?.errorMessage = tr("hint_connection_timed_out_after_30")
                    } else {
                        AppLog.error("❌ Connection Error: \(error.localizedDescription)")
                        self?.isServerConnected = false
                        self?.handleError(error)
                    }
                }
            } receiveValue: { [weak self] response in
                self?.isLoading = false
                let version = response.data?.version.version ?? tr("unknown")
                AppLog.debug("📱 Version erhalten: \(version)")
                self?.serverStatus = tr("connected_version_arg", version)
                StashServerCapabilities.record(version: version, serverID: customConfig.id)
                self?.isServerConnected = true
                self?.errorMessage = nil // Clear error on success
            }
            .store(in: &cancellables)
    }

    func fetchStatistics(completion: ((Bool) -> Void)? = nil) {
        // Prevent redundant fetches within 3 seconds
        if isFetchingStats { 
            completion?(false)
            return 
        }
        if let last = lastStatsFetch, Date().timeIntervalSince(last) < 3.0 {
            completion?(true)
            return
        }
        
        isFetchingStats = true
        errorMessage = nil // Clear error when starting
        let statisticsQuery = GraphQLQueries.serverStatsQuery

        performGraphQLQuery(query: statisticsQuery) { [weak self] (response: StashStatisticsResponse?) in
            guard let self = self else { return }
            self.isFetchingStats = false
            self.lastStatsFetch = Date()

            if let stats = response?.data?.stats {
                DispatchQueue.main.async {
                    self.statistics = stats
                    self.errorMessage = nil
                    self.fetchMarkerCountStandalone()
                    completion?(true)
                }
            } else {
                DispatchQueue.main.async {
                    self.errorMessage = self.errorMessage ?? tr("statistics_could_not_be_loaded")
                    completion?(false)
                }
            }
        }
    }

    private var cachedMarkerCountKey: String {
        let serverID = ServerConfigManager.shared.activeConfig?.id.uuidString ?? "default"
        return "cachedMarkerCount_\(serverID)"
    }

    private func fetchMarkerCountStandalone() {
        // Apply cached value immediately so the card never shows 0
        let cached = UserDefaults.standard.integer(forKey: cachedMarkerCountKey)
        if cached > 0 {
            DispatchQueue.main.async {
                guard let current = self.statistics, current.sceneMarkerCount == nil else { return }
                self.statistics = Statistics(
                    sceneCount: current.sceneCount,
                    scenesSize: current.scenesSize,
                    scenesDuration: current.scenesDuration,
                    imageCount: current.imageCount,
                    imagesSize: current.imagesSize,
                    galleryCount: current.galleryCount,
                    performerCount: current.performerCount,
                    studioCount: current.studioCount,
                    groupCount: current.groupCount,
                    movieCount: current.movieCount,
                    tagCount: current.tagCount,
                    totalOCount: current.totalOCount,
                    totalPlayDuration: current.totalPlayDuration,
                    totalPlayCount: current.totalPlayCount,
                    scenesPlayed: current.scenesPlayed,
                    sceneMarkerCount: cached
                )
            }
        }

        let markersCountQuery = GraphQLQueries.findSceneMarkersCountQuery
        performGraphQLQuery(query: markersCountQuery) { [weak self] (response: MarkersResponse?) in
            guard let self = self, let count = response?.data?.findSceneMarkers.count else { return }
            UserDefaults.standard.set(count, forKey: self.cachedMarkerCountKey)
            DispatchQueue.main.async {
                guard let current = self.statistics else { return }
                self.statistics = Statistics(
                    sceneCount: current.sceneCount,
                    scenesSize: current.scenesSize,
                    scenesDuration: current.scenesDuration,
                    imageCount: current.imageCount,
                    imagesSize: current.imagesSize,
                    galleryCount: current.galleryCount,
                    performerCount: current.performerCount,
                    studioCount: current.studioCount,
                    groupCount: current.groupCount,
                    movieCount: current.movieCount,
                    tagCount: current.tagCount,
                    totalOCount: current.totalOCount,
                    totalPlayDuration: current.totalPlayDuration,
                    totalPlayCount: current.totalPlayCount,
                    scenesPlayed: current.scenesPlayed,
                    sceneMarkerCount: count
                )
            }
        }
    }
}
