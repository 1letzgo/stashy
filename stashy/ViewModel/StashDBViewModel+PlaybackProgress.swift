//
//  StashDBViewModel+PlaybackProgress.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
    func addScenePlay(sceneId: String, completion: ((Int?) -> Void)? = nil) {
        // Settings › Playback › Track activity off: no play count / history on the server.
        guard TabManager.tracksActivity(for: sceneId) else { completion?(nil); return }
        let mutation = GraphQLQueries.sceneAddPlayMutation

        let variables: [String: Any] = [
            "id": sceneId,
            "times": []
        ]

        AppLog.debug("🎬 SCENE PLAY: Sending mutation for scene \(sceneId)")
        Task {
            do {
                let result = try await GraphQLClient.shared.performMutation(mutation: mutation, variables: variables)
                if let data = result["data"]?.value as? [String: Any],
                   let payload = data["sceneAddPlay"] as? [String: Any] {
                    #if !os(tvOS)
                    // For You and Similar Scenes read the device's scene index: the play counts now.
                    await MainActor.run { AITagSuggestionManager.shared.noteLocalPlay(sceneId: sceneId) }
                    #endif
                    if let newCount = payload["count"] as? Int {
                        AppLog.debug("✅ SCENE PLAY: Success for scene \(sceneId). New count: \(newCount)")
                        await MainActor.run { completion?(newCount) }
                        return
                    } else if let newCount = payload["count"] as? Double {
                        let count = Int(newCount)
                        AppLog.debug("✅ SCENE PLAY: Success for scene \(sceneId). New count: \(count)")
                        await MainActor.run { completion?(count) }
                        return
                    }
                }

                if let errors = result["errors"]?.value {
                    AppLog.error("❌ SCENE PLAY: Failed for scene \(sceneId). Errors: \(errors)")
                } else {
                    AppLog.error("❌ SCENE PLAY: Failed for scene \(sceneId)")
                }
                await MainActor.run { completion?(nil) }
            } catch {
                AppLog.error("❌ SCENE PLAY: Failed for scene \(sceneId). Error: \(error)")
                await MainActor.run { completion?(nil) }
            }
        }
    }
    
    func incrementOCounter(sceneId: String, completion: ((Int?) -> Void)? = nil) {
        let mutation = """
        {
          "query": "mutation SceneIncrementO($id: ID!) { sceneIncrementO(id: $id) }",
          "variables": { "id": "\(sceneId)" }
        }
        """
        
        AppLog.debug("🎬 SCENE O: Sending increment mutation for scene \(sceneId)")
        performGraphQLMutationSilent(query: mutation) { result in
            if let result = result,
               let data = result["data"]?.value as? [String: Any],
               let count = data["sceneIncrementO"] as? Int {
                AppLog.debug("✅ SCENE O: Success for scene \(sceneId). New count: \(count)")
                DispatchQueue.main.async {
                    completion?(count)
                    NotificationCenter.default.post(
                        name: NSNotification.Name("SceneOCounterUpdated"),
                        object: nil,
                        userInfo: ["sceneId": sceneId, "oCounter": count, "delta": 1]
                    )
                }
            } else {
                AppLog.error("❌ SCENE O: Failed for scene \(sceneId)")
                DispatchQueue.main.async {
                    completion?(nil)
                }
            }
        }
    }
    
    /// What a tap / the long-press menu on an O-Counter pill asks for.
    enum OCounterMutation {
        case increment
        /// Removes the most recent O entry.
        case decrement
        /// Removes every O entry.
        case reset
    }

    /// Single entry point for all O-Counter changes on a scene. `.increment` keeps the existing path.
    func mutateSceneOCounter(sceneId: String, _ mutation: OCounterMutation, completion: ((Int?) -> Void)? = nil) {
        let field: String
        switch mutation {
        case .increment:
            incrementOCounter(sceneId: sceneId, completion: completion)
            return
        case .decrement: field = "sceneDecrementO"
        case .reset: field = "sceneResetO"
        }
        performOCounterMutation(field: field, id: sceneId) { count in
            if let count {
                self.patchSceneOCounterInLists(sceneId: sceneId, oCounter: count)
                NotificationCenter.default.post(
                    name: NSNotification.Name("SceneOCounterUpdated"),
                    object: nil,
                    userInfo: ["sceneId": sceneId, "oCounter": count, "delta": mutation == .decrement ? -1 : 0]
                )
            }
            completion?(count)
        }
    }

    /// Image counterpart of `mutateSceneOCounter`.
    func mutateImageOCounter(imageId: String, _ mutation: OCounterMutation, completion: ((Int?) -> Void)? = nil) {
        let field: String
        switch mutation {
        case .increment:
            incrementImageOCounter(imageId: imageId, completion: completion)
            return
        case .decrement: field = "imageDecrementO"
        case .reset: field = "imageResetO"
        }
        performOCounterMutation(field: field, id: imageId) { count in
            if let count {
                self.patchImageOCounterInLists(imageId: imageId, oCounter: count)
                NotificationCenter.default.post(
                    name: NSNotification.Name("ImageOCounterUpdated"),
                    object: nil,
                    userInfo: ["imageId": imageId, "oCounter": count]
                )
            }
            completion?(count)
        }
    }

    /// `sceneDecrementO` / `sceneResetO` / `imageDecrementO` / `imageResetO` all take an `id`
    /// and return the new count. Completion runs on main.
    private func performOCounterMutation(field: String, id: String, completion: @escaping (Int?) -> Void) {
        let mutation = """
        {
          "query": "mutation OCounterChange($id: ID!) { \(field)(id: $id) }",
          "variables": { "id": "\(id)" }
        }
        """
        AppLog.debug("🎬 O: \(field) for \(id)")
        performGraphQLMutationSilent(query: mutation) { result in
            let count = (result?["data"]?.value as? [String: Any])?[field] as? Int
            if count == nil { AppLog.error("❌ O: \(field) failed for \(id)") }
            DispatchQueue.main.async { completion(count) }
        }
    }

    /// Syncs playback activity to Stash. `playDuration` is **added** to the scene's total watch time.
    /// Pass `resumeTime: nil` to update only play duration (e.g. marker streams).
    func updateSceneResumeTime(
        sceneId: String,
        resumeTime: Double?,
        playDuration: Double = 0,
        completion: ((Bool) -> Void)? = nil
    ) {
        guard TabManager.tracksActivity(for: sceneId) else { completion?(false); return }
        let formattedDuration = String(format: "%.2f", max(0, playDuration))
        let mutation: String
        if let resumeTime {
            let formattedTime = String(format: "%.2f", resumeTime)
            mutation = """
            {
              "query": "mutation SceneSaveActivity($id: ID!, $resume_time: Float, $playDuration: Float) { sceneSaveActivity(id: $id, resume_time: $resume_time, playDuration: $playDuration) }",
              "variables": {
                "id": "\(sceneId)",
                "resume_time": \(formattedTime),
                "playDuration": \(formattedDuration)
              }
            }
            """
        } else {
            mutation = """
            {
              "query": "mutation SceneSaveActivity($id: ID!, $playDuration: Float) { sceneSaveActivity(id: $id, playDuration: $playDuration) }",
              "variables": {
                "id": "\(sceneId)",
                "playDuration": \(formattedDuration)
              }
            }
            """
        }

        performGraphQLMutationSilent(query: mutation) { result in
            if let result = result {
                if let data = result["data"]?.value as? [String: Any],
                   let _ = data["sceneSaveActivity"] {
                    if let resumeTime {
                        DispatchQueue.main.async {
                            self.updateSceneResumeTime(id: sceneId, newResumeTime: resumeTime)
                            completion?(true)
                        }
                    } else {
                        DispatchQueue.main.async {
                            completion?(true)
                        }
                    }
                } else if let errors = result["errors"] {
                    AppLog.error("❌ ACTIVITY SAVE ERROR for scene \(sceneId): \(errors)")
                    DispatchQueue.main.async {
                        completion?(false)
                    }
                }
            } else {
                AppLog.error("❌ ACTIVITY SAVE FAILED for scene \(sceneId)")
                DispatchQueue.main.async {
                    completion?(false)
                }
            }
        }
    }

    /// Convenience: resume-only save (play duration delta 0).
    func updateSceneResumeTime(sceneId: String, resumeTime: Double, completion: ((Bool) -> Void)? = nil) {
        updateSceneResumeTime(sceneId: sceneId, resumeTime: resumeTime, playDuration: 0, completion: completion)
    }

    /// "Mark as Finished": drops the scene's resume point, so it no longer counts as started.
    /// Never adds a play: plays are credited from watched time, not from reaching the end.
    /// The lists follow at once (`SceneResumeTimeUpdated`); a failed request puts the old
    /// position back. An explicit command, so it also runs with "Track activity" off.
    func markSceneFinished(sceneId: String, previousResumeTime: Double?, completion: ((Bool) -> Void)? = nil) {
        func publish(_ time: Double) {
            updateSceneResumeTime(id: sceneId, newResumeTime: time)
            NotificationCenter.default.post(
                name: NSNotification.Name("SceneResumeTimeUpdated"),
                object: nil,
                userInfo: ["sceneId": sceneId, "resumeTime": time]
            )
        }
        publish(0)
        #if !os(tvOS)
        DownloadManager.shared.updateLocalResumeTime(id: sceneId, seconds: 0, duration: nil)
        #endif
        let mutation = """
        {
          "query": "mutation SceneSaveActivity($id: ID!, $resume_time: Float, $playDuration: Float) { sceneSaveActivity(id: $id, resume_time: $resume_time, playDuration: $playDuration) }",
          "variables": { "id": "\(sceneId)", "resume_time": 0, "playDuration": 0 }
        }
        """
        performGraphQLMutationSilent(query: mutation) { result in
            let saved = (result?["data"]?.value as? [String: Any])?["sceneSaveActivity"] != nil
            DispatchQueue.main.async {
                if !saved {
                    AppLog.error("❌ MARK FINISHED failed for scene \(sceneId)")
                    if let previousResumeTime, previousResumeTime > 0 { publish(previousResumeTime) }
                    #if !os(tvOS)
                    ToastManager.shared.show(tr("error_mark_as_finished"), icon: "exclamationmark.triangle", style: .error)
                    #endif
                }
                completion?(saved)
            }
        }
    }
}
