#if !os(tvOS)
import SwiftUI
#if canImport(UIKit)
import UIKit
#else
import AppKit
#endif
import ObjectiveC

/// Line height of a tag chip's label. A symbol-only pill (the "+" in the tag rows)
/// would otherwise render shorter than the chips it sits next to.
let tagChipGlyphHeight: CGFloat = UIFont.systemFont(ofSize: 12, weight: .semibold).lineHeight

// MARK: - Glass

/// Central glass transparency (Settings › Appearance). 1 = pure glass, lower values lay a
/// wash under the glass content so less of the backdrop shows through.
enum StashyGlass {
    static var dimOpacity: Double {
        let t = AppearanceManager.shared.glassTransparency
        return max(0, min(1, 1 - t)) * 0.85
    }
}

/// Everything chrome is drawn through. Answers the system's accessibility settings in one place:
/// Reduce Transparency gets an opaque fill, Increase Contrast a visible edge. Chrome has a fixed
/// height, so its text stops growing at xxLarge (Large Content Viewer covers the rest).
private struct StashyGlassModifier<S: Shape>: ViewModifier {
    let shape: S
    let tint: Color?

    // Without this the transparency slider did nothing: `StashyGlass.dimOpacity` is read in
    // `body`, and SwiftUI skips a modifier's body while its own inputs stay equal.
    @ObservedObject private var appearance = AppearanceManager.shared
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        // `contentShape` on every branch: at 100 % transparency the wash has opacity 0
        // and a fully transparent fill is not hit-testable, so taps on the chrome fell
        // through to whatever lay underneath.
        glass(content.dynamicTypeSize(...DynamicTypeSize.xxLarge))
            .overlay {
                if contrast == .increased {
                    shape.stroke(Color.primary.opacity(0.6), lineWidth: 1)
                }
            }
            .contentShape(shape)
    }

    @ViewBuilder
    private func glass<V: View>(_ view: V) -> some View {
        if reduceTransparency {
            view.background(shape.fill(tint ?? Color.secondaryAppBackground))
        } else if #available(iOS 26.0, macOS 26.0, *) {
            view
                .background(shape.fill((tint ?? .black).opacity(StashyGlass.dimOpacity)))
                .glassEffect(tint.map { .regular.tint($0) } ?? .regular, in: shape)
        } else {
            // Pre-26 fallback: material plus a translucent wash and a hairline.
            view
                .background(shape.fill(tint.map { $0.opacity(0.6 + 0.4 * StashyGlass.dimOpacity) }
                                       ?? Color.black.opacity(StashyGlass.dimOpacity)))
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.stroke(Color.white.opacity(0.25), lineWidth: 0.5))
        }
    }
}

extension View {
    /// Liquid Glass where the system has it, a material fill with a hairline everywhere else.
    /// Shared by the Aether transport surface and the Feeds overlay chrome.
    func stashyGlass<S: Shape>(shape: S) -> some View {
        modifier(StashyGlassModifier(shape: shape, tint: nil))
    }

    /// Tinted glass — the same material as `stashyGlass`, coloured with `tint` (accent Back
    /// pills, selected chrome chips).
    func stashyGlass<S: Shape>(shape: S, tint: Color) -> some View {
        modifier(StashyGlassModifier(shape: shape, tint: tint))
    }

    /// Chrome chip fill: a selected chip is tinted glass, an inactive one plain glass.
    /// `activeColor == nil` means "not selected".
    @ViewBuilder
    func stashyChromeFill<S: Shape>(shape: S, activeColor: Color?) -> some View {
        if let activeColor {
            self.stashyGlass(shape: shape, tint: activeColor)
        } else {
            self.stashyGlass(shape: shape)
        }
    }
}

// MARK: - Swipe-back with hidden system navigation bar

#if os(iOS)
/// Long-lived pop-gesture delegate on the `UINavigationController` itself.
/// Avoids dangling delegates when a detail's representable is deallocated mid-gesture,
/// and rejects root-level swipes that otherwise freeze NavigationStack.
private final class StashyNavPopGestureDelegate: NSObject, UIGestureRecognizerDelegate {
    weak var navigationController: UINavigationController?

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        (navigationController?.viewControllers.count ?? 0) > 1
    }
}

private enum StashyNavPopGestureStorage {
    private static var key: UInt8 = 0

    static func install(on nav: UINavigationController) {
        // Always leave the recognizer enabled — gating belongs in shouldBegin.
        // Toggling `isEnabled` from embedded root hosts (Feeds/Pics) races with
        // pushed details and can permanently disable swipe-back.
        if let existing = objc_getAssociatedObject(nav, &key) as? StashyNavPopGestureDelegate {
            existing.navigationController = nav
            nav.interactivePopGestureRecognizer?.delegate = existing
            nav.interactivePopGestureRecognizer?.isEnabled = true
            return
        }
        let delegate = StashyNavPopGestureDelegate()
        delegate.navigationController = nav
        objc_setAssociatedObject(nav, &key, delegate, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        nav.interactivePopGestureRecognizer?.delegate = delegate
        nav.interactivePopGestureRecognizer?.isEnabled = true
    }

    static func nearestNavigationController(from start: UIViewController?) -> UINavigationController? {
        var current = start
        while let vc = current {
            if let nav = vc as? UINavigationController { return nav }
            if let nav = vc.navigationController { return nav }
            current = vc.parent
        }
        return nil
    }
}

/// Hides the UIKit navigation bar (avoids empty bar after push from `.searchable`) and
/// re-enables `interactivePopGestureRecognizer` for custom top chrome.
/// Apply via `.enableSwipeBackWhenNavBarHidden()`.
private struct SwipeBackGestureEnabler: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> SwipeBackEnablerViewController {
        SwipeBackEnablerViewController()
    }

    func updateUIViewController(_ uiViewController: SwipeBackEnablerViewController, context: Context) {
        uiViewController.applyCustomChromeNavBar()
    }
}

/// Reliable back for pushed details: `Environment.dismiss` is often a no-op when the
/// screen uses `safeAreaInset` chrome. Falls back to UIKit `popViewController`.
struct StashyNavigationBackTrigger: UIViewControllerRepresentable {
    @Binding var trigger: UUID?
    var dismissFallback: () -> Void

    final class Host: UIViewController {}

    final class Coordinator {
        var lastHandled: UUID?
        var dismissFallback: () -> Void

        init(dismissFallback: @escaping () -> Void) {
            self.dismissFallback = dismissFallback
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(dismissFallback: dismissFallback)
    }

    func makeUIViewController(context: Context) -> Host {
        let host = Host()
        host.view.isHidden = true
        host.view.isUserInteractionEnabled = false
        return host
    }

    func updateUIViewController(_ uiViewController: Host, context: Context) {
        context.coordinator.dismissFallback = dismissFallback
        if let nav = StashyNavPopGestureStorage.nearestNavigationController(from: uiViewController) {
            StashyNavPopGestureStorage.install(on: nav)
        }
        guard let token = trigger, context.coordinator.lastHandled != token else { return }
        context.coordinator.lastHandled = token
        // Consume once; defer so we run after the current SwiftUI update cycle.
        DispatchQueue.main.async {
            self.trigger = nil
            if let nav = StashyNavPopGestureStorage.nearestNavigationController(from: uiViewController),
               nav.viewControllers.count > 1 {
                nav.popViewController(animated: true)
            } else {
                context.coordinator.dismissFallback()
            }
        }
    }
}

private final class SwipeBackEnablerViewController: UIViewController {
    private var restoredNavigationBarHidden: Bool?

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        applyCustomChromeNavBar()
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        applyCustomChromeNavBar()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        enforceHiddenNavigationBar()
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        guard let nav = navigationController else { return }

