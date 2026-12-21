import SwiftUI

@MainActor
final class NotchModel: ObservableObject {
    @Published var notchSize = CGSize(width: 200, height: 32)
    @Published var isExpanded = false
    /// Short "live activity" that opens the notch by itself for a few seconds.
    @Published var peek: Peek?
    /// Expanded page: 0 = live items (or main page when nothing is live), 1 = more.
    @Published var page = 0
    @Published private(set) var pageCount = 1
    @Published var isReplying = false
    @Published var isDropTargeted = false
    var onKeyInputChanged: ((Bool) -> Void)?
    var onFilesDropped: (([URL]) -> Void)?

    func setDragTargeted(_ targeted: Bool) {
        guard UserDefaults.standard.bool(forKey: SettingsKey.showFileShelf) else { return }
        isDropTargeted = targeted
        if targeted && !isExpanded {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                isExpanded = true
            }
        }
    }

    func dropFiles(_ urls: [URL]) {
        guard UserDefaults.standard.bool(forKey: SettingsKey.showFileShelf) else { return }
        onFilesDropped?(urls)
    }

    func setHasLiveActivity(_ hasLive: Bool) {
        let newCount = hasLive ? 2 : 1
        guard newCount != pageCount else { return }
        pageCount = newCount
        if page >= newCount {
            page = max(0, newCount - 1)
        }
    }

    /// Called by the hosting view on a two-finger horizontal swipe (+1 next, -1 previous).
    func swipe(_ direction: Int) {
        guard isExpanded, pageCount > 1 else { return }
        let target = min(max(page + direction, 0), pageCount - 1)
        guard target != page else { return }
        withAnimation(.spring(response: 0.35, dampingFraction: 0.85)) { page = target }
    }
}

enum Peek {
    case charging
    case timerDone
    case volume
    case brightness
    case bluetooth
    case cpuSpike
}

struct NotchView: View {
    @ObservedObject var model: NotchModel
    @StateObject private var battery = BatteryManager()
    @StateObject private var calendar = CalendarManager()
    @StateObject private var timer = TimerManager()
    @StateObject private var music = NowPlayingManager()
    @StateObject private var shelf = ShelfManager()
    @StateObject private var camera = CameraMirrorManager()
    @StateObject private var mic = MicManager()
    @StateObject private var bluetooth = BluetoothManager()
    @StateObject private var stats = SystemStatsManager()
    #if !APP_STORE
    @ObservedObject private var notifications = NotificationMonitor.shared
    #endif
    @ObservedObject private var volume = VolumeManager.shared
    #if !APP_STORE
    @ObservedObject private var brightness = BrightnessManager.shared
    #endif
    @State private var peekTask: Task<Void, Never>?
    @AppStorage(SettingsKey.showMusic) private var showMusic = true
    @AppStorage(SettingsKey.showTimer) private var showTimer = true
    @AppStorage(SettingsKey.showFileShelf) private var showFileShelf = true

    private var hasLiveActivity: Bool {
        let hasNotifs: Bool = {
            #if !APP_STORE
            !notifications.items.isEmpty
            #else
            false
            #endif
        }()
        return (showMusic && music.track != nil) || (showTimer && timer.isRunning) || hasNotifs
    }

    private var isOnPower: Bool {
        battery.isCharging || battery.isPluggedIn
    }

    private var collapsedSideWidth: CGFloat {
        (isOnPower && UserDefaults.standard.bool(forKey: SettingsKey.showBatteryPercent)) ? 60 : 40
    }

    private var showPeek: Bool { model.peek != nil && !model.isExpanded }

