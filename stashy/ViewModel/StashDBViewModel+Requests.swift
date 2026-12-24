//
//  StashDBViewModel+Requests.swift
//  stashy
//

import Foundation

extension StashDBViewModel {
    /// The JSON text of a GraphQL request, as `performGraphQLQuery` takes it.
    nonisolated static func requestBody(_ query: String, _ variables: [String: Any]) -> String? {
        guard let data = try? JSONSerialization.data(withJSONObject: ["query": query, "variables": variables]) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    func performGraphQLMutationSilent(query: String, completion: @escaping ([String: StashJSONValue]?) -> Void) {
        // Route through GraphQLClient so server-switch cancelAllRequests() covers mutations.
        GraphQLClient.shared.execute(query: query) { (result: Result<[String: StashJSONValue], GraphQLNetworkError>) in
            switch result {
            case .success(let decoded):
                completion(decoded)
            case .failure:
                completion(nil)
            }
        }
    }
    
    func performGraphQLQuery<T: Decodable>(
        query: String,
        clearsGlobalErrorMessageOnStart: Bool = true,
        setsGlobalLoading: Bool = true,
        completion: @escaping (T?) -> Void
    ) {
        guard ServerConfigManager.shared.loadConfig()?.hasValidConfig == true else {
            errorMessage = tr("hint_server_configuration_is_missing_or")
            AppLog.error("❌ No valid server configuration found")
            completion(nil)
            return
        }

        if setsGlobalLoading {
            isLoading = true
        }
        if clearsGlobalErrorMessageOnStart {
            errorMessage = nil
        }

        // Delegate to new GraphQLClient
        GraphQLClient.shared.execute(query: query) { [weak self] (result: Result<T, GraphQLNetworkError>) in
            DispatchQueue.main.async {
                if setsGlobalLoading {
                    self?.isLoading = false
                }
                switch result {
                case .success(let response):
                    completion(response)
                case .failure(let error):
                    AppLog.debug("📱 GraphQL Error: \(error)")
                    self?.handleNetworkError(error)
                    completion(nil)
                }
            }
        }
    }
    
    /// Requests cancelled by a server switch (`cancelAllRequests`) answer after `resetData`; they are not failures.
    func isCancellation(_ error: GraphQLNetworkError) -> Bool {
        guard case .networkError(let underlying) = error else { return false }
        if underlying is CancellationError { return true }
        return (underlying as? URLError)?.code == .cancelled
    }

    func handleNetworkError(_ error: GraphQLNetworkError) {
        if isCancellation(error) { return }
        errorMessage = error.errorDescription
        serverStatus = tr("error_connection")
        // "AuthError401" is posted once by GraphQLClient.validateResponse.
    }

    func handleError(_ error: Error) {
        AppLog.debug("📱 StashDB Error: \(error)")
        
        if let probeError = error as? StashConnectionProbeError {
            errorMessage = probeError.message
            serverStatus = tr("error_connection")
            return
        }
        if let urlError = error as? URLError {
            let urlContext = ServerConfigManager.shared.loadConfig()?.baseURL ?? tr("unknown_url")
            switch urlError.code {
            case .notConnectedToInternet:
                errorMessage = tr("empty_internet_connection")
            case .cannotConnectToHost:
                errorMessage = tr("hint_server_not_reachable_arg_check", urlContext)
            case .timedOut:
                errorMessage = tr("confirm_connection_timed_out_arg_is", urlContext)
            default:
                errorMessage = tr("network_error_arg_arg", urlError.localizedDescription, urlContext)
            }
        } else if let decodingError = error as? DecodingError {
            AppLog.debug("📱 Decoding Error: \(decodingError)")
            errorMessage = tr("error_process_server_response")
        } else {
            errorMessage = tr("error_arg", error.localizedDescription)
        }
        serverStatus = tr("error_connection")
    }
}
