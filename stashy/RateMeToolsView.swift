//
//  RateMeToolsView.swift
//  stashy
//
//  RateMe: random unrated Scenes / Images with star rating (Match-style UI).
//  Performers stay in Match.
//
//  DTOs and `RateMeViewModel` are shared with tvOS (`stashyTV/TVRateMeView.swift`);
//  only the SwiftUI screens below are iOS-only.
//

import Combine
import SwiftUI

#if os(tvOS)
/// tvOS does not compile `Filters/FilterCriterionTypes.swift` (it pulls in the whole criteria
/// editor); RateMe themes only need the id / name pair.
struct FilterEntityOption: Identifiable, Equatable, Hashable {
    let id: String
    let name: String
}
#endif

// MARK: - DTOs

struct RateMeSceneFindResponse: Codable {
    let data: RateMeSceneFindData?
}

struct RateMeSceneFindData: Codable {
    let findScenes: RateMeSceneFindResult
}

struct RateMeSceneFindResult: Codable {
    let count: Int?
    let scenes: [RateMeSceneDTO]
}

struct RateMeSceneDTO: Codable {
    let id: String
    let title: String?
    let rating100: Int?
    let o_counter: Int?
    let paths: RateMeScenePaths?
    let performers: [RateMePerformerDTO]?
}

struct RateMeScenePaths: Codable {
    let screenshot: String?
    let preview: String?
}

struct RateMePerformerDTO: Codable {
    let id: String
    let name: String?
}

struct RateMeImageFindResponse: Codable {
    let data: RateMeImageFindData?
}

struct RateMeImageFindData: Codable {
    let findImages: RateMeImageFindResult
}

struct RateMeImageFindResult: Codable {
    let count: Int?
    let images: [RateMeImageDTO]
}

struct RateMeImageDTO: Codable {
    let id: String
    let title: String?
    let rating100: Int?
    let o_counter: Int?
    let paths: RateMeImagePaths?
    let visual_files: [RateMeImageFile]?
    let performers: [RateMePerformerDTO]?
}

struct RateMeImagePaths: Codable {
    let image: String?
    let preview: String?
    let thumbnail: String?
}

struct RateMeImageFile: Codable {
    let path: String?
    let basename: String?
    let width: Int?
    let height: Int?
    let duration: Double?
}

struct RateMeMutationResponse: Codable {
    let data: RateMeMutationData?
}

struct RateMeMutationData: Codable {
    let sceneUpdate: RateMeUpdated?
    let imageUpdate: RateMeUpdated?
}

struct RateMeUpdated: Codable {
    let id: String
    let rating100: Int?
}

struct RateMeIncrementOResponse: Codable {
    let data: RateMeIncrementOData?
}

struct RateMeIncrementOData: Codable {
    let sceneIncrementO: Int?
    let imageIncrementO: Int?
}

struct RateMeAddOResponse: Codable {
    struct DataBox: Codable {
        struct Count: Codable { let count: Int? }
        let sceneAddO: Count?
    }
    let data: DataBox?
}

struct RateMeDestroyResponse: Codable {
    let data: RateMeDestroyData?
}

struct RateMeDestroyData: Codable {
    let sceneDestroy: Bool?
    let imageDestroy: Bool?
}

// MARK: - ViewModel

@MainActor
final class RateMeViewModel: ObservableObject {
    enum Mode: String, CaseIterable, Identifiable {
        case scenes
        case images

        /// Every account may rate scenes, only editors may rate images.
        static var available: [Mode] { ServerAccess.current.canEdit ? allCases : [.scenes] }

        var id: String { rawValue }

        var label: String {
            switch self {
            case .scenes: return tr("scenes")
            case .images: return tr("images")
            }
        }

        var emptyIcon: String {
            switch self {
            case .scenes: return "film"
            case .images: return "photo"
            }
        }
    }

    struct Item: Identifiable, Equatable {
        let id: String
        let title: String
        /// Still thumbnail (scene screenshot / image thumbnail).
        let thumbnailURL: URL?
        /// Scene preview clip (`paths.preview`), when present.
        let previewURL: URL?
        /// Full image media — used for image videos (`paths.image`).
        let videoURL: URL?
        let isVideo: Bool
        /// width ÷ height when known (images); scenes always render 16:9.
        let aspectRatio: CGFloat?
        /// Joined performer names.
        let performerNames: String?
        var oCounter: Int
        let mode: Mode
        /// Minimal ``StashImage`` for opening ``FullScreenImageView`` (images mode).
        let openableImage: StashImage?

        var playbackURL: URL? {
            switch mode {
            case .scenes: return previewURL
            case .images: return isVideo ? videoURL : nil
            }
        }
    }

    /// What a round draws from. Random is the old behaviour; the rest narrow it so a round has a
    /// point ("all unrated scenes of this performer").
    enum Theme: Equatable, Identifiable {
        case random
        case newest
        case mostPlayed
        case performer(FilterEntityOption)
        case studio(FilterEntityOption)
        case tag(FilterEntityOption)

