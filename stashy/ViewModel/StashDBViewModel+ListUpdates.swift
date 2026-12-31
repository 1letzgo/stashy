//
//  StashDBViewModel+ListUpdates.swift
//  stashy
//

import SwiftUI
import Combine

extension StashDBViewModel {
    // MARK: - In-Place Scene Updates (without full reload)
    
    /// Updates a scene in all lists (scenes, homeRowScenes) without reloading
    func updateSceneInPlace(_ updatedScene: Scene) {
        // Update main scenes list
        if let index = scenes.firstIndex(where: { $0.id == updatedScene.id }) {
            scenes[index] = updatedScene
        }
        
        // Update home row caches
        for (rowType, rowScenes) in homeRowScenes {
            if let index = rowScenes.firstIndex(where: { $0.id == updatedScene.id }) {
                homeRowScenes[rowType]?[index] = updatedScene
            }
        }
    }
    
    /// Removes a scene from all lists without reloading
    func removeScene(id: String) {
        scenes.removeAll { $0.id == id }
        totalScenes = max(0, totalScenes - 1)

        // Remove from performer/studio scenes
        if performerScenes.contains(where: { $0.id == id }) {
            performerScenes.removeAll { $0.id == id }
            totalPerformerScenes = max(0, totalPerformerScenes - 1)
        }
        if studioScenes.contains(where: { $0.id == id }) {
            studioScenes.removeAll { $0.id == id }
            totalStudioScenes = max(0, totalStudioScenes - 1)
        }
        if tagScenes.contains(where: { $0.id == id }) {
            tagScenes.removeAll { $0.id == id }
            totalTagScenes = max(0, totalTagScenes - 1)
        }
        if groupScenes.contains(where: { $0.id == id }) {
            groupScenes.removeAll { $0.id == id }
            totalGroupScenes = max(0, totalGroupScenes - 1)
        }

        // Remove from home row caches
        for rowType in homeRowScenes.keys {
            homeRowScenes[rowType]?.removeAll { $0.id == id }
        }
    }

    /// Updates tag image path / updatedAt in the catalog tag list after a tag image mutation.
    func patchTagImageInLists(tagId: String, newImagePath: String, updatedAt: String?) {
        guard let idx = tags.firstIndex(where: { $0.id == tagId }) else { return }
        tags[idx].imagePath = newImagePath
        if let updatedAt { tags[idx].updatedAt = updatedAt }
    }

    /// Busts scene cover URLs in catalog lists after a cover mutation.
    func patchSceneCoverInLists(sceneId: String, updatedAt: String) {
        func patched(_ list: [Scene]) -> [Scene] {
            guard let idx = list.firstIndex(where: { $0.id == sceneId }) else { return list }
            guard list[idx].updatedAt != updatedAt else { return list }
            var copy = list
            copy[idx] = copy[idx].withUpdatedAt(updatedAt)
            return copy
        }
        let nextScenes = patched(scenes)
        if nextScenes != scenes { scenes = nextScenes }
        let nextPerformer = patched(performerScenes)
        if nextPerformer != performerScenes { performerScenes = nextPerformer }
        let nextStudio = patched(studioScenes)
        if nextStudio != studioScenes { studioScenes = nextStudio }
        let nextTag = patched(tagScenes)
        if nextTag != tagScenes { tagScenes = nextTag }
        let nextGroup = patched(groupScenes)
        if nextGroup != groupScenes { groupScenes = nextGroup }
        for key in homeRowScenes.keys {
            let current = homeRowScenes[key] ?? []
            let next = patched(current)
            if next != current { homeRowScenes[key] = next }
        }
    }

    /// Updates performer profile image path across in-memory lists after a gallery/image mutation.
    func patchPerformerImageInLists(performerId: String, newImagePath: String) {
        for key in homeRowPerformers.keys {
            guard var row = homeRowPerformers[key] else { continue }
            if let idx = row.firstIndex(where: { $0.id == performerId }) {
                var p = row[idx]
                p.imagePath = newImagePath
                row[idx] = p
                homeRowPerformers[key] = row
            }
        }
        if let idx = performers.firstIndex(where: { $0.id == performerId }) {
            var p = performers[idx]
            p.imagePath = newImagePath
            performers[idx] = p
        }

        var images = allImages
        var didChangeImages = false
        for i in images.indices {
            guard var mutablePerformers = images[i].performers,
                  let pIndex = mutablePerformers.firstIndex(where: { $0.id == performerId }) else { continue }
            mutablePerformers[pIndex].image_path = newImagePath
            images[i].performers = mutablePerformers
            didChangeImages = true
        }
        if didChangeImages {
            allImages = images
        }

        var updatedGalleries = galleries
        var didChangeGalleries = false
        for i in updatedGalleries.indices {
            guard var mutablePerformers = updatedGalleries[i].performers,
                  let pIndex = mutablePerformers.firstIndex(where: { $0.id == performerId }) else { continue }
            mutablePerformers[pIndex].image_path = newImagePath
            updatedGalleries[i].performers = mutablePerformers
            didChangeGalleries = true
        }
        if didChangeGalleries {
            galleries = updatedGalleries
        }
    }