    private var size: CGSize {
        if model.isExpanded { return NotchController.expandedSize }
        if showPeek {
            return CGSize(width: model.notchSize.width + 160, height: model.notchSize.height + 6)
        }
        return CGSize(width: model.notchSize.width + collapsedSideWidth * 2, height: model.notchSize.height)
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                notchBackground
                notchContent
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onHover { hovering in
                if !hovering && (model.isReplying || model.isDropTargeted) { return }
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                    model.isExpanded = hovering
                }
                if !hovering {
                    model.page = 0
                    model.onKeyInputChanged?(false)
                    camera.stop()
                }
            }
            Spacer(minLength: 0)
        }
        .frame(width: NotchController.expandedSize.width,
               height: NotchController.expandedSize.height, alignment: .top)
        .onChange(of: battery.isPluggedIn) { _, pluggedIn in
            if pluggedIn, UserDefaults.standard.bool(forKey: SettingsKey.chargingAnimation) {
                show(.charging, for: 3)
            }
        }
        .onChange(of: timer.finishCount) { _, _ in
            show(.timerDone, for: 5)
        }
        .onChange(of: volume.changeCount) { _, _ in
            show(.volume, for: 1.5)
        }
        #if !APP_STORE
        .onChange(of: brightness.changeCount) { _, _ in
            show(.brightness, for: 1.5)
        }
        #endif
        .onChange(of: bluetooth.connectCount) { _, _ in
            if UserDefaults.standard.bool(forKey: SettingsKey.bluetoothPeek) {
                show(.bluetooth, for: 3)
            }
        }
        .onChange(of: stats.spikeCount) { _, _ in
            if UserDefaults.standard.bool(forKey: SettingsKey.cpuSpikeAlert) {
                show(.cpuSpike, for: 4)
            }
        }
        .onAppear {
            model.setHasLiveActivity(hasLiveActivity)
            let shelfRef = shelf
            let modelRef = model
            model.onFilesDropped = { [weak shelfRef, weak modelRef] urls in
                shelfRef?.add(urls: urls)
                if let modelRef, modelRef.pageCount > 1 {
                    modelRef.page = 1
                }
            }
        }
        .onChange(of: hasLiveActivity) { _, hasLive in
            model.setHasLiveActivity(hasLive)
        }
    }

    private var notchBackground: some View {
        let radius: CGFloat = model.isExpanded ? 28 : (showPeek ? 14 : 10)
        return NotchShape(bottomRadius: radius)
            .fill(Color.black)
            .overlay {
                if model.isDropTargeted && showFileShelf {
                    NotchShape(bottomRadius: radius)
                        .stroke(Color.accentColor.opacity(0.9), style: StrokeStyle(lineWidth: 2, dash: [6, 4]))
                }
            }
    }

    @ViewBuilder
    private var notchContent: some View {
        let peekHeight = model.notchSize.height + 6
        if model.isExpanded {
            ExpandedContent(model: model, battery: battery, calendar: calendar, timer: timer,
                            music: music, shelf: shelf, camera: camera, mic: mic, stats: stats,
                            topInset: model.notchSize.height)
                .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
        } else if let peek = model.peek {
            switch peek {
            case .volume:
                LevelPeekContent(icon: volumeIcon,
                                 level: volume.isMuted ? 0 : CGFloat(volume.volume),
                                 notchWidth: model.notchSize.width,
                                 height: peekHeight)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            case .brightness:
                #if !APP_STORE
                LevelPeekContent(icon: brightness.brightness < 0.5 ? "sun.min.fill" : "sun.max.fill",
                                 level: CGFloat(brightness.brightness),
                                 notchWidth: model.notchSize.width,
                                 height: peekHeight)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
                #endif
            case .timerDone:
                TimerDonePeekContent(notchWidth: model.notchSize.width, height: peekHeight)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            case .bluetooth:
                if let device = bluetooth.lastDevice {
                    BluetoothPeekContent(device: device, notchWidth: model.notchSize.width, height: peekHeight)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                }
            case .cpuSpike:
                CPUSpikePeekContent(cpuPercent: stats.cpuPercent, notchWidth: model.notchSize.width, height: peekHeight)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            case .charging:
                ChargingPeekContent(battery: battery, notchWidth: model.notchSize.width, height: peekHeight)
                    .transition(.opacity.combined(with: .scale(scale: 0.8)))
            }
        } else {
            CollapsedContent(battery: battery, timer: timer, music: music, calendar: calendar,
                             notchWidth: model.notchSize.width,
                             sideWidth: collapsedSideWidth,
                             height: model.notchSize.height)
                .transition(.opacity)
        }
    }

    private var volumeIcon: String {
        if volume.isMuted || volume.volume == 0 { return "speaker.slash.fill" }
        if volume.volume < 0.33 { return "speaker.wave.1.fill" }
        if volume.volume < 0.66 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    /// Open the notch for a few seconds, then close it again.
    private func show(_ peek: Peek, for seconds: Double) {
        peekTask?.cancel()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.7)) {
            model.peek = peek
        }
        peekTask = Task {
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            withAnimation(.spring(response: 0.4, dampingFraction: 0.8)) {
                model.peek = nil
            }
        }
    }
}