        var id: String {
            switch self {
            case .random: return "random"
            case .newest: return "newest"
            case .mostPlayed: return "mostPlayed"
            case .performer(let o): return "performer-\(o.id)"
            case .studio(let o): return "studio-\(o.id)"
            case .tag(let o): return "tag-\(o.id)"
            }
        }

        var label: String {
            switch self {
            case .random: return tr("random")
            case .newest: return tr("newest")
            case .mostPlayed: return tr("most_played")
            case .performer(let o), .studio(let o), .tag(let o): return o.name
            }
        }

        var icon: String {
            switch self {
            case .random: return "shuffle"
            case .newest: return "sparkles"
            case .mostPlayed: return "play.circle"
            case .performer: return "person.fill"
            case .studio: return "building.2.fill"
            case .tag: return "tag.fill"
            }
        }
    }

    private static let modeDefaultsKey = "stashy.rateMe.mode"
    private static let imageMediaKindDefaultsKey = "stashy.rateMe.imageMediaKind"
    private static let ratingHoldNanoseconds: UInt64 = 750_000_000

    @Published var mode: Mode = .scenes {
        didSet { UserDefaults.standard.set(mode.rawValue, forKey: Self.modeDefaultsKey) }
    }
    /// Images mode: Any / still images / videos only.
    @Published var imageMediaKind: ImageListMediaKind = .all {
        didSet { UserDefaults.standard.set(imageMediaKind.rawValue, forKey: Self.imageMediaKindDefaultsKey) }
    }
    @Published var item: Item?
    @Published var draftRating100: Int?
    @Published var isLoading = false
    @Published var isSubmitting = false
    @Published var isIncrementingO = false
    @Published var isDeleting = false
    @Published var errorMessage: String?
    @Published var remainingHint: Int?

    @Published var theme: Theme = .random

    private let client = GraphQLClient.shared
    private var skipIDs: Set<String> = []

    init() {
        if let raw = UserDefaults.standard.string(forKey: Self.modeDefaultsKey),
           let restored = Mode(rawValue: raw), Mode.available.contains(restored) {
            mode = restored
        }
        if let raw = UserDefaults.standard.string(forKey: Self.imageMediaKindDefaultsKey),
           let restored = ImageListMediaKind(rawValue: raw) {
            imageMediaKind = restored
        }
    }

    /// Themes that make sense for the current mode — images have no play count.
    var availableFixedThemes: [Theme] {
        mode == .scenes ? [.random, .newest, .mostPlayed] : [.random, .newest]
    }

    /// Restarts the endless queue on the current theme and mode.
    func startNewSession() async {
        if mode == .images, theme == .mostPlayed { theme = .random }
        await loadNext(resetSkip: true)
    }

    func selectTheme(_ newTheme: Theme) async {
        guard newTheme != theme else { return }
        theme = newTheme
        await startNewSession()
    }

    func loadNext(resetSkip: Bool = false) async {
        if resetSkip { skipIDs.removeAll() }
        isLoading = true
        errorMessage = nil
        draftRating100 = nil
        defer { isLoading = false }

        do {
            switch mode {
            case .scenes:
                item = try await fetchUnratedScene()
            case .images:
                item = try await fetchUnratedImage()
            }
            if item == nil {
                errorMessage = tr(mode == .scenes ? "empty_unrated_scenes_left_in_arg" : "empty_unrated_images_left_in_arg", theme.label)
            }
        } catch {
            item = nil
            errorMessage = error.localizedDescription
        }
    }

    func skip() async {
        if let id = item?.id {
            skipIDs.insert(id)
        }
        await loadNext()
    }

    /// `holdsSelection`: the star row keeps the picked stars on screen for a moment; a swipe has
    /// already thrown the card away, so it advances immediately.
    func submitRating(_ rating100: Int?, holdsSelection: Bool = true) async {
        guard let current = item else { return }
        isSubmitting = true
        draftRating100 = rating100
        defer { isSubmitting = false }

        do {
            let ok = try await mutateRating(id: current.id, mode: current.mode, rating100: rating100)
            guard ok else {
                errorMessage = tr("error_save_rating")
                draftRating100 = nil
                return
            }
            #if !os(tvOS)
            HapticManager.success()
            #endif
            switch current.mode {
            case .scenes:
                NotificationCenter.default.post(
                    name: NSNotification.Name("SceneRatingUpdated"),
                    object: nil,
                    userInfo: {
                        var info: [String: Any] = [
                            "sceneId": current.id,
                            "title": current.title
                        ]
                        if let rating100 { info["rating100"] = rating100 }
                        return info
                    }()
                )
            case .images:
                var userInfo: [String: Any] = [
                    "imageId": current.id,
                    "title": current.title
                ]
                if let rating100 {
                    userInfo["rating100"] = rating100
                }
                if let thumb = current.openableImage?.paths?.thumbnail
                    ?? current.openableImage?.paths?.preview
                    ?? current.openableImage?.paths?.image {
                    userInfo["thumbnailPath"] = thumb
                }
                NotificationCenter.default.post(
                    name: NSNotification.Name("ImageRatingUpdated"),
                    object: nil,
                    userInfo: userInfo
                )
            }
            // Keep the selected stars visible briefly before advancing.
            if holdsSelection {
                try? await Task.sleep(nanoseconds: Self.ratingHoldNanoseconds)
            }
            skipIDs.remove(current.id)
            await loadNext()
        } catch {
            errorMessage = error.localizedDescription
            draftRating100 = nil
        }
    }