        // Mutating bar visibility mid interactive-pop desyncs SwiftUI NavigationStack
        // (detail can stay "pushed" after the swipe animation finishes).
        if let coordinator = transitionCoordinator, coordinator.isInteractive {
            let restoreHidden = restoredNavigationBarHidden ?? false
            coordinator.notifyWhenInteractionChanges { [weak nav] context in
                guard let nav else { return }
                if context.isCancelled {
                    nav.setNavigationBarHidden(true, animated: false)
                    StashyNavPopGestureStorage.install(on: nav)
                } else {
                    nav.setNavigationBarHidden(restoreHidden, animated: false)
                    StashyNavPopGestureStorage.install(on: nav)
                }
            }
            return
        }

        if isMovingFromParent || isBeingDismissed {
            nav.setNavigationBarHidden(restoredNavigationBarHidden ?? false, animated: animated)
        } else {
            // Pushing a child (e.g. SceneDetail) — show the system bar again.
            nav.setNavigationBarHidden(false, animated: animated)
        }
        StashyNavPopGestureStorage.install(on: nav)
    }

    override func didMove(toParent parent: UIViewController?) {
        super.didMove(toParent: parent)
        if parent != nil {
            applyCustomChromeNavBar()
        }
    }

    func applyCustomChromeNavBar() {
        guard let nav = navigationController else { return }
        if restoredNavigationBarHidden == nil {
            restoredNavigationBarHidden = nav.isNavigationBarHidden
        }
        // UIKit hide removes the blank bar that SwiftUI `.toolbar(.hidden)` can leave
        // when pushing from a `.searchable` root.
        if !nav.isNavigationBarHidden {
            nav.setNavigationBarHidden(true, animated: false)
        }
        StashyNavPopGestureStorage.install(on: nav)
    }

    /// Sheet present/dismiss über einem gepushten Detail (z. B. Filter-Sheet im Profil,
    /// gepusht aus der Suche) blendet die System-Bar wieder ein — ohne Lifecycle-Callback,
    /// den `applyCustomChromeNavBar` abfangen könnte → leere Zeile über dem Custom-Chrome.
    /// Layout-Passes laufen beim Sheet-Auf/-Zu Abbau trotzdem; außerhalb von Push/Pop-
    /// Transitionen erzwingen wir den Hidden-Zustand daher hier erneut — aber nur, solange
    /// DIESES Detail Stack-Top ist, sonst würde die Bar gepushter Kinder (Szene-Detail etc.)
    /// weggeräumt.
    private func enforceHiddenNavigationBar() {
        guard let nav = navigationController else { return }
        guard transitionCoordinator == nil, nav.transitionCoordinator == nil else { return }
        if let top = nav.topViewController, isContained(in: top), !nav.isNavigationBarHidden {
            nav.setNavigationBarHidden(true, animated: false)
        }
    }

    private func isContained(in ancestor: UIViewController) -> Bool {
        var current: UIViewController? = self
        while let vc = current {
            if vc === ancestor { return true }
            current = vc.parent
        }
        return false
    }
}

/// Pops the enclosing `UINavigationController` to root when `trigger` changes.
/// Used by catalogue sub-tab switches so a stuck detail can't cover the new list.
private struct NavigationPopToRootOnChange: UIViewControllerRepresentable {
    let trigger: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIViewController(context: Context) -> UIViewController {
        let vc = UIViewController()
        vc.view.isHidden = true
        vc.view.isUserInteractionEnabled = false
        return vc
    }

    func updateUIViewController(_ uiViewController: UIViewController, context: Context) {
        if context.coordinator.lastTrigger == nil {
            context.coordinator.lastTrigger = trigger
            return
        }
        guard context.coordinator.lastTrigger != trigger else { return }
        context.coordinator.lastTrigger = trigger
        // Defer so SwiftUI finishes swapping the catalogue root first.
        DispatchQueue.main.async {
            uiViewController.navigationController?.popToRootViewController(animated: false)
        }
    }

    final class Coordinator {
        var lastTrigger: String?
    }
}

#else
// macOS: NavigationStack has no UINavigationController to patch. Back goes through the
// fallback (SwiftUI `dismiss`); the nav-bar / swipe-back helpers have nothing to do.
private struct SwipeBackGestureEnabler: View {
    var body: some View { Color.clear.frame(width: 0, height: 0) }
}

struct StashyNavigationBackTrigger: View {
    @Binding var trigger: UUID?
    var dismissFallback: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .onChange(of: trigger) { _, token in
                guard token != nil else { return }
                DispatchQueue.main.async {
                    trigger = nil
                    dismissFallback()
                }
            }
    }
}

private struct NavigationPopToRootOnChange: View {
    let trigger: String
    var body: some View { Color.clear.frame(width: 0, height: 0) }
}
#endif

/// Custom chrome sits under the status bar on every idiom.
///
/// Bis iPadOS 17 saß die Tab-Bar unten, deshalb lag die Chrome auf iPad darüber.
/// Seit iPadOS 18 (Deployment-Target) schwebt die Tab-Bar oben; die untere Platzierung
/// war damit nicht nur optisch getrennt, sondern per `safeAreaInset` auch nicht mehr
/// antippbar (Back/Edit/FAB fielen auf den Inhalt darunter durch).
enum StashyChromePlacement {
    static var prefersBottom: Bool { false }

    static var edge: VerticalEdge {
        prefersBottom ? .bottom : .top
    }
}

#if os(iOS)
/// The iPad tab bar floats over the top of each tab, and the tab's safe area normally makes room for
/// it. Now and then (seen on iPadOS 26) that room is missing and the section bar lands in the tab
/// bar's row, half hidden behind it. This measures the visible tab bar of the bar's own tab bar
/// controller and reports how far the bar has to move down; zero whenever the safe area is right.
/// It measures the top of the whole bar, which the clearance does not move, so it never feeds back.
struct TabBarClearanceProbe: UIViewRepresentable {
    @Binding var clearance: CGFloat

    func makeUIView(context: Context) -> ProbeView {
        let view = ProbeView()
        view.isUserInteractionEnabled = false
        view.onChange = { value in
            if abs(clearance - value) > 0.5 { clearance = value }
        }
        return view
    }

    func updateUIView(_ uiView: ProbeView, context: Context) {
        uiView.onChange = { value in
            if abs(clearance - value) > 0.5 { clearance = value }
        }
    }

    final class ProbeView: UIView {
        var onChange: ((CGFloat) -> Void)?
        private weak var tabBar: UIView?
        private var timer: Timer?
        private static let gap: CGFloat = 8

        override func didMoveToWindow() {
            super.didMoveToWindow()
            timer?.invalidate()
            timer = nil
            tabBar = nil
            guard window != nil else { return }
            check()
            // The broken case never relayouts this view, so look again now and then. Cheap: two
            // frame conversions once the tab bar is cached.
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.check() }
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            check()
        }

        private func check() {
            guard let window, traitCollection.userInterfaceIdiom == .pad,
                  let bar = tabBar ?? findTabBar() else {
                report(0)
                return
            }
            tabBar = bar
            guard bar.window === window, !bar.isHidden, bar.alpha > 0.01 else {
                report(0)
                return
            }
            let barFrame = bar.convert(bar.bounds, to: window)
            let myFrame = convert(bounds, to: window)
            // Only a tab bar at the top, sharing columns with this bar.
            guard barFrame.minY < window.bounds.midY,
                  barFrame.maxX > myFrame.minX, barFrame.minX < myFrame.maxX else {
                report(0)
                return
            }
            report(max(0, (barFrame.maxY + Self.gap - myFrame.minY).rounded()))
        }

