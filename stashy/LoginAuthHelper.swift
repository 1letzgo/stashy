//
//  LoginAuthHelper.swift
//  stashy
//
//  Created for login-based API key retrieval
//

import Foundation

class LoginAuthHelper {
    static let shared = LoginAuthHelper()
    
    private init() {}
    
    enum LoginError: LocalizedError {
        case invalidURL
        case loginFailed(String)
        case noData
        case apiKeyNotFound
        /// The account has no key it may read (Stasharr: only admins make them).
        case accountHasNoKey
        /// The account asks for a second sign-in step, which stashy does not offer.
        case twoStepRequired
        case tooManyAttempts(seconds: Int)
        case connectionError(Error)
        
        var errorDescription: String? {
            switch self {
            case .invalidURL: return tr("invalid_server_url")
            case .loginFailed(let msg): return tr("login_failed_arg", msg)
            case .noData: return tr("empty_data_received_from_server")
            case .apiKeyNotFound: return tr("hint_api_key_not_found_in")
            case .accountHasNoKey: return tr("error_login_account_has_no_key")
            case .twoStepRequired: return tr("error_login_two_step")
            case .tooManyAttempts(let seconds): return tr("hint_too_many_attempts_try_again", seconds)
            case .connectionError(let error): return error.localizedDescription
            }
        }
    }
    
    /// Authenticates with username/password and retrieves the API Key via GraphQL
    func fetchAPIKey(baseURL: String, username: String, password: String, extraHeaders: [String: String] = [:]) async throws -> String {
        let sessionConfig = URLSessionConfiguration.default
        sessionConfig.httpCookieAcceptPolicy = .always
        sessionConfig.httpShouldSetCookies = true
        
        let session = URLSession(configuration: sessionConfig)
        
        // 1. Perform Login
        guard var loginURL = URL(string: baseURL) else {
            throw LoginError.invalidURL
        }
        loginURL.appendPathComponent("login")
        
        var loginRequest = URLRequest(url: loginURL)
        loginRequest.httpMethod = "POST"
        loginRequest.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        // Custom headers (SSO / reverse proxy) must reach the login endpoint too.
        for (name, value) in extraHeaders { loginRequest.setValue(value, forHTTPHeaderField: name) }
        
        // `.urlQueryAllowed` leaves "&", "+" and "=" as they are, which cuts such a password short.
        let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        let encode = { (text: String) in text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? "" }
        let loginBody = "username=\(encode(username))&password=\(encode(password))"
        loginRequest.httpBody = loginBody.data(using: .utf8)
        
        let (_, loginResponse) = try await session.data(for: loginRequest)
        
        guard let httpLoginResponse = loginResponse as? HTTPURLResponse else {
            throw LoginError.noData
        }
        
        // Stasharr: signing in needs a code from the authenticator app as well.
        if httpLoginResponse.value(forHTTPHeaderField: "X-Stasharr-Two-Step") != nil {
            throw LoginError.twoStepRequired
        }
        if httpLoginResponse.statusCode == 429 {
            let wait = httpLoginResponse.value(forHTTPHeaderField: "Retry-After").flatMap { Int($0) }
            throw LoginError.tooManyAttempts(seconds: wait ?? 60)
        }
        if httpLoginResponse.statusCode != 200 {
            throw LoginError.loginFailed(tr("error_server_returned_status_code_arg", httpLoginResponse.statusCode))
        }
        
        // 2. Fetch API Key via GraphQL
        guard var gqlURL = URL(string: baseURL) else {
            throw LoginError.invalidURL
        }
        gqlURL.appendPathComponent("graphql")
        
        var gqlRequest = URLRequest(url: gqlURL)
        gqlRequest.httpMethod = "POST"
        gqlRequest.setValue("application/json", forHTTPHeaderField: "Content-Type")
        for (name, value) in extraHeaders { gqlRequest.setValue(value, forHTTPHeaderField: name) }
        
        let query = """
        {"query": "{ configuration { general { apiKey } } }"}
        """
        gqlRequest.httpBody = query.data(using: .utf8)
        
        let (gqlData, gqlResponse) = try await session.data(for: gqlRequest)
        
        guard let httpGqlResponse = gqlResponse as? HTTPURLResponse else {
            throw LoginError.noData
        }
        
        if httpGqlResponse.statusCode != 200 {
            throw LoginError.loginFailed(tr("error_graphql_request_failed_arg", httpGqlResponse.statusCode))
        }
        
        // Parse the response
        do {
            if let json = try JSONSerialization.jsonObject(with: gqlData) as? [String: Any],
               let data = json["data"] as? [String: Any],
               let configuration = data["configuration"] as? [String: Any],
               let general = configuration["general"] as? [String: Any],
               let apiKey = general["apiKey"] as? String {
                
                if apiKey.isEmpty {
                    throw await Self.isLimitedAccount(at: gqlRequest, session: session)
                        ? LoginError.accountHasNoKey : LoginError.apiKeyNotFound
                }
                return apiKey
            } else {
                throw LoginError.apiKeyNotFound
            }
        } catch let error as LoginError {
            throw error
        } catch {
            throw LoginError.connectionError(error)
        }
    }

    /// True for a Stasharr account that is not an admin: the server hides the key from it. Plain
    /// Stash does not know `me`, and an empty key there means that none was made yet.
    private static func isLimitedAccount(at template: URLRequest, session: URLSession) async -> Bool {
        var request = template
        request.httpBody = Data(#"{"query": "{ me { role } }"}"#.utf8)
        guard let (body, _) = try? await session.data(for: request),
              let json = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
              let me = (json["data"] as? [String: Any])?["me"] as? [String: Any],
              let role = me["role"] as? String else { return false }
        return role != ServerAccess.Role.admin.rawValue
    }
}
