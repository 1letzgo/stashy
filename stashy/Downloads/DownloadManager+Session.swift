//
//  DownloadManager+Session.swift
//  stashy
//

import SwiftUI
import Combine

#if !os(tvOS)
extension DownloadManager: URLSessionDownloadDelegate {
    /// Same certificate rule as browsing and playback (`StashTrustDelegate`): a self-signed
    /// certificate is accepted for local / private servers, everything else validates normally.
    /// Without it an HTTPS download from e.g. 192.168.x.x failed although the scene played.
    nonisolated func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        Self.handleServerTrust(challenge, completionHandler: completionHandler)
    }

    /// Background sessions can deliver the challenge per task instead of per session.
    nonisolated func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        Self.handleServerTrust(challenge, completionHandler: completionHandler)
    }

    nonisolated private static func handleServerTrust(
        _ challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              StashTrustDelegate.acceptsSelfSigned(host: challenge.protectionSpace.host) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        completionHandler(.useCredential, URLCredential(trust: trust))
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        guard let (id, destination) = taskMap.get(downloadTask.taskIdentifier) else { return }

        // A 401 / 404 / 500 also "finishes" with a file: the error body. Stored as the video it
        // would count as downloaded and win over the server from then on.
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            AppLog.error("❌ DownloadManager: HTTP \(http.statusCode) for download \(id)")
            try? FileManager.default.removeItem(at: location)
            _ = taskMap.remove(downloadTask.taskIdentifier)
            Task { @MainActor in
                self.completionHandlers[id]?(false)
                self.progressHandlers.removeValue(forKey: id)
                self.completionHandlers.removeValue(forKey: id)
            }
            return
        }

        do {
            if FileManager.default.fileExists(atPath: destination.path) {
                try? FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            
            // Success: Remove task from map and notify
            _ = taskMap.remove(downloadTask.taskIdentifier)
            
            Task { @MainActor in
                self.completionHandlers[id]?(true)
                self.progressHandlers.removeValue(forKey: id)
                self.completionHandlers.removeValue(forKey: id)
            }
        } catch {
            AppLog.error("❌ DownloadManager: Failed to move file: \(error)")
            // Failure: Remove task from map and notify
            _ = taskMap.remove(downloadTask.taskIdentifier)
            
            Task { @MainActor in
                self.completionHandlers[id]?(false)
                self.progressHandlers.removeValue(forKey: id)
                self.completionHandlers.removeValue(forKey: id)
            }
        }
    }
    
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let progress: Double
        if totalBytesExpectedToWrite > 0 {
            progress = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        } else {
            progress = 0.0
        }
        
        // Debug log moved to check if needed, but keeping logic clean first
        // AppLog.debug("📥 Download Progress: \(totalBytesWritten) / \(totalBytesExpectedToWrite) (...)")
        
        if let (id, _) = taskMap.get(downloadTask.taskIdentifier) {
            let isFinal = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
            let now = CFAbsoluteTimeGetCurrent()
            let deliver = progressThrottle.withLock { last -> Bool in
                if isFinal {
                    last.removeValue(forKey: id)
                    return true
                }
                if let t = last[id], now - t < 0.25 { return false }
                last[id] = now
                return true
            }
            guard deliver else { return }
            Task { @MainActor in
                self.progressHandlers[id]?(progress, totalBytesWritten, totalBytesExpectedToWrite)
            }
        }
    }
    
    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let capturedError = error {
            AppLog.error("❌ DownloadManager: Task \(task.taskIdentifier) completed with error: \(capturedError)")
            
            if let (id, _) = taskMap.remove(task.taskIdentifier) {
                Task { @MainActor in
                    self.completionHandlers[id]?(false)
                    self.progressHandlers.removeValue(forKey: id)
                    self.completionHandlers.removeValue(forKey: id)
                }
            }
        }
    }
    
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        #if os(iOS)
        Task { @MainActor in
            if let appDelegate = UIApplication.shared.delegate as? AppDelegate,
               let completionHandler = appDelegate.backgroundSessionCompletionHandler {
                appDelegate.backgroundSessionCompletionHandler = nil
                completionHandler()
            }
        }
        #endif
    }
}
#endif