        private func report(_ value: CGFloat) {
            onChange?(value)
        }

        /// The floating tab bar of the tab bar controller this view lives in. A full-screen cover or
        /// a sheet has none, so their bars are never moved.
        private func findTabBar() -> UIView? {
            var responder: UIResponder? = self
            var controller: UIViewController?
            while let next = responder?.next {
                if let vc = next as? UIViewController { controller = vc; break }
                responder = next
            }
            guard let root = controller?.tabBarController?.view else { return nil }
            return Self.firstView(in: root) { String(describing: type(of: $0)).hasSuffix("FloatingTabBar") }
        }

        private static func firstView(in view: UIView, depth: Int = 0, where match: (UIView) -> Bool) -> UIView? {
            if match(view) { return view }
            guard depth < 30 else { return nil }
            for sub in view.subviews {
                if let found = firstView(in: sub, depth: depth + 1, where: match) { return found }
            }
            return nil
        }
    }
}
#endif

/// Section dock (Home / Tools / Settings) with divider on the correct side for top vs bottom placement.
///
/// `isOpaque` adds a solid fill under the `.bar` material for sheets, where the presenting view would
/// otherwise shine through. The bar stays on the app-wide dark chrome scheme, so the fill is resolved
/// from the same environment instead of a hardcoded trait collection.
struct StashySectionChromeBar<Content: View>: View {
    var isOpaque: Bool = false
    @ViewBuilder var content: () -> Content
    /// Room left for the iPad tab bar when the safe area forgot it (see `TabBarClearanceProbe`).
    @State private var tabBarClearance: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            if StashyChromePlacement.prefersBottom {
                Divider().overlay(Color.white.opacity(0.15))
                content()
            } else {
                Color.clear.frame(height: tabBarClearance)
                content()
                Divider().overlay(Color.white.opacity(0.15))
            }
        }
        #if os(iOS)
        .background {
            if !StashyChromePlacement.prefersBottom {
                TabBarClearanceProbe(clearance: $tabBarClearance)
            }
        }
        #endif
        .background {
            if isOpaque {
                Color(UIColor.secondarySystemGroupedBackground)
            }
        }
        .background(.bar)
        .colorScheme(.dark)
    }
}