    func incrementOCounter() async {
        guard var current = item, !isIncrementingO else { return }
        isIncrementingO = true
        let previous = current.oCounter
        current.oCounter = previous + 1
        item = current
        defer { isIncrementingO = false }

        do {
            let newCount = try await mutateIncrementO(id: current.id, mode: current.mode)
            current.oCounter = newCount ?? (previous + 1)
            item = current
            #if !os(tvOS)
            HapticManager.success()
            #endif
            switch current.mode {
            case .scenes:
                NotificationCenter.default.post(
                    name: NSNotification.Name("SceneOCounterUpdated"),
                    object: nil,
                    userInfo: ["sceneId": current.id, "oCounter": current.oCounter]
                )
            case .images:
                NotificationCenter.default.post(
                    name: NSNotification.Name("ImageOCounterUpdated"),
                    object: nil,
                    userInfo: ["imageId": current.id, "oCounter": current.oCounter]
                )
            }
        } catch {
            current.oCounter = previous
            item = current
            errorMessage = error.localizedDescription
        }
    }

    func deleteCurrent() async {
        guard let current = item, !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }

        do {
            let ok = try await mutateDestroy(id: current.id, mode: current.mode)
            guard ok else {
                errorMessage = current.mode == .scenes ? tr("error_delete_scene") : tr("error_delete_image")
                return
            }
            #if !os(tvOS)
            HapticManager.success()
            ToastManager.shared.show(
                current.mode == .scenes ? tr("scene_deleted") : tr("image_deleted"),
                icon: "trash",
                style: .success
            )
            #endif
            if current.mode == .scenes {
                // Mini player, Now Playing and the watchlist drop it like every other delete.
                NotificationCenter.default.post(
                    name: NSNotification.Name("SceneDeleted"),
                    object: nil,
                    userInfo: ["sceneId": current.id]
                )
            }
            skipIDs.remove(current.id)
            await loadNext()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    // MARK: Fetch

    /// `IntCriterionInput.value` is required by GraphQL even for IS_NULL (Stash ignores it in SQL).
    private var unratedFilter: [String: Any] {
        var filter = themeCriteria
        filter["rating100"] = ["modifier": "IS_NULL", "value": 0]
        return filter
    }

    private var unratedImageFilter: [String: Any] {
        var filter = unratedFilter
        if let path = imageMediaKind.pathCriterion {
            filter["path"] = path
        }
        return filter
    }

    /// The theme's narrowing, merged into the unrated / media-kind criteria.
    private var themeCriteria: [String: Any] {
        switch theme {
        case .random, .newest, .mostPlayed:
            return [:]
        case .performer(let o):
            return ["performers": ["value": [o.id], "modifier": "INCLUDES"]]
        case .studio(let o):
            return ["studios": ["value": [o.id], "modifier": "INCLUDES", "depth": 0]]
        case .tag(let o):
            return ["tags": ["value": [o.id], "modifier": "INCLUDES", "depth": 0]]
        }
    }

    /// Stash expects `random_<seed>` (not bare `random`). A page of 20, not 1: with a fixed sort
    /// (Newest, Most played) the first row is the same every time, so skipped items have to be
    /// stepped over inside the page.
    private var pageFilter: [String: Any] {
        let sort: (String, String)
        switch theme {
        case .newest: sort = ("created_at", "DESC")
        case .mostPlayed: sort = ("play_count", "DESC")
        default: sort = ("random_\(Int.random(in: 0...99_999_999))", "ASC")
        }
        return ["per_page": 20, "sort": sort.0, "direction": sort.1]
    }

    private func fetchUnratedScene() async throws -> Item? {
        let query = GraphQLQueries.loadQuery(named: "findScenesCompact")
        for _ in 0..<4 {
            let variables: [String: Any] = [
                "filter": pageFilter,
                "scene_filter": unratedFilter
            ]
            let res: RateMeSceneFindResponse = try await client.execute(query: query, variables: variables)
            remainingHint = res.data?.findScenes.count
            let page = res.data?.findScenes.scenes ?? []
            guard !page.isEmpty else { return nil }
            guard let scene = page.first(where: { !skipIDs.contains($0.id) }) else {
                // Everything on this page was skipped. A fixed sort would return it again.
                if theme == .newest || theme == .mostPlayed { skipIDs.removeAll() }
                continue
            }
            let preview = signedMediaURL(scene.paths?.preview)
            let performers = (scene.performers ?? [])
                .compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
                .joined(separator: ", ")
            return Item(
                id: scene.id,
                title: scene.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? tr("untitled_scene"),
                thumbnailURL: signedMediaURL(scene.paths?.screenshot),
                previewURL: preview,
                videoURL: nil,
                isVideo: preview != nil,
                aspectRatio: 16.0 / 9.0,
                performerNames: performers.nilIfEmpty,
                oCounter: scene.o_counter ?? 0,
                mode: .scenes,
                openableImage: nil
            )
        }
        return nil
    }

    private func fetchUnratedImage() async throws -> Item? {
        let query = GraphQLQueries.queryWithFragments("findImages")
        for _ in 0..<4 {
            let variables: [String: Any] = [
                "filter": pageFilter,
                "image_filter": unratedImageFilter
            ]
            let res: RateMeImageFindResponse = try await client.execute(query: query, variables: variables)
            remainingHint = res.data?.findImages.count
            let page = res.data?.findImages.images ?? []
            guard !page.isEmpty else { return nil }
            guard let image = page.first(where: { !skipIDs.contains($0.id) }) else {
                if theme == .newest { skipIDs.removeAll() }
                continue
            }

            let isVideo = Self.isVideoImage(image)
            let thumb = signedMediaURL(image.paths?.thumbnail)
                ?? signedMediaURL(image.paths?.preview)
            let media = signedMediaURL(image.paths?.image)
            let aspect: CGFloat? = {
                if let w = image.visual_files?.first?.width,
                   let h = image.visual_files?.first?.height,
                   w > 0, h > 0 {
                    return CGFloat(w) / CGFloat(h)
                }
                return isVideo ? (16.0 / 9.0) : 1
            }()

            let performers = (image.performers ?? [])
                .compactMap { $0.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty }
                .joined(separator: ", ")
            let galleryPerformers: [GalleryPerformer]? = image.performers?.compactMap { p in
                guard let name = p.name?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty else { return nil }
                return GalleryPerformer(id: p.id, name: name, image_path: nil)
            }
            let visualFiles: [ImageFile]? = image.visual_files?.compactMap { file in
                guard let path = file.path, !path.isEmpty else { return nil }
                return ImageFile(
                    path: path,
                    height: file.height,
                    width: file.width,
                    duration: file.duration,
                    basename: file.basename
                )
            }
            let openable = StashImage(
                id: image.id,
                title: image.title,
                rating100: image.rating100,
                o_counter: image.o_counter,
                organized: nil,
                date: nil,
                createdAt: nil,
                updatedAt: nil,
                paths: ImagePaths(
                    thumbnail: image.paths?.thumbnail,
                    preview: image.paths?.preview,
                    image: image.paths?.image
                ),
                visual_files: visualFiles,
                performers: galleryPerformers,
                studio: nil,
                galleries: nil,
                tags: nil
            )
            return Item(
                id: image.id,
                title: image.title?.trimmingCharacters(in: .whitespacesAndNewlines).nilIfEmpty ?? tr("untitled_image"),
                thumbnailURL: thumb ?? media,
                previewURL: nil,
                videoURL: isVideo ? media : nil,
                isVideo: isVideo,
                aspectRatio: aspect,
                performerNames: performers.nilIfEmpty,
                oCounter: image.o_counter ?? 0,
                mode: .images,
                openableImage: openable
            )
        }
        return nil
    }

    private static func isVideoImage(_ image: RateMeImageDTO) -> Bool {
        let videoExtensions: Set<String> = ["MP4", "MOV", "M4V", "WEBM", "MKV"]
        let candidates = [
            image.visual_files?.first?.basename,
            image.visual_files?.first?.path,
            image.paths?.image
        ].compactMap { $0 }
        for candidate in candidates {
            let clean = (candidate.components(separatedBy: "?").first ?? candidate)
            let ext = (clean as NSString).pathExtension.uppercased()
            if videoExtensions.contains(ext) { return true }
        }
        return false
    }

    private func signedMediaURL(_ path: String?) -> URL? {
        guard let path, !path.isEmpty else { return nil }
        if path.hasPrefix("http://") || path.hasPrefix("https://") {
            return signedURL(URL(string: path))
        }
        guard let config = ServerConfigManager.shared.loadConfig(), config.hasValidConfig else { return nil }
        return signedURL(URL(string: "\(config.baseURL)\(path.hasPrefix("/") ? "" : "/")\(path)"))
    }

    // MARK: Mutate

    private func mutateRating(id: String, mode: Mode, rating100: Int?) async throws -> Bool {
        let mutation: String
        let field: String
        switch mode {
        case .scenes:
            field = "sceneUpdate"
            mutation = """
            mutation RateMeSceneUpdate($input: SceneUpdateInput!) {
              sceneUpdate(input: $input) { id rating100 }
            }
            """
        case .images:
            field = "imageUpdate"
            mutation = """
            mutation RateMeImageUpdate($input: ImageUpdateInput!) {
              imageUpdate(input: $input) { id rating100 }
            }
            """
        }

        var input: [String: Any] = ["id": id]
        input["rating100"] = rating100.map { $0 as Any } ?? NSNull()
        let variables: [String: Any] = ["input": input]
        let res: RateMeMutationResponse = try await client.execute(query: mutation, variables: variables)
        switch field {
        case "sceneUpdate": return res.data?.sceneUpdate != nil
        case "imageUpdate": return res.data?.imageUpdate != nil
        default: return false
        }
    }

    private func mutateIncrementO(id: String, mode: Mode) async throws -> Int? {
        let mutation: String
        switch mode {
        case .scenes:
            mutation = """
            mutation RateMeSceneIncrementO($id: ID!) {
              sceneIncrementO(id: $id)
            }
            """
        case .images:
            mutation = """
            mutation RateMeImageIncrementO($id: ID!) {
              imageIncrementO(id: $id)
            }
            """
        }
        let res: RateMeIncrementOResponse
        do {
            res = try await client.execute(query: mutation, variables: ["id": id])
        } catch GraphQLNetworkError.schemaMismatch(let serverMessages) where mode == .scenes
                    && serverMessages.contains(where: { $0.contains("sceneIncrementO") || $0.contains("Cannot query field") }) {
            // Newer Stash: the field is gone → `sceneAddO` (same as Android `incrementSceneO`).
            let added: RateMeAddOResponse = try await client.execute(
                query: """
                mutation RateMeSceneAddO($id: ID!) {
                  sceneAddO(id: $id) { count }
                }
                """,
                variables: ["id": id]
            )
            return added.data?.sceneAddO?.count
        }
        switch mode {
        case .scenes: return res.data?.sceneIncrementO
        case .images: return res.data?.imageIncrementO
        }
    }

    private func mutateDestroy(id: String, mode: Mode) async throws -> Bool {
        let mutation: String
        switch mode {
        case .scenes:
            mutation = """
            mutation RateMeSceneDestroy($input: SceneDestroyInput!) {
              sceneDestroy(input: $input)
            }
            """
        case .images:
            mutation = """
            mutation RateMeImageDestroy($input: ImageDestroyInput!) {
              imageDestroy(input: $input)
            }
            """
        }
        let variables: [String: Any] = [
            "input": [
                "id": id,
                "delete_file": true,
                "delete_generated": true
            ]
        ]
        let res: RateMeDestroyResponse = try await client.execute(query: mutation, variables: variables)
        switch mode {
        case .scenes: return res.data?.sceneDestroy == true
        case .images: return res.data?.imageDestroy == true
        }
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

#if !os(tvOS)

// MARK: - Media (iOS)

private struct RateMeMediaView: View {
    let item: RateMeViewModel.Item

    @StateObject private var previewPlayer = AetherPreviewPlayer()
    @State private var isPreviewing = false
    @State private var autoplayTask: Task<Void, Never>?

    private var aspect: CGFloat {
        item.aspectRatio ?? (item.mode == .scenes ? (16.0 / 9.0) : 1)
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.08)

            if let url = item.thumbnailURL {
                CustomAsyncImage(url: url) { loader in
                    if loader.isLoading {
                        InlineSpinner(tint: .secondary)
                    } else if let image = loader.image {
                        image
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    } else {
                        placeholderIcon
                    }
                }
            } else {
                placeholderIcon
            }

            if isPreviewing {
                // Fit: the media box already carries the item's aspect ratio.
                AetherPreviewSurface(player: previewPlayer, fill: false)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }

            if item.playbackURL != nil && !isPreviewing {
                Image(systemName: "play.fill")
                    .font(.title2)
                    .foregroundStyle(.white)
                    .padding(12)
                    .background(Color.black.opacity(DesignTokens.Opacity.medium))
                    .clipShape(Circle())
            }
        }
        // Flexible proposal first, then aspect-fit so the layout height shrinks to the media.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .aspectRatio(aspect, contentMode: .fit)
        .clipped()
        .onAppear { scheduleAutoplay() }
        .onDisappear { stopPreview(releasePlayer: true) }
        .onChange(of: item.id) { _, _ in
            stopPreview(releasePlayer: true)
            scheduleAutoplay()
        }
    }

    private var placeholderIcon: some View {
        Image(systemName: item.mode.emptyIcon)
            .font(.system(size: 48))
            .foregroundStyle(.secondary)
    }

    private func scheduleAutoplay() {
        autoplayTask?.cancel()
        autoplayTask = nil
        guard item.playbackURL != nil else {
            stopPreview(releasePlayer: true)
            return
        }
        autoplayTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            startPreview()
        }
    }

