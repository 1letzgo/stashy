#if !os(tvOS)
//
//  ReelsViewBody+ItemActions.swift
//  stashy
//

import SwiftUI
import AVFoundation
import Combine
import AetherEngine

extension ReelsViewBody {
    /// Takes a tag off the item itself (not off the filter). A marker's primary tag is
    /// a separate field in Stash and is left alone.
    func removeTag(_ tag: Tag, from target: AITagTarget) {
        guard tag.id != target.primaryTagId else { return }
        let remaining = target.tags.filter { $0.id != tag.id }
        Task {
            let success = await AITagSuggestionManager.shared.write(tags: remaining, to: target)
            if success {
                HapticManager.success()
                ToastManager.shared.show(tr("removed_arg", tag.name))
            } else {
                HapticManager.error()
                ToastManager.shared.show(tr("error_remove_tag"), icon: "exclamationmark.triangle.fill", style: .error)
            }
        }
    }

    /// Performers the item was fetched with, or `nil` when its list didn't load them. A list
    /// fetched without performers must never be written back — that would drop everyone
    /// already on the item.
    func knownPerformers(of item: ReelItemData) -> [ScenePerformer]? {
        switch item {
        case .scene(let s), .preview(let s): return s.performers
        case .marker(let m): return m.scene?.performers
        case .clip(let c): return c.performers?.map { $0.toScenePerformer() }
        }
    }

    /// Feeds "+" behind the performer names opens the scene-detail performer editor.
    func openPerformerEditor(for item: ReelItemData) {
        let isClip: Bool = { if case .clip = item { return true }; return false }()
        guard knownPerformers(of: item) != nil, isClip || item.sceneID != nil else {
            HapticManager.error()
            ToastManager.shared.show(tr("error_load_performers"), icon: "exclamationmark.triangle.fill", style: .error)
            return
        }
        performerPickerItem = item
    }

    /// The editor already wrote the server (scene / a marker's parent scene via
    /// `sceneUpdate`, a clip via `imageUpdate`); this mirrors it into every feed copy.
    func applyEditedPerformers(_ performers: [ScenePerformer], to item: ReelItemData) {
        if case .clip(let image) = item {
            let galleryPerformers = performers.map { $0.toGalleryPerformer() }
            patchClipPerformers(imageId: image.id, performers: galleryPerformers)
            StashImage.postPerformersUpdated(imageId: image.id, performers: galleryPerformers)
        } else if let sceneId = item.sceneID {
            patchScenePerformers(sceneId: sceneId, performers: performers)
        }
        HapticManager.success()
        ToastManager.shared.show(tr("performers_updated"))
    }

    /// Clips are images: their editor writes `imageUpdate` instead of the scene mutation.
    func clipPerformerSaver(for item: ReelItemData) -> (([String], @escaping (Bool) -> Void) -> Void)? {
        guard case .clip(let image) = item else { return nil }
        let viewModel = viewModel
        return { ids, done in
            viewModel.updateImagePerformers(imageId: image.id, performerIds: ids, completion: done)
        }
    }