/// The standard top chrome of a detail page: Back on the left, the section pills right-aligned
/// (scrolling when they don't fit). A page without tabs has room for its few actions at the right
/// (`trailingSlots`); tabbed pages keep theirs in the floating bar.
struct StashyDetailTopBar<Tab: Hashable>: View {
    var backTitle: String = tr("back")
    var backIcon: String = "chevron.left"
    var onBack: () -> Void
    /// Right-aligned label for pages without tabs (a download's name, "3 / 20").
    var title: String? = nil
    /// Round buttons right after Back.
    var besideBack: [CatalogChromeSlot] = []
    /// A labelled pill at the right edge (Now Playing's Details).
    var trailingAction: (title: String, systemImage: String, action: () -> Void)? = nil
    /// Round action buttons at the right edge (a scene's Download / Delete).
    var trailingSlots: [CatalogChromeSlot] = []
    var tabs: [Tab] = []
    var selection: Tab? = nil
    var icon: (Tab) -> String = { _ in "circle" }
    var label: (Tab) -> String = { _ in "" }
    var onSelect: (Tab) -> Void = { _ in }

    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        StashySectionChromeBar {
            HStack(spacing: StashyExpandingDock.itemSpacing) {
                StashyChromeBackButton(title: backTitle, systemImage: backIcon, action: onBack)
                ForEach(Array(besideBack.enumerated()), id: \.offset) { _, slot in
                    ChromeCircleButton(systemImage: slot.systemImage, accessibilityLabel: slot.accessibilityLabel, action: slot.action)
                }
                Spacer(minLength: StashyExpandingDock.itemSpacing)
                if let title, tabs.count <= 1 {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                if tabs.count > 1 {
                    ViewThatFits(in: .horizontal) {
                        pills
                        ScrollView(.horizontal, showsIndicators: false) { pills }
                            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
                    }
                    .layoutPriority(-1)
                }
                ForEach(Array(trailingSlots.enumerated()), id: \.offset) { _, slot in
                    DetailTopBarSlotButton(slot: slot)
                }
                if let trailingAction {
                    Button(action: trailingAction.action) {
                        HStack(spacing: StashyExpandingDock.iconLabelSpacing) {
                            Image(systemName: trailingAction.systemImage)
                                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                            Text(trailingAction.title)
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundColor(.white)
                        .modifier(StashyChromePillStyle(height: StashyExpandingDock.activeHeight, accent: false))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(trailingAction.title)
                }
            }
            .frame(minHeight: StashyExpandingDock.activeHeight)
            .padding(.horizontal, StashyExpandingDock.edgePadding)
            .padding(.vertical, 8)
        }
    }

    private var pills: some View {
        HStack(spacing: StashyExpandingDock.itemSpacing) {
            ForEach(tabs, id: \.self) { tab in
                let isSelected = selection == tab
                Button {
                    guard !isSelected else { return }
                    HapticManager.light()
                    withAnimation(StashyExpandingDock.selectionAnimation) { onSelect(tab) }
                } label: {
                    Image(systemName: icon(tab))
                        .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                        .foregroundColor(isSelected ? Color.onAppTint : .white.opacity(StashyExpandingDock.inactiveIconOpacity))
                        .frame(width: StashyExpandingDock.circleSize, height: StashyExpandingDock.circleSize)
                        .stashyChromeFill(
                            shape: Capsule(style: .continuous),
                            activeColor: isSelected ? appearance.tintColor : nil
                        )
                        .contentShape(Capsule(style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(label(tab))
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
    }
}

extension StashyDetailTopBar where Tab == Never {
    /// A detail page without section tabs: Back only.
    init(
        backTitle: String = tr("back"),
        backIcon: String = "chevron.left",
        title: String? = nil,
        besideBack: [CatalogChromeSlot] = [],
        trailingAction: (title: String, systemImage: String, action: () -> Void)? = nil,
        trailingSlots: [CatalogChromeSlot] = [],
        onBack: @escaping () -> Void
    ) {
        self.init(
            backTitle: backTitle, backIcon: backIcon, onBack: onBack, title: title,
            besideBack: besideBack, trailingAction: trailingAction, trailingSlots: trailingSlots, tabs: []
        )
    }
}

/// A floating-bar action as a round glass button in a top bar: the same glyph (tint, active dot)
/// at the size of the bar's other circles.
struct DetailTopBarSlotButton: View {
    let slot: CatalogChromeSlot
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        Group {
            if let menuContent = slot.menuContent {
                DetailTopBarMenu(
                    key: "\(slot.menuKey)|\(slot.systemImage)|\(slot.isActive)",
                    tint: appearance.tintColor,
                    content: menuContent,
                    label: AnyView(glyph)
                )
                .equatable()
            } else {
                Button(action: slot.action) { glyph }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(slot.accessibilityLabel)
        .accessibilityHint(slot.accessibilityHint ?? "")
    }

    private var glyph: some View {
        Image(systemName: slot.systemImage)
            .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
            .foregroundColor(slot.isActive ? appearance.tintColor : (slot.tint ?? .white.opacity(StashyExpandingDock.inactiveIconOpacity)))
            .frame(width: StashyExpandingDock.circleSize, height: StashyExpandingDock.circleSize)
            .stashyGlass(shape: Circle())
            .overlay(alignment: .topTrailing) {
                if slot.isActive {
                    Circle()
                        .fill(appearance.tintColor)
                        .frame(width: 9, height: 9)
                        .offset(x: -1, y: 1)
                }
            }
            .contentShape(Circle())
    }
}

/// The menu of a top bar slot, redrawn only when its key or the accent color changes. A page
/// that redraws often (a playing scene) would otherwise replace the open menu each time.
private struct DetailTopBarMenu: View, Equatable {
    let key: String
    let tint: Color
    let content: AnyView
    let label: AnyView

    nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.tint == rhs.tint
    }

    var body: some View {
        Menu { content } label: { label }
            .menuStyle(.button)
            .menuIndicator(.hidden)
    }
}

/// Shared Back pill used by detail / settings chrome bars.
struct StashyChromeBackButton: View {
    var title: String = tr("back")
    var systemImage: String = "chevron.left"
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: StashyExpandingDock.iconLabelSpacing) {
                Image(systemName: systemImage)
                    .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                Text(title)
                    .font(.subheadline.weight(.semibold))
            }
            .foregroundColor(Color.onAppTint)
            .modifier(StashyChromePillStyle(height: StashyExpandingDock.activeHeight, accent: true))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
    }
}

/// Modal catalog filter/sort sheet chrome (title default “Settings”) — not the system nav bar.
struct CatalogSettingsSheetChromeBar: View {
    var title: String = tr("settings")
    var hasSelectedPreset: Bool
    /// Name der gewählten Vorlage für "Update ‹Name›" im Speichern-Dialog.
    var selectedPresetName: String? = nil
    var onReset: () -> Void
    var onRequestSave: () -> Void
    var onRequestSaveAs: () -> Void
    var onRequestRename: () -> Void
    var onRequestDelete: () -> Void

    @Environment(\.stashyDismiss) private var dismiss
    @State private var showSaveChoice = false

    var body: some View {
        StashySectionChromeBar(isOpaque: true) {
            HStack(spacing: 8) {
                Button(action: onReset) {
                    Text(tr("action_reset"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.red)
                        .modifier(StashyChromePillStyle(height: StashyExpandingDock.activeHeight))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("action_reset"))

                Text(title)
                    .font(.title3.weight(.semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)

                // Ein Speichern-Dialog (Alert) wie bei Merge Tags/Studios: Update der
                // gewählten Vorlage, neu anlegen, umbenennen, löschen.
                // Gespeicherte Filter liegen auf dem Server: nur mit Schreibrecht.
                if ServerAccess.current.canEdit {
                    Button {
                        showSaveChoice = true
                    } label: {
                        Text(tr("action_save"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundColor(.white)
                            .modifier(StashyChromePillStyle(height: StashyExpandingDock.activeHeight))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(tr("action_save_filter"))
                    .alert(tr("action_save_filter"), isPresented: $showSaveChoice) {
                        if hasSelectedPreset {
                            Button(selectedPresetName.map { tr("action_update_arg", $0) } ?? tr("action_update")) { onRequestSave() }
                        }
                        Button(tr("action_save_as_new")) { onRequestSaveAs() }
                        if hasSelectedPreset {
                            Button(tr("action_rename")) { onRequestRename() }
                            Button(tr("action_delete"), role: .destructive) { onRequestDelete() }
                        }
                        Button(tr("action_cancel"), role: .cancel) {}
                    }
                }

                // Closing the sheet was swipe-only, which is awkward right after tapping Done in
                // the advanced editor one level up.
                Button {
                    dismiss()
                } label: {
                    Text(tr("action_done"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundColor(.white)
                        .modifier(StashyChromePillStyle(height: StashyExpandingDock.activeHeight))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("action_close_filters"))
            }
            .frame(minHeight: StashyExpandingDock.activeHeight)
            .padding(.horizontal, StashyExpandingDock.edgePadding)
            .padding(.vertical, 10)
        }
    }
}

private struct CatalogSettingsSheetChromeModifier: ViewModifier {
    var hasSelectedPreset: Bool
    var selectedPresetName: String? = nil
    var onReset: () -> Void
    var onRequestSave: () -> Void
    var onRequestSaveAs: () -> Void
    var onRequestRename: () -> Void
    var onRequestDelete: () -> Void

    func body(content: Content) -> some View {
        content
            .withToasts() // The app-wide toasts are hidden beneath an open sheet.
            .hideSystemNavigationBarForCustomChrome()
            // Modal sheets always pin chrome to the top (unlike tab-root chrome on iPad).
            .safeAreaInset(edge: .top, spacing: 16) {
                CatalogSettingsSheetChromeBar(
                    hasSelectedPreset: hasSelectedPreset,
                    selectedPresetName: selectedPresetName,
                    onReset: onReset,
                    onRequestSave: onRequestSave,
                    onRequestSaveAs: onRequestSaveAs,
                    onRequestRename: onRequestRename,
                    onRequestDelete: onRequestDelete
                )
            }
    }
}

/// Trailing text action in modal/detail chrome (Save / Done / Apply / …).
struct StashyChromeTrailingTextButton: View {
    let title: String
    var enabled: Bool = true
    var isBusy: Bool = false
    let action: () -> Void
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        Button(action: action) {
            // Enabled = filled with the accent like the Back pill, so it never reads as greyed
            // out; disabled stays plain glass with dimmed text.
            Text(isBusy ? "…" : title)
                .font(.subheadline.weight(.semibold))
                .foregroundColor(enabled && !isBusy ? .white : .white.opacity(0.35))
                .modifier(StashyChromePillStyle(height: StashyExpandingDock.activeHeight,
                                                accent: enabled && !isBusy))
        }
        .buttonStyle(.plain)
        .disabled(!enabled || isBusy)
        .accessibilityLabel(title)
    }
}

/// Settings / simple pushed-detail chrome: Back · title · optional trailing.
struct StashyDetailChromeBar<Trailing: View>: View {
    let title: String
    /// Prefer for modal sheets: `safeAreaInset` + `NavigationView` can make env `dismiss` a no-op.
    var onBack: (() -> Void)? = nil
    @ViewBuilder var trailing: () -> Trailing
    @Environment(\.stashyDismiss) private var dismiss

    init(
        title: String,
        onBack: (() -> Void)? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() }
    ) {
        self.title = title
        self.onBack = onBack
        self.trailing = trailing
    }

    var body: some View {
        StashySectionChromeBar {
            // Same layout as `StashyDetailTopBar`: Back left, the page's name right-aligned.
            HStack(spacing: StashyExpandingDock.itemSpacing) {
                StashyChromeBackButton {
                    if let onBack {
                        onBack()
                    } else {
                        dismiss()
                    }
                }

                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.white.opacity(StashyExpandingDock.inactiveIconOpacity))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .trailing)

                trailing()
            }
            .frame(minHeight: StashyExpandingDock.activeHeight)
            .padding(.horizontal, StashyExpandingDock.edgePadding)
            .padding(.vertical, 8)
        }
    }
}

private struct StashySettingsDetailChromeModifier<Trailing: View>: ViewModifier {
    let title: String
    @ViewBuilder var trailing: () -> Trailing

    func body(content: Content) -> some View {
        content
            .hideSystemNavigationBarForCustomChrome()
            .enableSwipeBackWhenNavBarHidden()
            .stashyCustomChromeInset(spacing: DesignTokens.Chrome.contentTopGap) {
                StashyDetailChromeBar(title: title, trailing: trailing)
            }
    }
}

extension View {
    /// Hides the system navigation bar for custom chrome and restores edge swipe-to-pop.
    func enableSwipeBackWhenNavBarHidden() -> some View {
        background(SwipeBackGestureEnabler())
    }

    /// SwiftUI-side hide for custom top chrome (pair with `enableSwipeBackWhenNavBarHidden()`).
    func hideSystemNavigationBarForCustomChrome() -> some View {
        self
            .navigationTitle("")
            .navigationBarTitleDisplayMode(.inline)
            .navigationBarBackButtonHidden(true)
            #if os(iOS)
            .toolbar(.hidden, for: .navigationBar)
            .toolbarBackground(.hidden, for: .navigationBar)
            #elseif os(macOS)
            .modifier(MacHideSheetToolbar())
            #endif
    }

    /// Custom chrome inset: top on iPhone, bottom on iPad.
    func stashyCustomChromeInset<V: View>(
        spacing: CGFloat = 0,
        @ViewBuilder content: @escaping () -> V
    ) -> some View {
        safeAreaInset(edge: StashyChromePlacement.edge, spacing: spacing, content: content)
    }

    /// Catalog filter/sort modal: custom “Settings” chrome instead of the system nav bar.
    func catalogSettingsSheetChrome(
        hasSelectedPreset: Bool,
        selectedPresetName: String? = nil,
        onReset: @escaping () -> Void,
        onRequestSave: @escaping () -> Void,
        onRequestSaveAs: @escaping () -> Void,
        onRequestRename: @escaping () -> Void,
        onRequestDelete: @escaping () -> Void
    ) -> some View {
        modifier(
            CatalogSettingsSheetChromeModifier(
                hasSelectedPreset: hasSelectedPreset,
            selectedPresetName: selectedPresetName,
                onReset: onReset,
                onRequestSave: onRequestSave,
                onRequestSaveAs: onRequestSaveAs,
                onRequestRename: onRequestRename,
                onRequestDelete: onRequestDelete
            )
        )
    }

    /// Modal sheet chrome pinned to the top (Back · title · trailing). Prefer over system nav bars.
    func stashyModalSheetChrome(
        _ title: String,
        onBack: (() -> Void)? = nil
    ) -> some View {
        stashyModalSheetChrome(title, onBack: onBack) { EmptyView() }
    }

    /// Modal sheet chrome with trailing action (Save / Done / Apply / …).
    func stashyModalSheetChrome<Trailing: View>(
        _ title: String,
        onBack: (() -> Void)? = nil,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) -> some View {
        self
            .hideSystemNavigationBarForCustomChrome()
            .safeAreaInset(edge: .top, spacing: 16) {
                StashyDetailChromeBar(title: title, onBack: onBack, trailing: trailing)
            }
    }

    /// Pushed Settings detail: custom chrome (Back + title) instead of the system nav bar.
    func stashySettingsDetailChrome(
        _ title: String
    ) -> some View {
        modifier(StashySettingsDetailChromeModifier(title: title, trailing: { EmptyView() }))
    }

    /// Pushed Settings detail with trailing chrome accessory (status, loading, …).
    func stashySettingsDetailChrome<Trailing: View>(
        _ title: String,
        @ViewBuilder trailing: @escaping () -> Trailing
    ) -> some View {
        modifier(StashySettingsDetailChromeModifier(title: title, trailing: trailing))
    }

    /// Clears pushed detail screens when a catalogue / tools menu section changes.
    func popNavigationToRootOnChange(_ trigger: String) -> some View {
        background(NavigationPopToRootOnChange(trigger: trigger))
    }
}

// MARK: - Catalog FAB icons

/// Shared filter/sort control for floating catalog bars (`slider.horizontal.3` + active tint dot).
struct CatalogFilterFABButton: View {
    var isActive: Bool
    var accessibilityLabel: String = tr("settings")
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CatalogFilterGlyph(isActive: isActive)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel)
    }
}

/// Generic equally-weighted FAB icon slot (columns toggle, select mode, etc.).
struct CatalogFABIconButton: View {
    let systemImage: String
    var tint: Color = .primary
    var isActive: Bool = false
    var accessibilityLabel: String? = nil
    var accessibilityHint: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            CatalogSlotGlyph(systemImage: systemImage, tint: tint, isActive: isActive)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityLabel ?? systemImage)
        .accessibilityHint(accessibilityHint ?? "")
    }
}

/// Quick-filter menu icon used beside the sheet slider (Galleries / Images).
struct CatalogQuickFilterFABLabel: View {
    var isActive: Bool
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        Image(systemName: "line.3.horizontal.decrease")
            .font(.system(size: DesignTokens.Chrome.fabIconSize, weight: .semibold))
            .foregroundColor(isActive ? appearance.tintColor : .primary)
    }
}

// MARK: - Spinners

enum InlineSpinnerScale {
    case compact   // 0.6 — thumbnails / overlays
    case medium    // 0.85
    case standard  // 1.0
    case large     // 2.0 — wizards

    var value: CGFloat {
        switch self {
        case .compact: return 0.6
        case .medium: return 0.85
        case .standard: return 1.0
        case .large: return 2.0
        }
    }
}

struct InlineSpinner: View {
    var scale: InlineSpinnerScale = .standard
    var tint: Color? = nil
    var label: String? = nil

    var body: some View {
        Group {
            if let label, !label.isEmpty {
                ProgressView(label)
            } else {
                ProgressView()
            }
        }
        .scaleEffect(scale.value)
        .modifier(OptionalProgressTint(tint: tint))
    }
}

private struct OptionalProgressTint: ViewModifier {
    var tint: Color?
    func body(content: Content) -> some View {
        if let tint {
            content.tint(tint)
        } else {
            content
        }
    }
}

/// Compact pagination / “load more” footer.
struct PaginationLoadingFooter: View {
    var message: String? = nil

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.xs) {
            InlineSpinner(scale: .standard)
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, DesignTokens.Spacing.md)
    }
}

// MARK: - Circle chrome button (Dock-sized)

/// Icon-only capsule pill in the same style as the Rating / O-Counter pills (Feeds, image fullscreen).
struct ChromePillIconButton: View {
    let systemImage: String
    var enabled: Bool = true
    var accessibilityLabel: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                .foregroundColor(enabled ? StashyExpandingDock.hashtagForeground : .white.opacity(0.35))
                .modifier(StashyChromePillStyle(height: StashyExpandingDock.stackedButtonSize, width: StashyExpandingDock.stackedButtonSize, hashtagColors: true))
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(accessibilityLabel ?? systemImage)
    }
}

