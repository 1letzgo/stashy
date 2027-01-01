//
//  GraphQLClient.swift
//  stashy
//

import Foundation

// MARK: - Network Errors

enum GraphQLNetworkError: LocalizedError {
    case noServerConfig
    case invalidURL
    case unauthorized
    case serverError(statusCode: Int, message: String?)
    case graphQLError(message: String)
    /// The server does not know a field of the query (an older or newer Stash). `serverMessages`
    /// are Stash's own, untranslated texts — match on these, never on `localizedDescription`.
    case schemaMismatch(serverMessages: [String])
    /// The account's role does not allow this (Stasharr).
    case forbidden
    case decodingError(Error)
    case networkError(Error)
    case timeout

    var errorDescription: String? {
        switch self {
        case .noServerConfig:
            return tr("hint_server_configuration_is_missing_or")
        case .invalidURL:
            return tr("invalid_server_url")
        case .unauthorized:
            return tr("hint_api_key_is_invalid_or")
        case .serverError(let code, let message):
            return tr("server_error_arg_arg", code, message ?? tr("unknown"))
        case .graphQLError(let message):
            return tr("graphql_error_arg", message)
        case .schemaMismatch:
            return tr("graphql_error_arg", tr("error_graphql_schema_not_compatible"))
        case .forbidden:
            return tr("error_account_not_allowed")
        case .decodingError(let error):
            return tr("error_decode_response_arg", error.localizedDescription)
        case .networkError(let error):
            if let urlError = error as? URLError {
                switch urlError.code {
                case .notConnectedToInternet:
                    return tr("empty_internet_connection")
                case .cannotConnectToHost:
                    return tr("hint_server_not_reachable_check_ip")
                case .timedOut:
                    return tr("confirm_connection_timed_out_is_server")
                default:
                    return tr("network_error_arg", urlError.localizedDescription)
                }
            }
            return tr("network_error_arg", error.localizedDescription)
        case .timeout:
            return tr("request_timed_out")
        }
    }
}

// MARK: - SSL Trust Delegate

/// Accepts self-signed certificates for local / private Stash servers only. Every public host
/// — domain or IP — falls back to standard TLS validation, so nothing on the internet can
/// present a forged certificate.
final class StashTrustDelegate: NSObject, URLSessionDelegate {

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust else {
            completionHandler(.performDefaultHandling, nil)
            return
        }

        if Self.acceptsSelfSigned(host: challenge.protectionSpace.host) {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.performDefaultHandling, nil)
        }
    }

    /// True for hosts that can only be reached from the local network: loopback, mDNS (`.local`),
    /// the private IPv4 ranges, the CGNAT range Tailscale uses, and private / link-local IPv6.
    static func acceptsSelfSigned(host: String) -> Bool {
        var normalizedHost = host.lowercased()
        // URL hosts may carry IPv6 brackets and a zone id ("[fe80::1%en0]").
        normalizedHost = normalizedHost.trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        if let zone = normalizedHost.firstIndex(of: "%") {
            normalizedHost = String(normalizedHost[..<zone])
        }

        if normalizedHost == "localhost" || normalizedHost.hasSuffix(".local") { return true }
        if normalizedHost.contains(":") { return isLocalIPv6(normalizedHost) }

        let octets = normalizedHost.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4, octets.allSatisfy({ (0...255).contains($0) }) else { return false }
        switch (octets[0], octets[1]) {
        case (127, _), (10, _): return true
        case (192, 168): return true
        case (172, 16...31): return true
        // 100.64.0.0/10 — carrier-grade NAT, the range Tailscale hands out.
        case (100, 64...127): return true
        default: return false
        }
    }

    /// `::1`, unique local `fc00::/7` (fc…, fd…) and link-local `fe80::/10` (fe8…–feb…).
    private static func isLocalIPv6(_ host: String) -> Bool {
        if host == "::1" { return true }
        let firstGroup = host.split(separator: ":", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        guard !firstGroup.isEmpty, let value = UInt16(firstGroup, radix: 16) else { return false }
        if value & 0xFE00 == 0xFC00 { return true }
        if value & 0xFFC0 == 0xFE80 { return true }
        return false
    }
}

// MARK: - Session Factory

/// `nonisolated`: wird aus dem `GraphQLClient`-Actor und aus nonisolated
/// Init-Kontexten heraus aufgerufen.
nonisolated enum StashSessionFactory {
    static func make(timeout: TimeInterval = 30.0) -> URLSession {
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = timeout
        config.timeoutIntervalForResource = timeout * 2
        config.waitsForConnectivity = false
        config.allowsCellularAccess = true
        config.allowsConstrainedNetworkAccess = true
        config.allowsExpensiveNetworkAccess = true
        return URLSession(configuration: config, delegate: StashTrustDelegate(), delegateQueue: nil)
    }
}

// MARK: - GraphQL Client