    private func startPreview() {
        guard let url = item.playbackURL else { return }
        // The preview player loops on its own (`loopsAtEnd`).
        previewPlayer.start(url: url)
        withAnimation(.easeIn(duration: 0.2)) {
            isPreviewing = true
        }
    }

    private func stopPreview(releasePlayer: Bool) {
        autoplayTask?.cancel()
        autoplayTask = nil
        isPreviewing = false
        previewPlayer.stop(release: releasePlayer)
    }
}

// MARK: - UI

struct RateMeToolsView: View {
    @StateObject private var model = RateMeViewModel()
    @ObservedObject private var appearance = AppearanceManager.shared
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Avoids reloading when returning from `NavigationLink` (Watch Scene): `.task` restarts after disappear/reappear.
    @State private var didRunInitialRateMeLoad = false
    @State private var showDeleteConfirmation = false
    /// Settings › Design › Editing › Show Delete Button.
    @DeleteActionsShown(deletesFiles: true) private var showsDeleteActions
    @ObservedObject private var accessStore = ServerAccessStore.shared
    @State private var themePicker: ThemePickerKind?
    @Environment(\.toolsBreadcrumb) private var toolsBreadcrumb

    private var isRegular: Bool { horizontalSizeClass == .regular }

    enum ThemePickerKind: String, Identifiable {
        case performer, studio, tag
        var id: String { rawValue }
        var title: String {
            switch self {
            case .performer: return tr("performer")
            case .studio: return tr("studio")
            case .tag: return tr("tag")
            }
        }
        var searchTitle: String {
            switch self {
            case .performer: return tr("search_performers")
            case .studio: return tr("search_studios")
            case .tag: return tr("search_tags")
            }
        }
        var icon: String {
            switch self {
            case .performer: return "person.fill"
            case .studio: return "building.2.fill"
            case .tag: return "tag.fill"
            }
        }
    }