    /// Removes an image from all lists without reloading
    func removeImage(id: String) {
        allImages.removeAll { $0.id == id }

        // Remove from gallery images
        galleryImages.removeAll { $0.id == id }
        totalGalleryImages = max(0, totalGalleryImages - 1)

        clips.removeAll { $0.id == id }
        totalClips = max(0, totalClips - 1)
    }

    func imageInLists(id: String) -> StashImage? {
        allImages.first(where: { $0.id == id })
            ?? galleryImages.first(where: { $0.id == id })
            ?? detailImages.first(where: { $0.id == id })
            ?? clips.first(where: { $0.id == id })
    }

    /// Live-listener: patch `rating100` across in-memory image lists (FullScreen / feed sync).
    func patchImageRatingInLists(imageId: String, rating100: Int?) {
        func patch(_ list: inout [StashImage]) -> Bool {
            guard let idx = list.firstIndex(where: { $0.id == imageId }) else { return false }
            guard list[idx].rating100 != rating100 else { return false }
            list[idx] = list[idx].withRating(rating100)
            return true
        }
        _ = patch(&allImages)
        _ = patch(&galleryImages)
        _ = patch(&detailImages)
        _ = patch(&clips)
    }

    /// Live-listener: patch `o_counter` across in-memory image lists (FullScreen / feed sync).
    func patchImageOCounterInLists(imageId: String, oCounter: Int) {
        func patch(_ list: inout [StashImage]) -> Bool {
            guard let idx = list.firstIndex(where: { $0.id == imageId }) else { return false }
            guard list[idx].o_counter != oCounter else { return false }
            list[idx] = list[idx].withOCounter(oCounter)
            return true
        }
        _ = patch(&allImages)
        _ = patch(&galleryImages)
        _ = patch(&detailImages)
        _ = patch(&clips)
    }

    /// Live-listener: patch `o_counter` across in-memory scene lists.
    /// A bulk tag action touched many items at once; add the tag to every one of them
    /// that is currently in memory.
    func patchBulkAppliedTag(_ tag: Tag, imageIds: Set<String>, sceneIds: Set<String>) {
        guard !imageIds.isEmpty || !sceneIds.isEmpty else { return }

        func patchImages(_ list: inout [StashImage]) {
            for index in list.indices where imageIds.contains(list[index].id) {
                let tags = list[index].tags ?? []
                guard !tags.contains(where: { $0.id == tag.id }) else { continue }
                list[index] = list[index].withTags(tags + [tag])
            }
        }
        func patchScenes(_ list: inout [Scene]) {
            for index in list.indices where sceneIds.contains(list[index].id) {
                let tags = list[index].tags ?? []
                guard !tags.contains(where: { $0.id == tag.id }) else { continue }
                list[index] = list[index].withTags(tags + [tag])
            }
        }

        patchImages(&clips)
        patchImages(&allImages)
        patchImages(&detailImages)
        patchScenes(&scenes)
        patchScenes(&previews)
    }

    /// Same for scene lists — Feeds (Scenes/Previews) and any pushed scene list.
    func patchSceneTagsInLists(sceneId: String, tags: [Tag]) {
        func patch(_ list: inout [Scene]) {
            guard let index = list.firstIndex(where: { $0.id == sceneId }) else { return }
            list[index] = list[index].withTags(tags)
        }
        patch(&scenes)
        patch(&previews)
    }

    /// Markers carry their own tags; the primary tag is untouched by this path.
    func patchMarkerTagsInLists(markerId: String, tags: [Tag]) {
        guard let index = sceneMarkers.firstIndex(where: { $0.id == markerId }) else { return }
        let marker = sceneMarkers[index]
        let primaryId = marker.primaryTag?.id
        sceneMarkers[index] = marker.withTags(tags.filter { $0.id != primaryId })
    }

    func patchMarkerTimesInLists(_ change: SceneMarkerTimesChange) {
        if let updated = change.applied(to: sceneMarkers) { sceneMarkers = updated }
    }

    /// Keeps image lists in sync after a tag change (AI Tags accept, tag editor, …)
    /// without refetching a whole feed.
    func patchImageTagsInLists(imageId: String, tags: [Tag]) {
        func patch(_ list: inout [StashImage]) {
            guard let index = list.firstIndex(where: { $0.id == imageId }) else { return }
            list[index] = list[index].withTags(tags)
        }
        patch(&clips)
        patch(&allImages)
        patch(&detailImages)
    }

    /// Keeps every image list in sync after the performer editor saved an image.
    func patchImagePerformersInLists(imageId: String, performers: [GalleryPerformer]) {
        func patch(_ list: inout [StashImage]) {
            guard let index = list.firstIndex(where: { $0.id == imageId }),
                  list[index].performers != performers else { return }
            list[index].performers = performers
        }
        patch(&clips)
        patch(&allImages)
        patch(&detailImages)
        patch(&galleryImages)
    }