actor GraphQLClient {
    static let shared = GraphQLClient()

    private var session: URLSession
    private let timeout: TimeInterval
    private let reportsForbidden: Bool
    static let maxDatabaseRetries = 3

    init(session: URLSession? = nil, timeout: TimeInterval = 30.0, reportsForbidden: Bool = true) {
        self.timeout = timeout
        self.reportsForbidden = reportsForbidden
        self.session = session ?? StashSessionFactory.make(timeout: timeout)
    }

    /// Cancel all pending requests and reset the session.
    /// Useful when switching servers to prevent old data from being processed.
    func cancelAllRequests() {
        session.invalidateAndCancel()
        self.session = StashSessionFactory.make(timeout: timeout)
        AppLog.debug("📱 GraphQL: Cancelled all pending requests and reset session")
    }

    // MARK: - Async/Await API

    /// Execute a GraphQL query and decode the response.
    ///
    /// `nonisolated`: the network round trip stays on the actor (`executeRaw`), but the
    /// decode runs in the caller's isolation. The tvOS target defaults every type to
    /// `@MainActor`, so a `Decodable` conformance decoded *inside* this actor would be an
    /// isolated-conformance violation (an error in Swift 6 mode).
    nonisolated func execute<T: Decodable>(
        query: String,
        variables: [String: Any]? = nil
    ) async throws -> T {
        let data = try await executeRaw(query: query, variables: variables)
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw GraphQLNetworkError.decodingError(error)
        }
    }

    /// Execute a GraphQL query and return raw data
    func executeRaw(query: String, variables: [String: Any]? = nil) async throws -> Data {
        try await Self.withDatabaseRetry {
            let request = try await buildRequest(query: query, variables: variables)
            return try await performRequest(request)
        }
    }

    /// Execute a GraphQL mutation using async/await
    func performMutation(
        mutation: String,
        variables: [String: Any]
    ) async throws -> [String: StashJSONValue] {
        var body: [String: Any] = ["query": mutation]
        body["variables"] = variables

        guard let bodyData = try? JSONSerialization.data(withJSONObject: body),
              let bodyString = String(data: bodyData, encoding: .utf8) else {
            throw GraphQLNetworkError.decodingError(NSError(domain: "JSONEncoding", code: -1))
        }

        return try await Self.withDatabaseRetry {
            let request = try await buildRequest(query: bodyString, variables: nil)
            let data = try await performRequest(request)
            do {
                return try JSONDecoder().decode([String: StashJSONValue].self, from: data)
            } catch {
                throw GraphQLNetworkError.decodingError(error)
            }
        }
    }

    // MARK: - Completion Handler API (For existing code)

    /// Execute a GraphQL query with completion handler (for gradual migration)
    nonisolated func execute<T: Decodable>(
        query: String,
        variables: [String: Any]? = nil,
        completion: @escaping (Result<T, GraphQLNetworkError>) -> Void
    ) {
        Task {
            do {
                let result: T = try await execute(query: query, variables: variables)
                await MainActor.run {
                    completion(.success(result))
                }
            } catch {
                await MainActor.run {
                    completion(.failure(error as? GraphQLNetworkError ?? .networkError(error)))
                }
            }
        }
    }

    // MARK: - Retry

    struct DatabaseLockedError: Error {}

    /// Retries an operation only when SQLite reports a locked database
    /// (a transient condition common with Stash's storage engine).
    /// Cancellation and all other errors propagate immediately.
    static func withDatabaseRetry<T>(
        maxAttempts: Int = GraphQLClient.maxDatabaseRetries,
        _ operation: () async throws -> T
    ) async throws -> T {
        var attempt = 0
        while true {
            do {
                return try await operation()
            } catch is DatabaseLockedError {
                attempt += 1
                guard attempt < maxAttempts else {
                    AppLog.error("GraphQL: Database is locked after \(attempt) attempts")
                    throw GraphQLNetworkError.graphQLError(message: "Database is locked")
                }
                let waitNanos = UInt64(attempt) * 500_000_000
                AppLog.debug("⚠️ GraphQL: Database is locked. Retrying in \(waitNanos / 1_000_000)ms (Attempt \(attempt))")
                try await Task.sleep(nanoseconds: waitNanos)
            }
        }
    }

    // MARK: - Private Helpers

    private func performRequest(_ request: URLRequest) async throws -> Data {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch {
            // Maybe the address in use stopped answering (left or joined the home network).
            if let code = (error as? URLError)?.code, code != .cancelled {
                ServerEndpointSelector.shared.noteConnectionFailure()
            }
            throw error
        }

        if Self.isDatabaseLocked(data: data) {
            throw DatabaseLockedError()
        }

        try validateResponse(response, data: data)
        return data
    }

    private nonisolated static func isDatabaseLocked(data: Data) -> Bool {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let errors = json["errors"] as? [[String: Any]] else {
            return false
        }

        for error in errors {
            if let message = error["message"] as? String,
               message.lowercased().contains("database is locked") {
                return true
            }
        }
        return false
    }

    private func buildRequest(query: String, variables: [String: Any]?) async throws -> URLRequest {
        // Local or regular address: wait for the answer when it is being decided (max. 2 s).
        await ServerEndpointSelector.shared.settle()
        let (urlString, authHeaders) = await MainActor.run { () -> (String?, [String: String]) in
            guard let config = ServerConfigManager.shared.loadConfig(),
                  config.hasValidConfig else {
                return (nil, [:])
            }
            // ApiKey plus the server's custom headers (SSO / reverse proxy).
            return ("\(config.baseURL)/graphql", config.requestHeaders())
        }

        guard let urlString = urlString, let url = URL(string: urlString) else {
            throw GraphQLNetworkError.noServerConfig
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = timeout
        request.cachePolicy = URLRequest.CachePolicy.reloadIgnoringLocalCacheData

        for (name, value) in authHeaders where name.caseInsensitiveCompare("Content-Type") != .orderedSame {
            request.setValue(value, forHTTPHeaderField: name)
        }
        #if DEBUG
        if let apiKey = authHeaders["ApiKey"] {
            AppLog.debug("📱 GraphQL: Using \(AppLog.redacted(apiKey, label: "ApiKey"))")
        }
        #endif

        if let variables = variables {
            let body: [String: Any] = [
                "query": query,
                "variables": FilterMapper.queryVariables(variables)
            ]
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        } else {
            request.httpBody = Self.mappedPrebuiltBody(query) ?? query.data(using: .utf8)
        }

        #if DEBUG
        AppLog.debug("📱 GraphQL request to: \(urlString)")
        #endif

        return request
    }

    /// Most list fetches hand over a finished JSON body (`{"query":…,"variables":…}`) as `query`.
    /// Its variables get the same last step as separately passed ones (`FilterMapper.queryVariables`:
    /// Folder → `files_filter.parent_folder`, age / birth year in a performers sub-filter →
    /// `birthdate`). Nil when `body` is not such a JSON body or nothing changed.
    nonisolated static func mappedPrebuiltBody(_ body: String) -> Data? {
        guard body.first == "{", let data = body.data(using: .utf8),
              var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let variables = object["variables"] as? [String: Any] else { return nil }
        let mapped = FilterMapper.queryVariables(variables)
        guard !NSDictionary(dictionary: mapped).isEqual(to: variables) else { return nil }
        object["variables"] = mapped
        return try? JSONSerialization.data(withJSONObject: object)
    }

    private nonisolated func validateResponse(_ response: URLResponse, data: Data) throws {
        guard let httpResponse = response as? HTTPURLResponse else {
            return
        }

        #if DEBUG
        AppLog.debug("📱 GraphQL Status Code: \(httpResponse.statusCode)")
        if let str = String(data: data, encoding: .utf8) {
            AppLog.debug("📱 GraphQL Response: \(str.prefix(500))")
        }
        #endif

        switch httpResponse.statusCode {
        case 200...299:
            try throwOnFatalGraphQLErrors(in: data)

        case 422:
            // Stash's answer to a query it does not understand, with the reason in the body.
            try throwOnFatalGraphQLErrors(in: data)
            throw GraphQLNetworkError.serverError(statusCode: 422, message: String(data: data, encoding: .utf8))

        case 401:
            NotificationCenter.default.post(name: NSNotification.Name("AuthError401"), object: nil)
            throw GraphQLNetworkError.unauthorized

        default:
            let message = String(data: data, encoding: .utf8)
            throw GraphQLNetworkError.serverError(statusCode: httpResponse.statusCode, message: message)
        }
    }

    nonisolated static func isForbidden(_ message: String) -> Bool {
        message.contains("your account does not have permission for this action")
    }

    /// Throws when the response carries GraphQL errors *without* usable data
    /// (i.e. `"data"` is null or absent). Partial errors alongside real data are tolerated.
    private nonisolated func throwOnFatalGraphQLErrors(in data: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let errors = object["errors"] as? [[String: Any]], !errors.isEmpty else {
            return
        }
        let messages = errors.compactMap { $0["message"] as? String }
        let fields = (object["data"] as? [String: Any])?.values
        // Before the check below: a refused mutation with a nullable result answers
        // `{"data": {"sceneUpdate": null}}`, which would pass for a success.
        if messages.contains(where: Self.isForbidden), fields?.allSatisfy({ $0 is NSNull }) ?? true {
            if reportsForbidden {
                NotificationCenter.default.post(name: .stashRequestForbidden, object: nil)
            }
            throw GraphQLNetworkError.forbidden
        }
        guard fields == nil else { return }

        if messages.contains(where: { $0.contains("Cannot query field") }) {
            throw GraphQLNetworkError.schemaMismatch(serverMessages: messages)
        }
        throw GraphQLNetworkError.graphQLError(message: messages.first ?? tr("error_query_failed"))
    }
}