/// Icon on the left, level bar on the right of the notch (volume, brightness).
private struct LevelPeekContent: View {
    let icon: String
    let level: CGFloat
    let notchWidth: CGFloat
    let height: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 80)
            Spacer().frame(width: notchWidth)
            Capsule()
                .fill(.white.opacity(0.2))
                .overlay(alignment: .leading) {
                    GeometryReader { geo in
                        Capsule()
                            .fill(.white)
                            .frame(width: geo.size.width * level)
                            .animation(.spring(response: 0.25, dampingFraction: 0.9), value: level)
                    }
                }
                .frame(width: 56, height: 5)
                .frame(width: 80)
        }
        .frame(height: height)
    }
}

/// Shown for a few seconds when a timer ends.
private struct TimerDonePeekContent: View {
    let notchWidth: CGFloat
    let height: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "bell.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.orange)
                .symbolEffect(.bounce, options: .repeating)
                .frame(width: 80)
            Spacer().frame(width: notchWidth)
            Text("Done!")
                .font(.system(size: 13, weight: .semibold, design: .rounded))
                .foregroundStyle(.orange)
                .frame(width: 80)
        }
        .frame(height: height)
    }
}

/// Current song with previous / play-pause / next buttons.
private struct MusicRow: View {
    @ObservedObject var music: NowPlayingManager

    var body: some View {
        VStack(spacing: 8) {
            songRow
            if let track = music.track, track.duration != nil {
                SongProgressBar(track: track) { music.seek(to: $0) }
            }
        }
    }

    private var songRow: some View {
        HStack(spacing: 10) {
            ArtworkView(url: music.track?.artworkURL, data: music.artworkData)
            VStack(alignment: .leading, spacing: 1) {
                Text(music.track?.title ?? "Nothing playing")
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Text(music.track?.artist ?? "Open Music or Spotify")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
            }
            Spacer()
            if music.track != nil {
                HStack(spacing: 14) {
                    controlButton("backward.fill") { music.previous() }
                    controlButton(music.track?.isPlaying == true ? "pause.fill" : "play.fill") {
                        music.playPause()
                    }
                    controlButton("forward.fill") { music.next() }
                }
            }
        }
    }

    private func controlButton(_ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 14))
                .frame(width: 22, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
    }
}

/// Song cover: web image (YouTube / Spotify) or image bytes (Music), else a note icon.
private struct ArtworkView: View {
    let url: URL?
    let data: Data?
    private let size: CGFloat = 40

    var body: some View {
        Group {
            if let data, let image = NSImage(data: data) {
                Image(nsImage: image).resizable().scaledToFill()
            } else if let url {
                AsyncImage(url: url) { phase in
                    if let image = phase.image {
                        image.resizable().scaledToFill()
                    } else {
                        placeholder
                    }
                }
                .id(url) // reload when the song changes
            } else {
                placeholder
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .transition(.opacity)
        .animation(.easeInOut(duration: 0.25), value: url)
    }

    private var placeholder: some View {
        Image(systemName: "music.note")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.pink)
            .frame(width: size, height: size)
            .background(.pink.opacity(0.2))
    }
}

/// Live song progress. Drag (or click) anywhere on the line to jump in the song.
private struct SongProgressBar: View {
    let track: NowPlayingManager.Track
    let onSeek: (Double) -> Void

    /// While dragging, the bar follows the finger instead of the song.
    @State private var dragFraction: Double?

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = track.duration ?? 1
            let livePosition = track.currentPosition(at: context.date) ?? 0
            let fraction = dragFraction ?? min(max(livePosition / duration, 0), 1)

