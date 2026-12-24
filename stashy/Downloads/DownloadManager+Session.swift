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
        guard let tag = DownloadTransferTag(downloadTask.taskDescription) else { return }

        // A 401 / 404 / 500 also "finishes" with a file: the error body. Stored as the video it
        // would count as downloaded and win over the server from then on.
        if let http = downloadTask.response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            AppLog.error("❌ DownloadManager: HTTP \(http.statusCode) for download \(tag.entry)")
            // Only a busy or starting server is worth another try on its own.
            transferEnded(tag, success: false, canRetry: http.statusCode >= 500 || http.statusCode == 429)
            return
        }

        let destination = downloadsRoot.appendingPathComponent(tag.path)
        do {
            // The folder is gone when the download was cancelled; then this fails, as it should.
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.moveItem(at: location, to: destination)
            transferEnded(tag, success: true, canRetry: false)
        } catch {
            AppLog.error("❌ DownloadManager: Failed to move file: \(error)")
            transferEnded(tag, success: false, canRetry: false)
        }
    }

    nonisolated private func transferEnded(_ tag: DownloadTransferTag, success: Bool, canRetry: Bool) {
        progressThrottle.withLock { _ = $0.removeValue(forKey: tag.token) }
        Task { @MainActor in
            switch tag.kind {
            case .image:
                self.imageWaiters.removeValue(forKey: tag.token)?.resume(returning: success)
            case .thumbnail:
                if success { self.thumbnailArrived(tag) }
            case .video:
                // The other server files its videos itself once it is active again.
                guard tag.server == self.storeServerKey else { return }
                self.sceneTransferEnded(tag, success: success, canRetry: canRetry)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        guard let tag = DownloadTransferTag(downloadTask.taskDescription), tag.kind != .thumbnail else { return }
        let progress = totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : 0
        let isFinal = totalBytesExpectedToWrite > 0 && totalBytesWritten >= totalBytesExpectedToWrite
        let now = CFAbsoluteTimeGetCurrent()
        let deliver = progressThrottle.withLock { last -> Bool in
            if !isFinal, let t = last[tag.token], now - t < 0.25 { return false }
            last[tag.token] = now
            return true
        }
        guard deliver else { return }
        Task { @MainActor in
            if tag.kind == .video {
                self.updateSceneProgress(tag, progress: progress, written: totalBytesWritten, total: totalBytesExpectedToWrite)
            } else {
                self.updateImageSpeed(tag, written: totalBytesWritten)
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error, let tag = DownloadTransferTag(task.taskDescription) else { return }
        AppLog.error("❌ DownloadManager: Task \(task.taskIdentifier) completed with error: \(error)")
        // Swiping the app away or losing the connection leaves data the next attempt continues.
        if tag.kind == .video, let resumeData = (error as NSError).userInfo[NSURLSessionDownloadTaskResumeData] as? Data {
            try? resumeData.write(to: Self.resumeDataURL(for: downloadsRoot.appendingPathComponent(tag.path)), options: .atomic)
        }
        transferEnded(tag, success: false, canRetry: true)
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