    // Same scheme as Match: section pills on top (here Scenes / Images), the themes below them,
    // one card for the item, and the actions in the bottom inset above the tab bar.
    var body: some View {
        VStack(spacing: 0) {
            if let err = model.errorMessage {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, DesignTokens.Tools.contentPadding)
            }

            content
                // The air the section pills used to give (they moved into the Tools row).
                .padding(.top, DesignTokens.Tools.menuTopPadding)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.appBackground)
        // What is rated (Scenes, Images, …) is the crumb after "RateMe", the theme sits right.
        .toolsBreadcrumbChrome(toolsBreadcrumb, crumb: {
            ToolsCrumbPickerMenu(
                title: tr("rateme_section"),
                options: RateMeViewModel.Mode.available.map {
                    ToolsRowMenuOption(value: $0, title: $0.label, systemImage: $0.emptyIcon)
                },
                selection: Binding(
                    get: { model.mode },
                    set: { if !model.isSubmitting { model.mode = $0 } }
                ),
                isDisabled: model.isSubmitting
            )
        }) {
            themeMenu
        }
        .onChange(of: accessStore.access) { _, _ in
            if !RateMeViewModel.Mode.available.contains(model.mode) { model.mode = .scenes }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if let item = model.item {
                actionRow(item)
                    .toolsHorizontalPadding(horizontalSizeClass)
                    .frame(maxWidth: isRegular ? 720 : .infinity)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 8)
                    .padding(.bottom, DesignTokens.Chrome.fabBottomPadding)
            }
        }
        .onAppear {
            guard !didRunInitialRateMeLoad else { return }
            didRunInitialRateMeLoad = true
            Task { await model.startNewSession() }
        }
        .onChange(of: model.mode) { _, _ in
            Task { await model.startNewSession() }
        }
        .onChange(of: model.imageMediaKind) { _, _ in
            guard model.mode == .images else { return }
            Task { await model.startNewSession() }
        }
        .sheet(item: $themePicker) { kind in
            RateMeThemePickerSheet(kind: kind, mode: model.mode) { option in
                themePicker = nil
                let theme: RateMeViewModel.Theme
                switch kind {
                case .performer: theme = .performer(option)
                case .studio: theme = .studio(option)
                case .tag: theme = .tag(option)
                }
                Task { await model.selectTheme(theme) }
            }
        }
        .alert(deleteConfirmationTitle, isPresented: $showDeleteConfirmation) {
            Button(tr("action_cancel"), role: .cancel) { }
            Button(tr("action_delete"), role: .destructive) {
                Task { await model.deleteCurrent() }
            }
        } message: {
            Text(deleteConfirmationMessage)
        }
    }

    private var deleteConfirmationTitle: String {
        model.mode == .scenes ? tr("confirm_really_delete_scene_and_files") : tr("confirm_really_delete_image_and_files")
    }

    private var deleteConfirmationMessage: String {
        let name = model.item?.title ?? (model.mode == .scenes ? tr("this_scene") : tr("this_image"))
        return tr("hint_arg_and_all_associated_files", name)
    }

    @ViewBuilder
    private var content: some View {
        if model.isLoading && model.item == nil {
            StandardLoadingView(message: tr("loading"))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if let item = model.item {
            // No scroll view: the media shrinks to the height left above the action row, so
            // the card (rating included) always ends above the buttons, whatever the format.
            VStack(spacing: 0) {
                itemCard(item)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: isRegular ? 720 : .infinity)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .toolsHorizontalPadding(horizontalSizeClass)
            .padding(.bottom, DesignTokens.Tools.menuBottomPadding)
        } else {
            ContentUnavailableView(
                tr("nothing_to_rate"),
                systemImage: model.mode.emptyIcon,
                // An error already shows in red above the pills.
                description: Text(tr(model.mode == .scenes ? "hint_all_scenes_already_have_rating" : "hint_all_images_already_have_rating"))
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Themes

    /// The round's theme (and in Images the media kind) as one menu at the right of the Tools
    /// row; it was a chip row above the card. Performer / Studio / Tag open their picker sheet.
    private var themeMenu: some View {
        Menu {
            Section(tr("theme")) {
                ForEach(model.availableFixedThemes) { theme in
                    Toggle(isOn: Binding(
                        get: { model.theme == theme },
                        set: { _ in
                            HapticManager.selection()
                            Task { await model.selectTheme(theme) }
                        }
                    )) {
                        Label(theme.label, systemImage: theme.icon)
                    }
                }
            }
            Section(tr("only")) {
                ForEach([ThemePickerKind.performer, .studio, .tag]) { kind in
                    let picked = pickedTheme(for: kind)
                    Toggle(isOn: Binding(
                        get: { picked != nil },
                        set: { _ in themePicker = kind }
                    )) {
                        Label(picked?.label ?? "\(kind.title)…", systemImage: kind.icon)
                    }
                }
            }
            if model.mode == .images {
                Section(tr("media")) {
                    Picker(tr("media"), selection: $model.imageMediaKind) {
                        ForEach(ImageListMediaKind.allCases) { kind in
                            Text(Self.mediaKindTitle(kind)).tag(kind)
                        }
                    }
                    .pickerStyle(.inline)
                }
            }
        } label: {
            ToolsRowMenuLabel(
                systemImage: model.theme.icon,
                isActive: model.mode == .images && model.imageMediaKind != .all
            )
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .stashyNeutralMenuItems()
        .fixedSize()
        .disabled(model.isSubmitting)
        .accessibilityLabel(tr("arg_theme", model.theme.label))
    }

    private func pickedTheme(for kind: ThemePickerKind) -> RateMeViewModel.Theme? {
        switch (kind, model.theme) {
        case (.performer, .performer), (.studio, .studio), (.tag, .tag): return model.theme
        default: return nil
        }
    }

    private static func mediaKindTitle(_ kind: ImageListMediaKind) -> String {
        switch kind {
        case .all: return tr("any_media")
        case .stillImage: return tr("images")
        case .video: return tr("videos")
        }
    }

    // MARK: Card

    /// One card like Match's battle card: media on top, title / performers / rating below.
    private func itemCard(_ item: RateMeViewModel.Item) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            RateMeMediaView(item: item)
                .frame(maxWidth: .infinity)
                .background(Color.black.opacity(0.08))
                .layoutPriority(-1)

            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    if let performers = item.performerNames {
                        Text(performers)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                ratingRow(item)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card)
                .stroke(Color.primary.opacity(0.1), lineWidth: 0.5)
        )
        .cardShadow()
        .opacity(model.isSubmitting ? 0.85 : 1)
    }

    /// Stars on the left; O-counter and delete as plain icon buttons on the right.
    private func ratingRow(_ item: RateMeViewModel.Item) -> some View {
        HStack(alignment: .center, spacing: 4) {
            StarRatingView(
                rating100: model.draftRating100,
                isInteractive: !model.isSubmitting && !model.isDeleting,
                size: 24,
                spacing: 4
            ) { newRating in
                Task { await model.submitRating(newRating) }
            }
            Spacer(minLength: 8)

            Button {
                Task { await model.incrementOCounter() }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: item.oCounter > 0
                          ? appearance.oCounterIconFilled
                          : appearance.oCounterIcon)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(item.oCounter > 0 ? appearance.tintColor : .secondary)
                    Text("\(item.oCounter)")
                        .font(.body.weight(.bold).monospacedDigit())
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                }
                .padding(.horizontal, 8)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(model.isSubmitting || model.isIncrementingO || model.isDeleting)
            .accessibilityLabel(tr("hint_o_count_arg_tap_to_increment", item.oCounter))

            if showsDeleteActions {
                Button {
                    HapticManager.light()
                    showDeleteConfirmation = true
                } label: {
                    Image(systemName: "trash")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.red)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(model.isSubmitting || model.isDeleting || model.isLoading)
                .accessibilityLabel(tr("action_delete"))
                .accessibilityHint(tr("hint_deletes_this_item_and_its"))
            }
        }
    }

    // MARK: Actions

    /// Same row as Match's duel actions: Skip bordered, Watch / Open prominent.
    private func actionRow(_ item: RateMeViewModel.Item) -> some View {
        HStack(spacing: 10) {
            Button {
                HapticManager.light()
                Task { await model.skip() }
            } label: {
                Label(tr("action_skip"), systemImage: "forward.fill")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(model.isSubmitting || model.isLoading)

            if item.mode == .scenes {
                NavigationLink {
                    SceneDetailView(scene: Self.stubScene(from: item))
                } label: {
                    Label(tr("watch"), systemImage: "play.fill")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(appearance.tintColor)
                .simultaneousGesture(TapGesture().onEnded { HapticManager.light() })
                .disabled(model.isSubmitting || model.isLoading)
                .accessibilityLabel(tr("watch_scene"))
                .accessibilityHint(tr("hint_opens_this_scene_back_returns"))
            } else if let image = item.openableImage {
                NavigationLink {
                    FullScreenImageView(images: .constant([image]), selectedImageId: image.id)
                } label: {
                    Label(tr("action_open"), systemImage: "arrow.up.left.and.arrow.down.right")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .tint(appearance.tintColor)
                .simultaneousGesture(TapGesture().onEnded { HapticManager.light() })
                .disabled(model.isSubmitting || model.isLoading)
                .accessibilityLabel(tr("action_open_image"))
                .accessibilityHint(tr("hint_opens_this_image_back_returns"))
            }
        }
    }

    /// Minimal ``Scene`` for deep-link; ``SceneDetailView`` loads full details on appear.
    private static func stubScene(from item: RateMeViewModel.Item) -> Scene {
        Scene(
            id: item.id,
            title: item.title,
            details: nil,
            date: nil,
            duration: nil,
            studio: nil,
            performers: [],
            files: nil,
            tags: nil,
            galleries: nil,
            organized: nil,
            resumeTime: nil,
            playCount: nil,
            oCounter: item.oCounter,
            rating100: nil,
            createdAt: nil,
            updatedAt: nil,
            paths: nil,
            sceneMarkers: nil,
            interactive: nil
        )
    }
}

// MARK: - Theme picker

/// Performer / studio / tag for a RateMe theme, from the shared filter picker store (most used
/// first, name search for the long tail).
private struct RateMeThemePickerSheet: View {
    let kind: RateMeToolsView.ThemePickerKind
    let mode: RateMeViewModel.Mode
    let onPick: (FilterEntityOption) -> Void

    @ObservedObject private var store = FilterPickerOptionsStore.shared
    @Environment(\.stashyDismiss) private var dismiss
    @State private var query = ""

    private var storeKind: FilterPickerOptionsStore.Kind {
        switch (kind, mode) {
        case (.performer, _): return .performers
        case (.studio, .scenes): return .studios
        case (.studio, .images): return .imageStudios
        case (.tag, .scenes): return .tags
        case (.tag, .images): return .imageTags
        }
    }

    private var options: [FilterEntityOption] {
        let all = store.availableOptions(storeKind)
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return all }
        return all.filter { $0.name.localizedCaseInsensitiveContains(term) }
    }

    var body: some View {
        // Same build as the scene detail popups (Edit Performers / Tags / Studio): modal sheet
        // chrome with Back, a "Search …" section holding the text field and the list below it.
        NavigationView {
            Form {
                Section(header: Text(kind.searchTitle)) {
                    TextField(tr("placeholder_search"), text: $query)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    if store.isLoading(storeKind) && options.isEmpty {
                        HStack { Spacer(); ProgressView(tr("loading_ellipsis")); Spacer() }.padding()
                    } else {
                        ForEach(options.prefix(50)) { option in
                            HStack {
                                Text(option.name)
                                Spacer()
                            }
                            .contentShape(Rectangle())
                            .onTapGesture {
                                HapticManager.selection()
                                onPick(option)
                            }
                        }
                        if options.count > 50 {
                            Text(tr("type_more_to_refine_menu")).font(.caption).foregroundColor(.secondary)
                        }
                        if store.isSearching(storeKind) {
                            HStack { Spacer(); ProgressView(); Spacer() }
                        } else if !query.isEmpty && options.isEmpty {
                            Text(tr("empty_results_for_arg", query))
                                .foregroundColor(.secondary)
                        }
                    }
                }
                .listRowBackground(Color.secondaryAppBackground)
            }
            .applyAppBackground()
            .scrollContentBackground(.hidden)
            .stashyModalSheetChrome(kind.title, onBack: { dismiss() })
            .onChange(of: query) { _, newValue in
                store.search(storeKind, query: newValue)
            }
            .onAppear { store.load(storeKind) }
        }
    }
}

#endif