struct ChromeCircleButton: View {
    let systemImage: String
    var enabled: Bool = true
    var accessibilityLabel: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
                .foregroundColor(
                    enabled
                        ? .white.opacity(StashyExpandingDock.inactiveIconOpacity)
                        : .white.opacity(0.35)
                )
                .frame(width: StashyExpandingDock.circleSize, height: StashyExpandingDock.circleSize)
                .stashyGlass(shape: Circle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(accessibilityLabel ?? systemImage)
    }
}

// MARK: - Primary CTA

struct PrimaryFilledButtonStyle: ButtonStyle {
    @ObservedObject private var appearance = AppearanceManager.shared

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold)
            .frame(maxWidth: .infinity)
            .padding(.vertical, DesignTokens.Spacing.sm)
            .foregroundColor(Color.onAppTint)
            .background(appearance.tintColor.opacity(configuration.isPressed ? 0.85 : 1))
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.button, style: .continuous))
    }
}

// MARK: - Status placeholder (empty / connection error)

struct StatusPlaceholderView: View {
    @ObservedObject private var appearance = AppearanceManager.shared
    var icon: String
    var title: String
    var buttonText: String? = nil
    var isDark: Bool = false
    var fillsScreen: Bool = true
    var onAction: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: DesignTokens.Spacing.lg) {
            if fillsScreen { Spacer() }
            Image(systemName: icon)
                .font(.system(size: 64))
                .foregroundColor(appearance.tintColor)

            Text(title)
                .font(.title3)
                .fontWeight(.bold)
                .foregroundColor(isDark ? .white : .primary)
                .multilineTextAlignment(.center)

            if let buttonText, let onAction {
                Button(action: onAction) {
                    Text(buttonText)
                        .fontWeight(.semibold)
                }
                .buttonStyle(.borderedProminent)
                .tint(appearance.tintColor)
            }
            if fillsScreen { Spacer() }
        }
        .frame(maxWidth: .infinity, maxHeight: fillsScreen ? .infinity : nil)
        .padding(.top, fillsScreen ? 0 : DesignTokens.Spacing.xl)
        .background(fillsScreen ? Color.appBackground : Color.clear)
    }
}

