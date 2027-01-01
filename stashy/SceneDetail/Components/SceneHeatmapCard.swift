
#if !os(tvOS)
import SwiftUI

/// Where the scene is playing. `@Observable`, so only the view that reads `seconds` redraws on
/// each tick, not the page that owns it.
@Observable
final class ScenePlayhead {
    var seconds: Double = 0
}

struct SceneHeatmapCard: View {
    let heatmapURL: URL?
    let funscriptURL: URL?
    let durationSeconds: Double
    let position: ScenePlayhead
    private var currentTimeSeconds: Double { position.seconds }
    /// Called repeatedly (throttled) while dragging so the video can follow.
    let onSeek: (Double) -> Void
    /// Optional finalizer called once when the drag ends. If nil, `onSeek` is
    /// used for the final commit as well.
    var onSeekCommit: ((Double) -> Void)? = nil
    /// Called on drag start (true) and drag end (false) so the host can
    /// suppress side-effects while the user is actively scrubbing.
    var onScrubStateChange: ((Bool) -> Void)? = nil
    @ObservedObject var appearanceManager = AppearanceManager.shared
    @ObservedObject var handyManager = HandyManager.shared
    @ObservedObject var buttplugManager = ButtplugManager.shared
    @ObservedObject var loveSpouseManager = LoveSpouseManager.shared

    private let cardHeight: CGFloat = 140
    private let heatmapHeight: CGFloat = 80