            HStack(spacing: 8) {
                Text(Self.format(fraction * duration))
                    .frame(width: 36, alignment: .trailing)
                bar(fraction: fraction, duration: duration)
                Text("-" + Self.format((1 - fraction) * duration))
                    .frame(width: 40, alignment: .leading)
            }
            .font(.system(size: 10, weight: .medium, design: .rounded).monospacedDigit())
            .foregroundStyle(.white.opacity(0.6))
        }
    }

    private func bar(fraction: Double, duration: Double) -> some View {
        GeometryReader { geo in
            let width = geo.size.width
            let isDragging = dragFraction != nil
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.2))
                Capsule().fill(.white).frame(width: width * fraction)
                Circle()
                    .fill(.white)
                    .frame(width: isDragging ? 12 : 8, height: isDragging ? 12 : 8)
                    .offset(x: width * fraction - (isDragging ? 6 : 4))
            }
            .frame(height: isDragging ? 6 : 4)
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        dragFraction = min(max(value.location.x / width, 0), 1)
                    }
                    .onEnded { value in
                        let target = min(max(value.location.x / width, 0), 1) * duration
                        onSeek(target)
                        dragFraction = nil
                    }
            )
            .animation(.easeOut(duration: 0.15), value: isDragging)
        }
        .frame(height: 14)
    }

    /// 125 -> "2:05"
    private static func format(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}

/// Small bouncing bars shown while music plays.
private struct EqualizerView: View {
    var body: some View {
        TimelineView(.animation(minimumInterval: 0.15)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            HStack(alignment: .bottom, spacing: 2) {
                ForEach(0..<4, id: \.self) { i in
                    Capsule()
                        .fill(.pink)
                        .frame(width: 2.5, height: 4 + 8 * abs(sin(t * 3 + Double(i) * 1.3)))
                }
            }
            .frame(height: 12, alignment: .bottom)
            .animation(.easeInOut(duration: 0.15), value: t)
        }
    }
}

/// Start buttons, or the running countdown with a stop button.
private struct TimerRow: View {
    @ObservedObject var timer: TimerManager

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "timer")
                .foregroundStyle(.orange)
            if timer.isRunning {
                Text(timer.remainingText)
                    .font(.system(size: 15, weight: .semibold, design: .rounded).monospacedDigit())
                Spacer()
                Button("Stop") { timer.cancel() }
                    .buttonStyle(PillButtonStyle(color: .red))
            } else {
                Text("Timer")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.6))
                Spacer()
                ForEach([5, 10, 25], id: \.self) { minutes in
                    Button("\(minutes)m") { timer.start(minutes: minutes) }
                        .buttonStyle(PillButtonStyle(color: .orange))
                }
            }
        }
    }
}

private struct PillButtonStyle: ButtonStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .padding(.horizontal, 12)
            .padding(.vertical, 5)
            .background(color.opacity(configuration.isPressed ? 0.5 : 0.25), in: Capsule())
            .foregroundStyle(color)
    }
}

/// Shown for a few seconds after the charger is connected.
private struct ChargingPeekContent: View {
    @ObservedObject var battery: BatteryManager
    let notchWidth: CGFloat
    let height: CGFloat
    @State private var pulse = false

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "bolt.fill")
                .font(.system(size: 14, weight: .bold))
                .foregroundStyle(.green)
                .scaleEffect(pulse ? 1.2 : 0.85)
                .opacity(pulse ? 1 : 0.6)
                .frame(width: 80)
            Spacer().frame(width: notchWidth)
            HStack(spacing: 4) {
                Text("\(battery.level)%")
                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                Image(systemName: "battery.100.bolt")
                    .font(.system(size: 13))
            }
            .foregroundStyle(.green)
            .frame(width: 80)
        }
        .frame(height: height)
        .onAppear {
            withAnimation(.easeInOut(duration: 0.6).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
    }
}

/// Shown for a few seconds when AirPods or a Bluetooth device connects.
private struct BluetoothPeekContent: View {
    let device: BluetoothManager.ConnectedDevice
    let notchWidth: CGFloat
    let height: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: device.icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.cyan)
                .frame(width: 80)
            Spacer().frame(width: notchWidth)
            Group {
                if let battery = device.batteryPercent {
                    Text("\(battery)%")
                        .foregroundStyle(.cyan)
                } else {
                    Text(device.name)
                        .lineLimit(1)
                        .foregroundStyle(.white)
                }
            }
            .font(.system(size: 11, weight: .semibold, design: .rounded))
            .frame(width: 80)
        }
        .frame(height: height)
    }
}

/// Shown briefly when total CPU stays >= 90%.
private struct CPUSpikePeekContent: View {
    let cpuPercent: Int
    let notchWidth: CGFloat
    let height: CGFloat