/// Inline empty state for detail tabs (no full-screen background).
struct InlineEmptyStateView: View {
    var icon: String
    var title: String

    var body: some View {
        StatusPlaceholderView(
            icon: icon,
            title: title,
            buttonText: nil,
            fillsScreen: false,
            onAction: nil
        )
    }
}

// MARK: - Keyboard dismissal

extension View {
    /// Kept for the existing call sites. The Done bar is now provided app-wide by
    /// `KeyboardDoneAccessory` (UIKit input accessory on every text field / text view):
    /// SwiftUI's `.toolbar(placement: .keyboard)` showed up only some of the time — inside
    /// sheets, lists and with several fields on one screen it regularly went missing.
    func numericKeyboardDoneBar() -> some View {
        self
    }

    /// While `active` and this view is on screen, text fields started in it get no app-wide
    /// Done bar (`KeyboardDoneAccessory`): for short screens where its 44 pt would cover content
    /// (Add Marker in landscape). The fields need their own Return / Done key then.
    func suppressesKeyboardDoneBar(_ active: Bool) -> some View {
        modifier(KeyboardDoneBarSuppression(active: active))
    }

    /// Closes the keyboard when the user taps anywhere in this subtree. Uses a *simultaneous*
    /// gesture so buttons and rows underneath keep working.
    func dismissesKeyboardOnTap() -> some View {
        simultaneousGesture(
            TapGesture().onEnded {
                UIApplication.shared.sendAction(
                    #selector(UIResponder.resignFirstResponder),
                    to: nil,
                    from: nil,
                    for: nil
                )
            }
        )
    }
}

#endif


#if !os(tvOS)
/// Small caps category heading — the look of Settings' `stashyScrollingSectionHeader`, for
/// screens that are not a `List`. Sits above a card, flush with its leading edge, 8 pt above it.
struct StashySectionHeading: View {
    let title: String

    var body: some View {
        Text(title)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .textCase(.uppercase)
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// The one search field every Tools screen uses — built after Tools › Filters: magnifier,
/// field, clear button, on the secondary background with the card radius.
struct ToolsSearchField: View {
    let prompt: String
    @Binding var text: String

    var body: some View {
        HStack(spacing: DesignTokens.Spacing.xs) {
            Image(systemName: "magnifyingglass")
                .foregroundColor(.secondary)
            TextField(prompt, text: $text)
                .textInputAutocapitalization(.never)
                .disableAutocorrection(true)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(tr("action_clear_search"))
            }
        }
        .padding(.horizontal, DesignTokens.Spacing.sm)
        .padding(.vertical, DesignTokens.Spacing.xs + 2)
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
    }
}

/// Round tinted "+" next to a Tools search field, as in Tools › Filters.
struct ToolsAddButtonLabel: View {
    @ObservedObject private var appearance = AppearanceManager.shared

    var body: some View {
        Image(systemName: "plus")
            .font(.system(size: StashyExpandingDock.iconSize, weight: .semibold))
            .foregroundColor(Color.onAppTint)
            .frame(width: StashyExpandingDock.circleSize, height: StashyExpandingDock.circleSize)
            .background(appearance.tintColor)
            .clipShape(Circle())
    }
}
// MARK: - O-Counter long-press menu

extension View {
    /// Long-press menu on an O-Counter pill: remove the last O, or reset all of them (confirmed).
    /// A plain tap keeps incrementing — this only adds the way back.
    func oCounterRemovalMenu(count: Int, onRemoveOne: @escaping () -> Void, onReset: @escaping () -> Void) -> some View {
        modifier(OCounterRemovalMenu(count: count, onRemoveOne: onRemoveOne, onReset: onReset))
    }
}

private struct OCounterRemovalMenu: ViewModifier {
    let count: Int
    let onRemoveOne: () -> Void
    let onReset: () -> Void

    @State private var confirmingReset = false

    func body(content: Content) -> some View {
        content
            .contextMenu {
                if count > 0 {
                    Button {
                        HapticManager.light()
                        onRemoveOne()
                    } label: {
                        Label(tr("action_remove_one_o"), systemImage: "minus.circle")
                    }
                    if count > 1 {
                        Button(role: .destructive) {
                            confirmingReset = true
                        } label: {
                            Label(tr("action_reset_o_count_arg", count), systemImage: "arrow.counterclockwise")
                        }
                    }
                } else {
                    Text(tr("empty_o_recorded"))
                }
            }
            // Centered warning alert, not an action sheet: this deletes history on the server.
            .alert(tr("confirm_reset_o_count"), isPresented: $confirmingReset) {
                Button(tr("action_remove_all_arg", count), role: .destructive) {
                    HapticManager.light()
                    onReset()
                }
                Button(tr("action_cancel"), role: .cancel) {}
            } message: {
                Text(tr("hint_all_arg_recorded_o_entries", count))
            }
    }
}
// MARK: - App-wide keyboard Done bar

/// Holds one `KeyboardDoneAccessory.suppressionCount` while active and on screen.
private struct KeyboardDoneBarSuppression: ViewModifier {
    let active: Bool
    @State private var holds = false

    func body(content: Content) -> some View {
        content
            .onAppear { update(active) }
            .onChange(of: active) { _, newValue in update(newValue) }
            .onDisappear { update(false) }
    }

    private func update(_ wanted: Bool) {
        guard wanted != holds else { return }
        holds = wanted
        KeyboardDoneAccessory.shared.suppressionCount += wanted ? 1 : -1
    }
}

/// Puts a "Done" bar above the keyboard for every `UITextField` / `UITextView` the moment it
/// starts editing (SwiftUI `TextField`, `SecureField`, `TextEditor` are backed by these).
/// Search fields are left alone — they have their own Search key and native look.
/// Installed once at launch from `AppDelegate`.
#if os(macOS)
/// No on-screen keyboard on macOS — nothing to decorate.
@MainActor
final class KeyboardDoneAccessory: NSObject {
    static let shared = KeyboardDoneAccessory()
    var suppressionCount = 0
    func install() {}
}
#else
@MainActor
final class KeyboardDoneAccessory: NSObject {
    static let shared = KeyboardDoneAccessory()
    private var installed = false
    /// > 0 while a screen that can't spare the bar's 44 pt is shown (`suppressesKeyboardDoneBar`).
    /// Its fields then rely on their own Return / Done key.
    var suppressionCount = 0

    func install() {
        guard !installed else { return }
        installed = true
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(didBeginEditing(_:)),
                           name: UITextField.textDidBeginEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(didBeginEditing(_:)),
                           name: UITextView.textDidBeginEditingNotification, object: nil)
    }