    // Scrub state — local, so the playhead tracks the finger at 60fps
    // without forcing a real `seek` (and HLS transcode) per pixel.
    @State private var isDragging: Bool = false
    @State private var draftProgress: CGFloat = 0
    @State private var lastSeekSent: CFAbsoluteTime = 0
    private let seekThrottleInterval: CFAbsoluteTime = 0.15 // 150ms
    
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(tr("interactive"))
                        .font(.title3)
                        .fontWeight(.semibold)
                }
                
                Spacer()
                
                if let funscriptURL = funscriptURL {
                    HStack(spacing: 8) {
                        // The Handy Button
                        if handyManager.isEnabled {
                            Button {
                                if handyManager.isSyncing {
                                    handyManager.stop()
                                } else {
                                    handyManager.setupScene(funscriptURL: funscriptURL, at: currentTimeSeconds)
                                }
                                HapticManager.medium()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: handyManager.isSyncing ? "hand.tap.fill" : "hand.tap")
                                    Text(handyManager.isSyncing ? tr("ready") : "TheHandy")
                                }
                                .font(.caption)
                                .fontWeight(.bold)
                                .foregroundColor(handyManager.isSyncing ? .white : Color.pillAccent)
                                .padding(.horizontal, 8)
                                .frame(minWidth: 92, minHeight: 28)
                                .background(handyManager.isSyncing ? Color.green : appearanceManager.tintColor.opacity(0.1))
                                .clipShape(Capsule())
                            }
                        }
                        
                        // Intiface Button
                        if buttplugManager.isEnabled {
                            Button {
                                if buttplugManager.isSyncing {
                                    buttplugManager.stop()
                                } else {
                                    buttplugManager.setupScene(funscriptURL: funscriptURL, at: currentTimeSeconds)
                                }
                                HapticManager.medium()
                            } label: {
                                HStack(spacing: 4) {
                                    Image(systemName: buttplugManager.isSyncing ? "cable.connector.fill" : "cable.connector")
                                    Text(buttplugManager.isSyncing ? tr("ready") : tr("intiface"))
                                }
                                .font(.caption)
                                .fontWeight(.bold)
                                .foregroundColor(buttplugManager.isSyncing ? .white : Color.pillAccent)
                                .padding(.horizontal, 8)
                                .frame(minWidth: 92, minHeight: 28)
                                .background(buttplugManager.isSyncing ? Color.green : appearanceManager.tintColor.opacity(0.1))
                                .clipShape(Capsule())
                            }
                        }
                        
                        // Love Spouse Button
                        if loveSpouseManager.isEnabled {
                            Button {
                                if loveSpouseManager.isSyncing {
                                    loveSpouseManager.stop()
                                } else {
                                    loveSpouseManager.setupScene(funscriptURL: funscriptURL, at: currentTimeSeconds)
                                }
                                HapticManager.medium()
                            } label: {
                                let isSyncing = loveSpouseManager.isSyncing
                                HStack(spacing: 4) {
                                    Image(systemName: isSyncing ? "antenna.radiowaves.left.and.right.circle.fill" : "antenna.radiowaves.left.and.right")
                                    Text(isSyncing ? tr("action_sync_on") : tr("love_spouse"))
                                }
                                .font(.caption)
                                .fontWeight(.bold)
                                .foregroundColor(isSyncing ? .white : Color.pillAccent)
                                .padding(.horizontal, 8)
                                .frame(minWidth: 92, minHeight: 28)
                                .background(isSyncing ? Color.green : appearanceManager.tintColor.opacity(0.1))
                                .clipShape(Capsule())
                            }
                        }
                    }
                } else {
                    Image(systemName: "waveform.path")
                        .foregroundStyle(Color.pillAccent)
                        .font(.subheadline)
                }
            }
            .padding(.horizontal, 12)
            .padding(.top, 8)
            .padding(.bottom, 0)

            GeometryReader { proxy in
                let width = proxy.size.width
                
                ZStack(alignment: .leading) {
                    // Background Track
                    Rectangle()
                        .fill(Color(UIColor.systemGray6))
                        .frame(height: heatmapHeight)
                    
                    // 1. Time Markers (Grid lines) - Background layer
                    timeMarkers(width: width)
                    
                    // 2. Base Heatmap (Inactive part)
                    heatmapLayer(width: width)
                        .opacity(0.15)
                    
                    // 3. Highlighted Heatmap (Active part)
                    heatmapLayer(width: width)
                        .mask(
                            HStack(spacing: 0) {
                                Rectangle()
                                    .frame(width: width * progress)
                                Spacer(minLength: 0)
                            }
                        )
                    
                    // 4. Playhead
                    playhead
                        .offset(x: width * progress)
                }
                .frame(width: width, height: heatmapHeight)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let fraction = min(max(value.location.x / width, 0), 1)
                            draftProgress = fraction
                            if !isDragging {
                                isDragging = true
                                // New drag session: allow an immediate first seek even
                                // when the previous drag ended moments ago.
                                lastSeekSent = 0
                                onScrubStateChange?(true)
                            }
                            // Throttle real seeks: playhead follows the finger
                            // locally, but we only ping the player every
                            // `seekThrottleInterval` seconds.
                            let now = CFAbsoluteTimeGetCurrent()
                            if now - lastSeekSent >= seekThrottleInterval {
                                lastSeekSent = now
                                onSeek(durationSeconds * Double(fraction))
                            }
                        }
                        .onEnded { value in
                            let fraction = min(max(value.location.x / width, 0), 1)
                            draftProgress = fraction
                            let finalSeconds = durationSeconds * Double(fraction)
                            isDragging = false
                            if let commit = onSeekCommit {
                                commit(finalSeconds)
                            } else {
                                onSeek(finalSeconds)
                            }
                            // Keep host in "scrubbing" mode until final commit finished.
                            onScrubStateChange?(false)
                        }
                )
            }
            .frame(height: heatmapHeight + 30) // Extra space for labels at bottom
            .padding(.horizontal, 12)
            .padding(.bottom, 8)
        }
        .background(Color.secondaryAppBackground)
        .clipShape(RoundedRectangle(cornerRadius: DesignTokens.CornerRadius.card))
        .cardShadow()
    }

    private var progress: CGFloat {
        if isDragging { return draftProgress }
        return PlaybackFraction.cgFloat(currentTimeSeconds, in: durationSeconds)
    }

    @ViewBuilder
    private func heatmapLayer(width: CGFloat) -> some View {
        if let url = heatmapURL {
            CustomAsyncImage(url: url) { loader in
                if let image = loader.image {
                    image
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                        .frame(width: width, height: heatmapHeight)
                        .clipped()
                } else {
                    Color.clear
                }
            }
        } else {
            // Placeholder when no heatmap is available
            ZStack {
                Rectangle().fill(Color.gray.opacity(0.1))
                Text(tr("empty_heatmap"))
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            .frame(width: width, height: heatmapHeight)
        }
    }

    @ViewBuilder
    private func timeMarkers(width: CGFloat) -> some View {
        // Show start, end and 3 intermediate points
        let positions: [Double] = [0.0, 0.25, 0.5, 0.75, 1.0]
        
        ZStack(alignment: .leading) {
            ForEach(positions, id: \.self) { pos in
                let x = width * CGFloat(pos)
                let time = durationSeconds * pos
                
                VStack(alignment: .leading, spacing: 12) {
                    Rectangle()
                        .fill(Color.gray.opacity(0.2))
                        .frame(width: 1, height: heatmapHeight)
                    
                    Text(formatTime(time))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.primary.opacity(0.8))
                        // Align text so it doesn't go off screen
                        .fixedSize()
                        .offset(x: pos == 1.0 ? -25 : (pos == 0 ? 0 : -10))
                }
                .offset(x: x)
            }
        }
    }

    private var playhead: some View {
        ZStack {
            // Main line
            Rectangle()
                .fill(appearanceManager.tintColor)
                .frame(width: 2, height: heatmapHeight + 4)
            
            // Indicator knob
            Circle()
                .fill(appearanceManager.tintColor)
                .frame(width: 10, height: 10)
                .offset(y: -(heatmapHeight/2 + 2))
                .shadow(color: appearanceManager.tintColor.opacity(0.4), radius: 3)
        }
    }

    private func formatTime(_ seconds: Double) -> String {
        let seconds = max(seconds, 0)
        let h = Int(seconds) / 3600
        let m = (Int(seconds) % 3600) / 60
        let s = Int(seconds) % 60
        
        if h > 0 {
            return String(format: "%d:%02d:%02d", h, m, s)
        } else {
            return String(format: "%d:%02d", m, s)
        }
    }
}
#endif