    var body: some View {
        HStack(spacing: 0) {
            Image(systemName: "cpu.fill")
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(.red)
                .frame(width: 80)
            Spacer().frame(width: notchWidth)
            Text("CPU \(cpuPercent)%")
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .foregroundStyle(.red)
                .frame(width: 80)
        }
        .frame(height: height)
    }
}

/// Small items on both sides of the real notch.
private struct CollapsedContent: View {
    @ObservedObject var battery: BatteryManager
    @ObservedObject var timer: TimerManager
    @ObservedObject var music: NowPlayingManager
    @ObservedObject var calendar: CalendarManager
    #if !APP_STORE
    @ObservedObject private var notifications = NotificationMonitor.shared
    #endif
    let notchWidth: CGFloat
    let sideWidth: CGFloat
    let height: CGFloat
    @AppStorage(SettingsKey.showMusic) private var showMusic = true
    @AppStorage(SettingsKey.showCalendar) private var showCalendar = true
    @AppStorage(SettingsKey.showBatteryPercent) private var showBatteryPercent = true
    @AppStorage(SettingsKey.notificationIcon) private var showNotificationIcon = true

    private var isOnPower: Bool {
        battery.isCharging || battery.isPluggedIn
    }

    private var hasNotificationIcon: Bool {
        #if !APP_STORE
        showNotificationIcon && notifications.activeIcon != nil
        #else
        false
        #endif
    }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                #if !APP_STORE
                if showNotificationIcon, let icon = notifications.activeIcon {
                    Image(nsImage: icon)
                        .resizable()
                        .scaledToFit()
                        .frame(width: 16, height: 16)
                        .clipShape(RoundedRectangle(cornerRadius: 4))
                        .transition(.scale(scale: 0.7).combined(with: .opacity))
                } else {
                    defaultLeftContent
                }
                #else
                defaultLeftContent
                #endif
            }
            .frame(width: sideWidth)
            .animation(.spring(response: 0.3, dampingFraction: 0.8), value: hasNotificationIcon)
            Spacer().frame(width: notchWidth)
            HStack(spacing: 3) {
                Text("\(battery.level)%")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                if isOnPower {
                    Image(systemName: "battery.100.bolt")
                        .font(.system(size: 11))
                }
            }
            .foregroundStyle(BatteryStyle.color(level: battery.level, onPower: isOnPower))
            .opacity(showBatteryPercent ? 1 : 0)
            .frame(width: sideWidth)
        }
        .frame(height: height)
        .animation(.easeInOut(duration: 0.25), value: isOnPower)
    }

    @ViewBuilder
    private var defaultLeftContent: some View {
        if showMusic && music.track?.isPlaying == true && !timer.isRunning {
            EqualizerView()
        } else if timer.isRunning {
            // Keep the countdown visible while the notch is closed.
            Text(timer.remainingText)
                .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                .foregroundStyle(.orange)
        } else if showCalendar, calendar.nextEvent?.isStartingSoon == true, calendar.nextEvent?.meetingURL != nil {
            HStack(spacing: 3) {
                Circle().fill(.red).frame(width: 6, height: 6)
                Text("Meet")
                    .font(.system(size: 10, weight: .bold, design: .rounded))
                    .foregroundStyle(.red)
            }
        } else {
            // Current time, updated every minute (no AM/PM so it fits).
            TimelineView(.everyMinute) { context in
                Text(context.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                    .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
            }
        }
    }
}

/// Bigger island shown on hover, split into pages.
/// Page 0 "Now": only what is running (music, timer). Page 1 "More": everything else.
/// The header (time + battery) is the same on every page.
private struct ExpandedContent: View {
    @ObservedObject var model: NotchModel
    @ObservedObject var battery: BatteryManager
    @ObservedObject var calendar: CalendarManager
    @ObservedObject var timer: TimerManager
    @ObservedObject var music: NowPlayingManager
    @ObservedObject var shelf: ShelfManager
    @ObservedObject var camera: CameraMirrorManager
    @ObservedObject var mic: MicManager
    @ObservedObject var stats: SystemStatsManager
    #if !APP_STORE
    @ObservedObject private var notifications = NotificationMonitor.shared
    #endif
    let topInset: CGFloat
    @AppStorage(SettingsKey.showMusic) private var showMusic = true
    @AppStorage(SettingsKey.showCalendar) private var showCalendar = true
    @AppStorage(SettingsKey.showTimer) private var showTimer = true
    @AppStorage(SettingsKey.showFileShelf) private var showFileShelf = true
    @AppStorage(SettingsKey.showSystemStats) private var showSystemStats = true