    @objc private func didBeginEditing(_ note: Notification) {
        if suppressionCount > 0 {
            // A field that got the bar earlier (before a rotation made the screen short)
            // loses it again.
            if let field = note.object as? UITextField, field.inputAccessoryView?.tag == Self.barTag {
                field.inputAccessoryView = nil
                field.reloadInputViews()
            } else if let textView = note.object as? UITextView, textView.inputAccessoryView?.tag == Self.barTag {
                textView.inputAccessoryView = nil
                textView.reloadInputViews()
            }
            return
        }
        if let field = note.object as? UITextField {
            guard !(field is UISearchTextField), needsBar(field.inputAccessoryView) else { return }
            field.inputAccessoryView = makeBar()
            field.reloadInputViews()
        } else if let textView = note.object as? UITextView {
            guard textView.isEditable, needsBar(textView.inputAccessoryView) else { return }
            textView.inputAccessoryView = makeBar()
            textView.reloadInputViews()
        }
    }

    /// SwiftUI gives every text field an accessory host of its own (`InputAccessoryGenerator`,
    /// zero height unless a `.keyboard` toolbar fills it) — so "is nil" never matched. Replace
    /// that empty host; leave our own bar and any real accessory with content alone.
    private func needsBar(_ current: UIView?) -> Bool {
        guard let current else { return true }
        if current.tag == Self.barTag { return false }
        return current.bounds.height < 1 && current.subviews.allSatisfy { $0.bounds.height < 1 }
    }

    private static let barTag = 0x6B6264 // "kbd"

    /// One bar per field: an input accessory can only live in one view hierarchy at a time.
    private func makeBar() -> UIToolbar {
        let bar = UIToolbar(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
        let done = UIBarButtonItem(title: tr("action_done"), style: .done, target: self, action: #selector(done))
        bar.items = [UIBarButtonItem(systemItem: .flexibleSpace), done]
        bar.tag = Self.barTag
        bar.sizeToFit()
        return bar
    }

    @objc private func done() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}
#endif

// MARK: - Detail hero card

/// One label/value cell of a `DetailHeroCard` info grid.
struct DetailHeroItem: Identifiable {
    let label: String
    let value: String
    var id: String { label }
}

/// Header card shared by the opened gallery, tag, studio, performer and group detail screens.
///
/// Profile-header layout: a compact band on top shows the image as a blurred backdrop
/// (dashboard hero technique, scaled, but a lighter 18pt blur) and is only as tall as the
/// circle's upper half plus a little top padding (`bandHeight`). A sharp circular avatar of
/// the image (tinted ring, as in the Feeds overlay) straddles the edge between band and
/// solid section exactly half/half, leading-aligned with the content padding; the name sits
/// to the right of its lower half (vertically centred on it when it fits on one line).
/// Below the title row the solid section holds the uppercase label/value grid in normal
/// text colours, then `footer` and the description (two lines). The expand chevron is a
/// pill in the title row, trailing the accessory (Feeds pill) and sized like it; it only
/// shows when there is more to show. Without an image the structure stays: the band is a
/// muted tint fill and the circle shows `placeholderSystemImage`.
///
/// `backdrop` fills the band (blurred by the card), `avatar` fills the circle (clipped by
/// the card). `onHeroTap` (e.g. fullscreen) makes band and circle a button when there is
/// an image. `accessory` sits next to the name (`onImage` is always `false` there).
struct DetailHeroCard<Backdrop: View, Avatar: View, Accessory: View, Footer: View>: View {
    let title: String
    let items: [DetailHeroItem]
    let description: String?
    let showsHero: Bool
    var heroAccessibilityLabel: String = tr("action_open_image")
    var onHeroTap: (() -> Void)? = nil
    @Binding var isExpanded: Bool
    /// Collapsed cell count; the rest appears when expanded.
    var collapsedItemLimit: Int = 4
    /// SF Symbol for the circle when there is no image.
    var placeholderSystemImage: String? = nil
    /// Replaces the single avatar circle (and `onHeroTap` on it), e.g. two overlapping
    /// `DetailHeroAvatarCircle`s. Laid out like the circle: centred on the band edge.
    var leadingAvatars: AnyView? = nil
    /// The footer holds more when expanded (e.g. links), so the chevron shows without a description.
    var footerExpandable: Bool = false
    @ViewBuilder var backdrop: () -> Backdrop
    @ViewBuilder var avatar: () -> Avatar
    @ViewBuilder var accessory: (_ onImage: Bool) -> Accessory
    @ViewBuilder var footer: () -> Footer

    @ObservedObject private var appearanceManager = AppearanceManager.shared

    private static var avatarSize: CGFloat { DetailHeroAvatarCircle<EmptyView>.size }
    /// Circle's upper half plus a little padding above it.
    private static var bandHeight: CGFloat { avatarSize / 2 + 14 }
    private static var contentPadding: CGFloat { 16 }

    private var trimmedDescription: String {
        (description ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var hasExpandableContent: Bool {
        !trimmedDescription.isEmpty || items.count > collapsedItemLimit || footerExpandable
    }

    /// Tap target only when there is an image to open.
    private var heroTap: (() -> Void)? {
        showsHero ? onHeroTap : nil
    }

    var body: some View {
        let desc = trimmedDescription
        VStack(alignment: .leading, spacing: 0) {
            heroButton(band)
            // Later sibling draws above the band, so the circle's upper half overlaps it.
            titleRow

            infoGrid
                .padding(.horizontal, Self.contentPadding)
                .padding(.bottom, 10)

            footer()

            if !desc.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Divider()
                    Text(desc)
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .lineLimit(isExpanded ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, Self.contentPadding)
                .padding(.bottom, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
        .overlay(
            RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card)
                .stroke(Color.primary.opacity(0.1), lineWidth: 0.5)
        )
        .cardShadow()
    }

    // MARK: Band

    /// Blurred backdrop (or the muted tint fill without an image); holds nothing but the
    /// circle's upper half plus a little padding above it.
    private var band: some View {
        Color.clear
            .frame(maxWidth: .infinity)
            .frame(height: Self.bandHeight)
            .background { bandBackground }
            .clipped()
            .contentShape(Rectangle())
    }

    @ViewBuilder
    private var bandBackground: some View {
        if showsHero {
            Color.black
                .overlay {
                    backdrop()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .scaleEffect(1.3)
                        .blur(radius: 18, opaque: true)
                        .accessibilityHidden(true)
                }
                .overlay(
                    LinearGradient(
                        colors: [.black.opacity(0.3), .black.opacity(0.5)],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
                .clipped()
        } else {
            appearanceManager.tintColor.opacity(0.15)
        }
    }

    /// Circle (lower half) + name + accessory. The circle's negative top padding pulls its
    /// upper half onto the band, so its centre sits exactly on the edge.
    private var titleRow: some View {
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let leadingAvatars {
                    leadingAvatars
                } else {
                    heroButton(avatarCircle)
                }
            }
            .padding(.top, -Self.avatarSize / 2)
            // One-line title: centred against the circle's lower half (band edge → circle
            // bottom). Longer titles fall back to the wrapping, top-aligned layout.
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    titleText
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    trailingPills
                }
                .frame(minHeight: Self.avatarSize / 2, alignment: .center)

                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    titleText
                        .lineLimit(isExpanded ? 4 : 2)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    trailingPills
                }
                .padding(.top, 6)
            }
        }
        .padding(.horizontal, Self.contentPadding)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Accessory (Feeds pill) followed by the expand chevron pill, at their natural size so a
    /// wrapping title never squeezes them.
    private var trailingPills: some View {
        HStack(spacing: 6) {
            accessory(false)
            if hasExpandableContent {
                Button {
                    withAnimation(.spring()) {
                        isExpanded.toggle()
                    }
                } label: {
                    Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .detailHeroPill(onImage: false)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isExpanded ? tr("action_show_less") : tr("action_show_more"))
            }
        }
        .fixedSize()
    }

    private var titleText: some View {
        Text(title)
            .font(.title2)
            .fontWeight(.bold)
            .foregroundColor(.primary)
    }

    @ViewBuilder
    private func heroButton<Content: View>(_ content: Content) -> some View {
        if let heroTap {
            Button {
                HapticManager.light()
                heroTap()
            } label: {
                content
            }
            .buttonStyle(.plain)
            .accessibilityLabel(heroAccessibilityLabel)
        } else {
            content
        }
    }

    /// Sharp copy of the image (or the type placeholder) in a circle with the Feeds
    /// overlay's tinted ring; opaque so the band never shows through.
    private var avatarCircle: some View {
        DetailHeroAvatarCircle(
            showsImage: showsHero,
            placeholderSystemImage: placeholderSystemImage,
            content: avatar
        )
    }

    // MARK: Info

    /// Uppercase label/value grid in the studio-header type scale (8pt labels, 11pt values),
    /// normal text colours in the solid section below the title row.
    @ViewBuilder
    private var infoGrid: some View {
        let visible = isExpanded ? items : Array(items.prefix(collapsedItemLimit))
        if !visible.isEmpty {
            LazyVGrid(
                columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: min(max(visible.count, 2), 4)),
                alignment: .leading,
                spacing: 8
            ) {
                ForEach(visible) { item in
                    VStack(alignment: .leading, spacing: 1) {
                        Text(item.label)
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .textCase(.uppercase)
                        Text(item.value)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundColor(.primary)
                            .lineLimit(1)
                    }
                }
            }
        }
    }
}

/// The `DetailHeroCard` avatar: a sharp image (or the type placeholder) in a circle with the
/// Feeds overlay's tinted ring; opaque so the band never shows through.
struct DetailHeroAvatarCircle<Content: View>: View {
    static var size: CGFloat { 76 }

    let showsImage: Bool
    var placeholderSystemImage: String? = nil
    @ViewBuilder var content: () -> Content

    @ObservedObject private var appearanceManager = AppearanceManager.shared

    var body: some View {
        ZStack {
            Circle().fill(Color.secondaryAppBackground)
            if showsImage {
                Circle().fill(Color.black.opacity(0.3))
                content()
                    .frame(width: Self.size, height: Self.size)
            } else {
                Circle().fill(appearanceManager.tintColor.opacity(0.15))
                Image(systemName: placeholderSystemImage ?? "photo")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundColor(Color.pillAccent)
                    .accessibilityHidden(true)
            }
        }
        .frame(width: Self.size, height: Self.size)
        .clipShape(Circle())
        .overlay(Circle().stroke(appearanceManager.tintColor, lineWidth: 2))
        .shadow(color: .black.opacity(0.3), radius: 6, y: 2)
    }
}

extension DetailHeroCard where Backdrop == Avatar, Accessory == EmptyView, Footer == EmptyView {
    /// Same image as blurred backdrop and in the circle (centre-cropped by the caller).
    init(
        title: String,
        items: [DetailHeroItem],
        description: String?,
        showsHero: Bool,
        heroAccessibilityLabel: String = tr("action_open_image"),
        onHeroTap: (() -> Void)? = nil,
        isExpanded: Binding<Bool>,
        placeholderSystemImage: String? = nil,
        @ViewBuilder hero: @escaping () -> Avatar
    ) {
        self.init(
            title: title, items: items, description: description, showsHero: showsHero,
            heroAccessibilityLabel: heroAccessibilityLabel, onHeroTap: onHeroTap,
            isExpanded: isExpanded, placeholderSystemImage: placeholderSystemImage,
            backdrop: hero, avatar: hero,
            accessory: { _ in EmptyView() }, footer: { EmptyView() }
        )
    }
}

/// "Feeds" pill for detail hero cards: tinted on the solid card, dark glass on an image.
struct DetailHeroFeedsButton: View {
    let onImage: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                Image(systemName: AppTab.reels.icon)
                    .font(.system(size: 12, weight: .bold))
                Text(tr("feeds"))
                    .font(.system(size: 11, weight: .bold))
            }
            .detailHeroPill(onImage: onImage)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(tr("action_open_in_feeds"))
    }
}