    func patchSceneOCounterInLists(sceneId: String, oCounter: Int) {
        func patch(_ list: inout [Scene]) {
            guard let idx = list.firstIndex(where: { $0.id == sceneId }) else { return }
            guard list[idx].oCounter != oCounter else { return }
            list[idx] = list[idx].withOCounter(oCounter)
        }
        patch(&scenes)
        patch(&performerScenes)
        patch(&studioScenes)
        patch(&tagScenes)
        patch(&groupScenes)
        for (rowType, rowScenes) in homeRowScenes {
            var copy = rowScenes
            patch(&copy)
            homeRowScenes[rowType] = copy
        }
    }

    /// Live-listener: merge title / details / studio / performers / tags / groups / rating
    /// from Scene Detail onto list stubs without replacing files, paths, or play stats.
    func mergeSceneListMetadata(_ updatedScene: Scene) {
        func patched(_ list: [Scene]) -> [Scene] {
            guard let idx = list.firstIndex(where: { $0.id == updatedScene.id }) else { return list }
            let merged = list[idx].mergingListMetadata(from: updatedScene)
            guard merged != list[idx] else { return list }
            var copy = list
            copy[idx] = merged
            return copy
        }
        let nextScenes = patched(scenes)
        if nextScenes != scenes { scenes = nextScenes }
        let nextPerformer = patched(performerScenes)
        if nextPerformer != performerScenes { performerScenes = nextPerformer }
        let nextStudio = patched(studioScenes)
        if nextStudio != studioScenes { studioScenes = nextStudio }
        let nextTag = patched(tagScenes)
        if nextTag != tagScenes { tagScenes = nextTag }
        let nextGroup = patched(groupScenes)
        if nextGroup != groupScenes { groupScenes = nextGroup }
        for rowType in homeRowScenes.keys {
            let current = homeRowScenes[rowType] ?? []
            let next = patched(current)
            if next != current { homeRowScenes[rowType] = next }
        }
    }

    /// Updates just the resume time of a scene in place
    func updateSceneResumeTime(id: String, newResumeTime: Double) {
        // Update main scenes list
        if let index = scenes.firstIndex(where: { $0.id == id }) {
            var updated = scenes[index]
            updated = updated.withResumeTime(newResumeTime)
            scenes[index] = updated
        }
        
        // Update performer scenes
        if let index = performerScenes.firstIndex(where: { $0.id == id }) {
            var updated = performerScenes[index]
            updated = updated.withResumeTime(newResumeTime)
            performerScenes[index] = updated
        }
        
        // Update studio scenes
        if let index = studioScenes.firstIndex(where: { $0.id == id }) {
            var updated = studioScenes[index]
            updated = updated.withResumeTime(newResumeTime)
            studioScenes[index] = updated
        }

        // Update tag scenes
        if let index = tagScenes.firstIndex(where: { $0.id == id }) {
            var updated = tagScenes[index]
            updated = updated.withResumeTime(newResumeTime)
            tagScenes[index] = updated
        }

        // Update group scenes
        if let index = groupScenes.firstIndex(where: { $0.id == id }) {
            var updated = groupScenes[index]
            updated = updated.withResumeTime(newResumeTime)
            groupScenes[index] = updated
        }
        
        // Update home row caches
        for (rowType, rowScenes) in homeRowScenes {
            if let index = rowScenes.firstIndex(where: { $0.id == id }) {
                // Safe access using local copy 'rowScenes' instead of force unwrapping dictionary again
                var updated = rowScenes[index]
                updated = updated.withResumeTime(newResumeTime)
                homeRowScenes[rowType]?[index] = updated
            }
        }
    }

    /// Increments playCount of a scene in place (used by SceneDetailView playback).
    func incrementScenePlayCount(id: String, by delta: Int = 1) {
        // Positive bumps are playback credit; no credit while activity tracking is off.
        if delta > 0, !TabManager.tracksActivity(for: id) { return }
        func bumped(_ current: Int?) -> Int {
            max(0, (current ?? 0) + delta)
        }

        if let index = scenes.firstIndex(where: { $0.id == id }) {
            let s = scenes[index]
            scenes[index] = s.withPlayCount(bumped(s.playCount))
        }
        if let index = performerScenes.firstIndex(where: { $0.id == id }) {
            let s = performerScenes[index]
            performerScenes[index] = s.withPlayCount(bumped(s.playCount))
        }
        if let index = studioScenes.firstIndex(where: { $0.id == id }) {
            let s = studioScenes[index]
            studioScenes[index] = s.withPlayCount(bumped(s.playCount))
        }
        if let index = tagScenes.firstIndex(where: { $0.id == id }) {
            let s = tagScenes[index]
            tagScenes[index] = s.withPlayCount(bumped(s.playCount))
        }
        if let index = groupScenes.firstIndex(where: { $0.id == id }) {
            let s = groupScenes[index]
            groupScenes[index] = s.withPlayCount(bumped(s.playCount))
        }
        for (rowType, rowScenes) in homeRowScenes {
            if let index = rowScenes.firstIndex(where: { $0.id == id }) {
                let s = rowScenes[index]
                homeRowScenes[rowType]?[index] = s.withPlayCount(bumped(s.playCount))
            }
        }
    }
}