    private var hasLive: Bool {
        let hasNotifs: Bool = {
            #if !APP_STORE
            !notifications.items.isEmpty
            #else
            false
            #endif
        }()
        return (showMusic && music.track != nil) || (showTimer && timer.isRunning) || hasNotifs
    }

    var body: some View {
        VStack(spacing: 10) {
            header
            if camera.isActive || camera.permissionDenied {
                CameraMirrorCard(camera: camera)
                    .frame(maxHeight: .infinity)
            } else {
                ZStack(alignment: .top) {
                    if !hasLive {
                        morePage
                    } else if model.page == 0 {
                        nowPage
                            .transition(.asymmetric(insertion: .move(edge: .leading).combined(with: .opacity),
                                                    removal: .move(edge: .leading).combined(with: .opacity)))
                    } else {
                        morePage
                            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity),
                                                    removal: .move(edge: .trailing).combined(with: .opacity)))
                    }
                }
                .frame(maxHeight: .infinity, alignment: .top)
                .clipped()
                if hasLive {
                    PageDots(count: 2, current: model.page)
                }
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.top, topInset + 8)
        .padding(.bottom, 10)
    }

    // MARK: Pages

    /// Only live things (notifications, music, or timer).
    @ViewBuilder private var nowPage: some View {
        let hasMusic = showMusic && music.track != nil
        let hasTimer = showTimer && timer.isRunning
        VStack(spacing: 10) {
            #if !APP_STORE
            if !notifications.items.isEmpty {
                NotificationsListView(notifications: notifications) { replying in
                    model.isReplying = replying
                    model.onKeyInputChanged?(replying)
                }
            }
            #endif
            if hasMusic { MusicRow(music: music) }
            if hasTimer { TimerRow(timer: timer) }
        }
    }

    /// Calendar, timer controls, file shelf, system stats, and idle music player.
    private var morePage: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showCalendar { NextEventView(calendar: calendar) }
            if showTimer && !timer.isRunning { TimerRow(timer: timer) }
            if showMusic && music.track == nil { MusicRow(music: music) }
            if showFileShelf { ShelfRow(shelf: shelf) }
            if showSystemStats { SystemStatsRow(stats: stats) }
            if !showCalendar && !showTimer && !showMusic && !showFileShelf && !showSystemStats {
                Text("Everything is turned off in Settings")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Header (every page)

    private var header: some View {
        HStack(spacing: 10) {
            TimelineView(.everyMinute) { context in
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.date, style: .time)
                        .font(.system(size: 22, weight: .semibold, design: .rounded))
                    Text(context.date.formatted(.dateTime.weekday(.wide).day().month()))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            Spacer()
            if mic.isAvailable {
                Button { mic.toggleMute() } label: {
                    Image(systemName: mic.isMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(mic.isMuted ? .red : .white.opacity(0.85))
                        .frame(width: 28, height: 28)
                        .background((mic.isMuted ? Color.red : Color.white).opacity(0.15), in: Circle())
                }
                .buttonStyle(.plain)
                .help(mic.isMuted ? "Unmute Microphone" : "Mute Microphone")
            }
            Button { camera.toggle() } label: {
                Image(systemName: camera.isActive ? "video.fill" : "person.crop.rectangle")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(camera.isActive ? .cyan : .white.opacity(0.85))
                    .frame(width: 28, height: 28)
                    .background((camera.isActive ? Color.cyan : Color.white).opacity(0.15), in: Circle())
            }
            .buttonStyle(.plain)
            .help("Quick Camera Mirror")
            VStack(spacing: 3) {
                let onPower = battery.isCharging || battery.isPluggedIn
                let color = BatteryStyle.color(level: battery.level, onPower: onPower)
                Image(systemName: onPower ? "battery.100.bolt" : BatteryStyle.icon(level: battery.level))
                    .font(.system(size: 20))
                    .foregroundStyle(color)
                Text("\(battery.level)%")
                    .font(.system(size: 11, weight: .medium, design: .rounded))
                    .foregroundStyle(onPower ? .white : color)
            }
        }
    }
}

/// Live webcam mirror right below the physical camera.
private struct CameraMirrorCard: View {
    @ObservedObject var camera: CameraMirrorManager

    var body: some View {
        ZStack(alignment: .topTrailing) {
            if camera.permissionDenied {
                VStack(spacing: 8) {
                    Text("Camera access is turned off")
                        .font(.system(size: 12, weight: .semibold))
                    Button("Open Camera Settings") { camera.openCameraSettings() }
                        .buttonStyle(PillButtonStyle(color: .cyan))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14))
            } else {
                CameraPreviewView(session: camera.session)
                    .clipShape(RoundedRectangle(cornerRadius: 14))
            }

            Button { camera.stop() } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.system(size: 18))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(6)
            }
            .buttonStyle(.plain)
        }
    }
}