/// Shared pill chrome for the detail hero title row (Feeds pill, expand chevron): same
/// height, padding, capsule and fill so the two read as one set.
private struct DetailHeroPillModifier: ViewModifier {
    let onImage: Bool
    @ObservedObject private var appearanceManager = AppearanceManager.shared

    func body(content: Content) -> some View {
        content
            .foregroundColor(onImage ? .white : Color.pillAccent)
            .padding(.horizontal, 10)
            .frame(height: 24)
            .background(onImage ? Color.black.opacity(0.45) : appearanceManager.tintColor.opacity(0.15))
            .clipShape(Capsule())
            .contentShape(Capsule())
    }
}

extension View {
    func detailHeroPill(onImage: Bool) -> some View {
        modifier(DetailHeroPillModifier(onImage: onImage))
    }
}

/// Minimal fullscreen viewer for a single hero image (pinch to zoom, tap or X to close).
/// A header image to show full screen (performer portrait, group cover).
struct HeroImageFullscreenItem: Identifiable {
    let id = UUID()
    let url: URL

    /// Opens the full-size image: the header loads a resized copy (`width` / `height` /
    /// `size` query items), the viewer drops them so zooming shows the original.
    init(url: URL) {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            self.url = url
            return
        }
        let resize: Set<String> = ["width", "height", "size"]
        let kept = (components.queryItems ?? []).filter { !resize.contains($0.name) }
        components.queryItems = kept.isEmpty ? nil : kept
        self.url = components.url ?? url
    }
}

/// `DetailHeroFullscreenViewer` for a remote image.
struct RemoteHeroImageFullscreen: View {
    let url: URL

    var body: some View {
        DetailHeroFullscreenViewer {
            CustomAsyncImage(url: url) { loader in
                if let image = loader.image {
                    image.resizable().scaledToFit()
                } else if loader.isLoading {
                    InlineSpinner(tint: .white)
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: 48, weight: .bold))
                        .foregroundColor(.white.opacity(0.6))
                }
            }
        }
    }
}

struct DetailHeroFullscreenViewer<Content: View>: View {
    @ViewBuilder var content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @State private var isZoomed = false
    /// Swipe to close: the image follows the finger and the black fades; far or fast enough
    /// closes. Off while zoomed, where a drag pans the image.
    @State private var dragOffset: CGSize = .zero

    private var dragProgress: CGFloat {
        min(1, hypot(dragOffset.width, dragOffset.height) / 300)
    }

    var body: some View {
        ZStack(alignment: .topTrailing) {
            Color.black
                .opacity(1 - dragProgress * 0.7)
                .ignoresSafeArea()
            ZoomableScrollView(isZoomed: $isZoomed, onTap: { _ in dismiss() }) {
                content()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .ignoresSafeArea()
            .offset(dragOffset)
            .scaleEffect(1 - dragProgress * 0.15)
            .simultaneousGesture(
                DragGesture(minimumDistance: 12)
                    .onChanged { value in
                        guard !isZoomed else { return }
                        dragOffset = value.translation
                    }
                    .onEnded { value in
                        guard !isZoomed else { return }
                        let distance = hypot(value.translation.width, value.translation.height)
                        let predicted = hypot(value.predictedEndTranslation.width, value.predictedEndTranslation.height)
                        if distance > 120 || predicted > 400 {
                            dismiss()
                        } else {
                            withAnimation(.spring(duration: 0.3)) { dragOffset = .zero }
                        }
                    }
            )

            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.black.opacity(0.5))
                    .clipShape(Circle())
            }
            .buttonStyle(.plain)
            .padding(16)
            .accessibilityLabel(tr("action_close"))
        }
    }
}

#endif