    /// Every feed copy of the scene (Scenes, Previews, markers on it) gets the new list.
    private func patchScenePerformers(sceneId: String, performers: [ScenePerformer]) {
        if let idx = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
            viewModel.scenes[idx] = viewModel.scenes[idx].withPerformers(performers)
        }
        if let idx = viewModel.previews.firstIndex(where: { $0.id == sceneId }) {
            viewModel.previews[idx] = viewModel.previews[idx].withPerformers(performers)
        }
        for idx in viewModel.sceneMarkers.indices {
            if let markerScene = viewModel.sceneMarkers[idx].scene, markerScene.id == sceneId {
                viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx].withScene(markerScene.withPerformers(performers))
            }
        }
    }

    private func patchClipPerformers(imageId: String, performers: [GalleryPerformer]) {
        guard let idx = viewModel.clips.firstIndex(where: { $0.id == imageId }) else { return }
        var image = viewModel.clips[idx]
        image.performers = performers
        viewModel.clips[idx] = image
    }



    func handleRatingChange(item: ReelItemData, newRating: Int?) {
        // Preview items live in viewModel.previews, not viewModel.scenes
        if case .preview(let scene) = item {
            let sceneId = scene.id
            let originalRating = viewModel.previews.first(where: { $0.id == sceneId })?.rating100
            if let index = viewModel.previews.firstIndex(where: { $0.id == sceneId }) {
                viewModel.previews[index] = viewModel.previews[index].withRating(newRating)
            }
            viewModel.updateSceneRating(sceneId: sceneId, rating100: newRating) { success in
                if !success {
                    DispatchQueue.main.async {
                        if let revertIndex = viewModel.previews.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.previews[revertIndex] = viewModel.previews[revertIndex].withRating(originalRating)
                        }
                        ToastManager.shared.show(tr("error_save_rating"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
            return
        }

        var targetSceneId: String?
        if case .scene(let scene) = item { targetSceneId = scene.id }
        else if case .marker(let marker) = item { targetSceneId = marker.scene?.id }

        if let sceneId = targetSceneId {
            let originalSceneRating = viewModel.scenes.first(where: { $0.id == sceneId })?.rating100
            let originalMarkerRatings: [(id: String, rating: Int?)] = viewModel.sceneMarkers.compactMap { marker in
                guard marker.scene?.id == sceneId else { return nil }
                return (marker.id, marker.scene?.rating100)
            }

            if let sceneIndex = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                viewModel.scenes[sceneIndex] = viewModel.scenes[sceneIndex].withRating(newRating)
            }
            for marker in viewModel.sceneMarkers where marker.scene?.id == sceneId {
                if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == marker.id }),
                   let markerScene = viewModel.sceneMarkers[idx].scene {
                    viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx].withScene(markerScene.withRating(newRating))
                }
            }

            viewModel.updateSceneRating(sceneId: sceneId, rating100: newRating) { success in
                if !success {
                    DispatchQueue.main.async {
                        if let revertIndex = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.scenes[revertIndex] = viewModel.scenes[revertIndex].withRating(originalSceneRating)
                        }
                        for entry in originalMarkerRatings {
                            if let revertIndex = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                               let markerScene = viewModel.sceneMarkers[revertIndex].scene {
                                viewModel.sceneMarkers[revertIndex] = viewModel.sceneMarkers[revertIndex]
                                    .withScene(markerScene.withRating(entry.rating))
                            }
                        }
                        ToastManager.shared.show(tr("error_save_rating"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
        } else if case .clip(let image) = item {
            let imageId = image.id
            let originalRating = viewModel.clips.first(where: { $0.id == imageId })?.rating100
            if let clipIndex = viewModel.clips.firstIndex(where: { $0.id == imageId }) {
                viewModel.clips[clipIndex] = viewModel.clips[clipIndex].withRating(newRating)
            }
            viewModel.updateImageRating(imageId: imageId, rating100: newRating) { success in
                if !success {
                    DispatchQueue.main.async {
                        if let revertIndex = viewModel.clips.firstIndex(where: { $0.id == imageId }) {
                            viewModel.clips[revertIndex] = viewModel.clips[revertIndex].withRating(originalRating)
                        }
                        ToastManager.shared.show(tr("error_save_rating"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
        }
    }

    /// `mutation` defaults to the tap (increment); the long-press menu passes `.decrement` / `.reset`
    /// with the matching optimistic `newCount`.
    func handleOCounterChange(item: ReelItemData, newCount: Int, mutation: StashDBViewModel.OCounterMutation = .increment) {
        // Preview items live in viewModel.previews, not viewModel.scenes
        if case .preview(let scene) = item {
            let sceneId = scene.id
            let originalCount = viewModel.previews.first(where: { $0.id == sceneId })?.oCounter ?? 0
            if let index = viewModel.previews.firstIndex(where: { $0.id == sceneId }) {
                viewModel.previews[index] = viewModel.previews[index].withOCounter(newCount)
            }
            viewModel.mutateSceneOCounter(sceneId: sceneId, mutation) { returnedCount in
                DispatchQueue.main.async {
                    if let count = returnedCount {
                        if let idx = viewModel.previews.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.previews[idx] = viewModel.previews[idx].withOCounter(count)
                        }
                    } else {
                        // Roll back only while this tap's value is still shown; a newer tap owns it otherwise.
                        if let idx = viewModel.previews.firstIndex(where: { $0.id == sceneId }),
                           viewModel.previews[idx].oCounter == newCount {
                            viewModel.previews[idx] = viewModel.previews[idx].withOCounter(originalCount)
                        }
                        ToastManager.shared.show(tr("error_counter_update"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
            return
        }

        var targetSceneId: String?
        if case .scene(let scene) = item { targetSceneId = scene.id }
        else if case .marker(let marker) = item { targetSceneId = marker.scene?.id }

        if let sceneId = targetSceneId {
            let originalSceneCount = viewModel.scenes.first(where: { $0.id == sceneId })?.oCounter ?? 0
            let originalMarkerCounts: [(id: String, count: Int)] = viewModel.sceneMarkers.compactMap { marker in
                guard marker.scene?.id == sceneId else { return nil }
                return (marker.id, marker.scene?.oCounter ?? 0)
            }

            if let index = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                viewModel.scenes[index] = viewModel.scenes[index].withOCounter(newCount)
            }
            for entry in originalMarkerCounts {
                if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                   let markerScene = viewModel.sceneMarkers[idx].scene {
                    viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx].withScene(markerScene.withOCounter(newCount))
                }
            }

            // One mutation for scene + all related markers
            viewModel.mutateSceneOCounter(sceneId: sceneId, mutation) { returnedCount in
                DispatchQueue.main.async {
                    if let count = returnedCount {
                        if let idx = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.scenes[idx] = viewModel.scenes[idx].withOCounter(count)
                        }
                        for entry in originalMarkerCounts {
                            if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                               let markerScene = viewModel.sceneMarkers[idx].scene {
                                viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx]
                                    .withScene(markerScene.withOCounter(count))
                            }
                        }
                    } else {
                        // Roll back only while this tap's value is still shown; a newer tap owns it otherwise.
                        if let idx = viewModel.scenes.firstIndex(where: { $0.id == sceneId }),
                           viewModel.scenes[idx].oCounter == newCount {
                            viewModel.scenes[idx] = viewModel.scenes[idx].withOCounter(originalSceneCount)
                        }
                        for entry in originalMarkerCounts {
                            if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                               let markerScene = viewModel.sceneMarkers[idx].scene,
                               markerScene.oCounter == newCount {
                                viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx]
                                    .withScene(markerScene.withOCounter(entry.count))
                            }
                        }
                        ToastManager.shared.show(tr("error_counter_update"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
        } else if case .clip(let image) = item {
            let imageId = image.id
            let originalCount = viewModel.clips.first(where: { $0.id == imageId })?.o_counter ?? 0
            if let index = viewModel.clips.firstIndex(where: { $0.id == imageId }) {
                viewModel.clips[index] = viewModel.clips[index].withOCounter(newCount)
            }
            viewModel.mutateImageOCounter(imageId: imageId, mutation) { returnedCount in
                DispatchQueue.main.async {
                    if let count = returnedCount {
                        if let idx = viewModel.clips.firstIndex(where: { $0.id == imageId }) {
                            viewModel.clips[idx] = viewModel.clips[idx].withOCounter(count)
                        }
                    } else {
                        if let revertIndex = viewModel.clips.firstIndex(where: { $0.id == imageId }),
                           viewModel.clips[revertIndex].o_counter == newCount {
                            viewModel.clips[revertIndex] = viewModel.clips[revertIndex].withOCounter(originalCount)
                        }
                        ToastManager.shared.show(tr("error_counter_update"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
        }
    }

    func handlePlayCountChange(item: ReelItemData, newCount: Int) {
        // Only scenes count plays: Previews by choice, Markers because Stash keeps no
        // play count for a marker (the mutation was rejected on every marker).
        guard case .scene = item else { return }
        
        if case .scene(let scene) = item {
            let sceneId = scene.id
            let originalSceneCount = viewModel.scenes.first(where: { $0.id == sceneId })?.playCount ?? 0
            let originalMarkerCounts: [(id: String, count: Int)] = viewModel.sceneMarkers.compactMap { marker in
                guard marker.scene?.id == sceneId else { return nil }
                return (marker.id, marker.scene?.playCount ?? 0)
            }

            if let index = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                viewModel.scenes[index] = viewModel.scenes[index].withPlayCount(newCount)
            }
            for entry in originalMarkerCounts {
                if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                   let markerScene = viewModel.sceneMarkers[idx].scene {
                    viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx].withScene(markerScene.withPlayCount(newCount))
                }
            }

            viewModel.addScenePlay(sceneId: sceneId) { returnedCount in
                DispatchQueue.main.async {
                    if let count = returnedCount {
                        if let idx = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.scenes[idx] = viewModel.scenes[idx].withPlayCount(count)
                        }
                        for entry in originalMarkerCounts {
                            if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                               let markerScene = viewModel.sceneMarkers[idx].scene {
                                viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx]
                                    .withScene(markerScene.withPlayCount(count))
                            }
                        }
                    } else {
                        if let idx = viewModel.scenes.firstIndex(where: { $0.id == sceneId }) {
                            viewModel.scenes[idx] = viewModel.scenes[idx].withPlayCount(originalSceneCount)
                        }
                        for entry in originalMarkerCounts {
                            if let idx = viewModel.sceneMarkers.firstIndex(where: { $0.id == entry.id }),
                               let markerScene = viewModel.sceneMarkers[idx].scene {
                                viewModel.sceneMarkers[idx] = viewModel.sceneMarkers[idx]
                                    .withScene(markerScene.withPlayCount(entry.count))
                            }
                        }
                        ToastManager.shared.show(tr("error_view_count_update"), icon: "exclamationmark.triangle", style: .error)
                    }
                }
            }
        }
    }

    func applyPremiumClipAlerts<V: View>(_ content: V) -> some View {
        content
            .alert(tr("action_save_as_new"), isPresented: $reelsClipImageFilters.showSaveAsCatalogPresetAlert) {
                TextField(tr("name"), text: $reelsClipImageFilters.catalogPresetNameInput)
                Button(tr("action_save")) {
                    reelsClipImageFilters.savePresetAs(name: reelsClipImageFilters.catalogPresetNameInput, viewModel: viewModel)
                }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_saves_sort_filters_and_live"))
            }
            .alert(tr("action_rename_filter"), isPresented: $reelsClipImageFilters.showRenameCatalogPresetAlert) {
                TextField(tr("name"), text: $reelsClipImageFilters.renameCatalogPresetInput)
                Button(tr("action_save")) {
                    reelsClipImageFilters.renamePreset(to: reelsClipImageFilters.renameCatalogPresetInput, viewModel: viewModel)
                }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_renames_selected_stash_saved_filter"))
            }
            .alert(tr("action_delete_filter"), isPresented: $reelsClipImageFilters.showDeleteCatalogPresetAlert) {
                Button(tr("action_delete"), role: .destructive) {
                    reelsClipImageFilters.deletePreset(viewModel: viewModel)
                    refetchReelsClipsFromModel(viewModel)
                }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(reelsClipImageFilters.deletePresetConfirmationText(viewModel: viewModel))
            }
    }

    func applyPremiumSceneAlerts<V: View>(_ content: V) -> some View {
        content
            .alert(tr("action_save_as_new"), isPresented: $showReelsSceneSaveAsAlert) {
                TextField(tr("name"), text: $reelsScenePresetNameInput)
                Button(tr("action_save")) { reelsSaveSceneLivePresetAs(name: reelsScenePresetNameInput) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(reelsMode == .markers
                     ? tr("hint_creates_new_marker_filter_on")
                     : tr("hint_creates_new_scene_filter_on"))
            }
            .alert(tr("action_rename_filter"), isPresented: $showReelsSceneRenameAlert) {
                TextField(tr("name"), text: $reelsScenePresetNameInput)
                Button(tr("action_save")) { reelsRenameSceneLivePreset(to: reelsScenePresetNameInput) }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_renames_selected_stash_saved_filter"))
            }
            .alert(tr("action_delete_filter"), isPresented: $showReelsSceneDeleteAlert) {
                Button(tr("action_delete"), role: .destructive) { reelsDeleteSceneLivePreset() }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(reelsSceneDeletePresetConfirmationText)
            }
            .alert(reelsDeleteConfirmationTitle, isPresented: $showDeleteConfirmation, presenting: reelsItemToDelete) { item in
                Button(tr("action_delete"), role: .destructive) { reelsDeleteItem(item) }
                Button(tr("action_cancel"), role: .cancel) { reelsItemToDelete = nil }
            } message: { item in
                Text(reelsDeleteConfirmationMessage(for: item))
            }
    }

    // MARK: - Overlay delete button

    private var reelsDeleteConfirmationTitle: String {
        if case .clip = reelsItemToDelete { return tr("confirm_delete_image") }
        if case .marker = reelsItemToDelete { return tr("confirm_delete_marker") }
        return tr("confirm_delete_scene")
    }

    private func reelsDeleteConfirmationMessage(for item: ReelItemData) -> String {
        switch item {
        case .clip:
            return tr("hint_image_is_removed_from_server")
        case .scene, .preview:
            return tr("hint_scene_and_its_files_are")
        case .marker:
            return tr("hint_marker_is_removed_scene_stays")
        }
    }

    /// Same flow as the fullscreen image viewer: resolve the successor now, move the
    /// `scrollPosition` binding before the request, prune the array on success.
    private func reelsDeleteItem(_ item: ReelItemData) {
        reelsItemToDelete = nil
        HapticManager.light()

        let items = currentReelItems
        guard let currentIndex = items.firstIndex(where: { $0.id == item.id }) else { return }
        let successorId: String? = {
            if currentIndex + 1 < items.count { return items[currentIndex + 1].id }
            if currentIndex > 0 { return items[currentIndex - 1].id }
            return nil
        }()

        // Move before deleting: the binding must never point at an id that has left the array.
        if let successorId {
            isUserScrollingReels = false
            currentVisibleSceneId = successorId
        }

        let finish: (Bool, String, @escaping () -> Void) -> Void = { success, label, prune in
            DispatchQueue.main.async {
                let errorKey = ["image": "error_delete_image", "marker": "error_delete_marker"][label] ?? "error_delete_scene"
                let doneKey = ["image": "image_deleted", "marker": "marker_deleted"][label] ?? "scene_deleted"
                guard success else {
                    self.currentVisibleSceneId = item.id
                    ToastManager.shared.show(tr(errorKey), icon: "exclamationmark.triangle", style: .error)
                    return
                }
                ToastManager.shared.show(tr(doneKey), icon: "trash", style: .success)
                prune()
                if successorId == nil {
                    self.currentVisibleSceneId = nil
                }
            }
        }

        switch item {
        case .scene(let scene), .preview(let scene):
            viewModel.deleteSceneWithFiles(scene: scene) { success in
                finish(success, "scene") {
                    self.viewModel.scenes.removeAll { $0.id == scene.id }
                    self.viewModel.previews.removeAll { $0.id == scene.id }
                }
            }
        case .clip(let clip):
            viewModel.deleteImage(imageId: clip.id) { success in
                finish(success, "image") {
                    self.viewModel.clips.removeAll { $0.id == clip.id }
                }
            }
        case .marker(let marker):
            // `SceneMarkerDeleted` already drops it from every view model's `sceneMarkers`.
            viewModel.deleteSceneMarker(marker, sceneId: marker.scene?.id) { result in
                if case .success = result {
                    finish(true, "marker") { self.viewModel.sceneMarkers.removeAll { $0.id == marker.id } }
                } else {
                    finish(false, "marker") {}
                }
            }
        }
    }
}

#endif