/// Drag-and-drop file tray inside the notch.
private struct ShelfRow: View {
    @ObservedObject var shelf: ShelfManager

    var body: some View {
        if shelf.files.isEmpty {
            HStack(spacing: 6) {
                Image(systemName: "tray.and.arrow.down.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(.blue)
                Text("Drop files onto the notch to hold them here")
                    .font(.system(size: 11))
                    .foregroundStyle(.white.opacity(0.5))
            }
        } else {
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(shelf.files, id: \.self) { url in
                            HStack(spacing: 4) {
                                Image(nsImage: NSWorkspace.shared.icon(forFile: url.path))
                                    .resizable()
                                    .frame(width: 14, height: 14)
                                Text(url.lastPathComponent)
                                    .font(.system(size: 10, weight: .medium))
                                    .lineLimit(1)
                                    .frame(maxWidth: 70, alignment: .leading)
                                Button { shelf.remove(url) } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8, weight: .bold))
                                        .foregroundStyle(.white.opacity(0.6))
                                }
                                .buttonStyle(.plain)
                            }
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(.white.opacity(0.12), in: Capsule())
                            .onTapGesture { shelf.open(url) }
                            .onDrag { NSItemProvider(object: url as NSURL) }
                        }
                    }
                }
                Button { shelf.airDropAll() } label: {
                    Image(systemName: "airplayaudio")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.blue)
                .help("AirDrop files")

                Button { shelf.zipAll() } label: {
                    Image(systemName: "archivebox.fill")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.orange)
                .help("Zip all files")

                Button { shelf.clear() } label: {
                    Image(systemName: "trash")
                        .font(.system(size: 11))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.5))
                .help("Clear shelf")
            }
        }
    }
}

/// Live network speed and CPU usage strip.
private struct SystemStatsRow: View {
    @ObservedObject var stats: SystemStatsManager

    var body: some View {
        HStack(spacing: 12) {
            Label(stats.downloadRate, systemImage: "arrow.down")
                .foregroundStyle(.green.opacity(0.9))
            Label(stats.uploadRate, systemImage: "arrow.up")
                .foregroundStyle(.blue.opacity(0.9))
            Spacer()
            Label("\(stats.cpuPercent)%", systemImage: "cpu")
                .foregroundStyle(stats.cpuPercent >= 90 ? .red : .white.opacity(0.7))
        }
        .font(.system(size: 10, weight: .semibold, design: .rounded).monospacedDigit())
    }
}

#if !APP_STORE
/// Recent notifications shown on Page 0 with View, Clear, and Direct Reply.
private struct NotificationsListView: View {
    @ObservedObject var notifications: NotificationMonitor
    let onKeyInput: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("Notifications", systemImage: "bell.badge.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(.white.opacity(0.75))
                Spacer()
                Button("Clear All") {
                    onKeyInput(false)
                    notifications.clearAll()
                }
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.white.opacity(0.6))
                .buttonStyle(.plain)
            }

            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 6) {
                    ForEach(notifications.items) { item in
                        NotificationCard(item: item, notifications: notifications, onKeyInput: onKeyInput)
                    }
                }
            }
            .frame(maxHeight: 130)
        }
    }
}

private struct NotificationCard: View {
    let item: NotificationMonitor.NotificationItem
    @ObservedObject var notifications: NotificationMonitor
    let onKeyInput: (Bool) -> Void

