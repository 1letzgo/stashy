//
//  NetworkError.swift
//  stashy
//

import Foundation

// MARK: - Network Errors

enum NetworkError: Error {
    case invalidURL
    case noData
    case decodingError
    case serverError(String)
    case networkError(Error)

    var localizedDescription: String {
        switch self {
        case .invalidURL: return tr("invalid_server_url")
        case .noData: return tr("empty_data_received_from_server")
        case .decodingError: return tr("error_processing_server_response")
        case .serverError(let message): return tr("server_error_arg", message)
        case .networkError(let error): return tr("network_error_arg", error.localizedDescription)
        }
    }
}