    @State private var isReplying = false
    @State private var replyText = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 8) {
                Image(nsImage: item.appIcon)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 24, height: 24)
                    .clipShape(RoundedRectangle(cornerRadius: 6))

                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 4) {
                        Text(item.title)
                            .font(.system(size: 11, weight: .semibold))
                            .lineLimit(1)
                        Spacer()
                        Text(item.date, style: .time)
                            .font(.system(size: 9))
                            .foregroundStyle(.white.opacity(0.45))
                    }
                    if !item.body.isEmpty {
                        Text(item.body)
                            .font(.system(size: 10))
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(2)
                    }
                }
            }

            HStack(spacing: 8) {
                Button("View") {
                    onKeyInput(false)
                    notifications.open(item)
                }
                .buttonStyle(MiniActionStyle(color: .blue))

                if item.isMessaging {
                    Button(isReplying ? "Cancel" : "Reply") {
                        isReplying.toggle()
                        onKeyInput(isReplying)
                        if !isReplying { replyText = "" }
                    }
                    .buttonStyle(MiniActionStyle(color: .green))
                }

                Spacer()

                Button {
                    onKeyInput(false)
                    notifications.clear(item)
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(.white.opacity(0.6))
                        .frame(width: 18, height: 18)
                        .background(.white.opacity(0.1), in: Circle())
                }
                .buttonStyle(.plain)
                .help("Clear notification")
            }

            if isReplying {
                HStack(spacing: 6) {
                    TextField("Type a reply…", text: $replyText)
                        .textFieldStyle(.plain)
                        .font(.system(size: 11))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 6))
                        .onSubmit { send() }

                    Button("Send") { send() }
                        .buttonStyle(MiniActionStyle(color: .green))
                        .disabled(replyText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .padding(8)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
    }

    private func send() {
        let text = replyText
        isReplying = false
        onKeyInput(false)
        replyText = ""
        _ = notifications.reply(to: item, text: text)
    }
}

private struct MiniActionStyle: ButtonStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(configuration.isPressed ? 0.5 : 0.25), in: Capsule())
            .foregroundStyle(color)
    }
}
#endif

/// Small dots that show which page is open.
private struct PageDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<count, id: \.self) { i in
                Capsule()
                    .fill(.white.opacity(i == current ? 0.9 : 0.3))
                    .frame(width: i == current ? 14 : 5, height: 5)
            }
        }
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: current)
    }
}

/// Next calendar event, with a 1-click Join button when a meeting link exists.
private struct NextEventView: View {
    @ObservedObject var calendar: CalendarManager

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "calendar")
                .foregroundStyle(.red)
            VStack(alignment: .leading, spacing: 2) {
                if let event = calendar.nextEvent {
                    Text(event.title)
                        .font(.system(size: 12, weight: .semibold))
                        .lineLimit(1)
                    Text(event.start, format: .relative(presentation: .named))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                } else {
                    Text(calendar.hasAccess ? "No events" : "No access")
                        .font(.system(size: 12, weight: .semibold))
                    Text(calendar.hasAccess ? "Next 2 days are free" : "Allow in Settings")
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            Spacer()
            if let url = calendar.nextEvent?.meetingURL {
                Button("Join") { NSWorkspace.shared.open(url) }
                    .buttonStyle(PillButtonStyle(color: calendar.nextEvent?.isStartingSoon == true ? .green : .blue))
            }
        }
    }
}

/// Flat top, rounded bottom corners, like the hardware notch.
struct NotchShape: Shape {
    var bottomRadius: CGFloat

    var animatableData: CGFloat {
        get { bottomRadius }
        set { bottomRadius = newValue }
    }

    func path(in rect: CGRect) -> Path {
        let r = min(bottomRadius, rect.height / 2, rect.width / 2)
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        p.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY),
                       control: CGPoint(x: rect.maxX, y: rect.maxY))
        p.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        p.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r),
                       control: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// Battery colors: green on power, red at 10% or less, yellow at 20% or less.
enum BatteryStyle {
    static func color(level: Int, onPower: Bool) -> Color {
        if onPower { return .green }
        if level <= 10 { return .red }
        if level <= 20 { return .yellow }
        return .white
    }

    static func icon(level: Int) -> String {
        switch level {
        case ...10: return "battery.0"
        case ...35: return "battery.25"
        case ...60: return "battery.50"
        case ...85: return "battery.75"
        default: return "battery.100"
        }
    }
}
