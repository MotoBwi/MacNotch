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
}

struct NotchView: View {
    @ObservedObject var model: NotchModel
    @StateObject private var battery = BatteryManager()
    @StateObject private var calendar = CalendarManager()
    @StateObject private var timer = TimerManager()
    @StateObject private var music = NowPlayingManager()
    @ObservedObject private var volume = VolumeManager.shared
    @ObservedObject private var brightness = BrightnessManager.shared
    @State private var peekTask: Task<Void, Never>?
    @AppStorage(SettingsKey.showMusic) private var showMusic = true
    @AppStorage(SettingsKey.showTimer) private var showTimer = true

    private var hasLiveActivity: Bool {
        (showMusic && music.track != nil) || (showTimer && timer.isRunning)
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
                NotchShape(bottomRadius: model.isExpanded ? 28 : (showPeek ? 14 : 10))
                    .fill(Color.black)

                if model.isExpanded {
                    ExpandedContent(model: model, battery: battery, calendar: calendar, timer: timer, music: music,
                                    topInset: model.notchSize.height)
                        .transition(.opacity.combined(with: .scale(scale: 0.9, anchor: .top)))
                } else if model.peek == .volume {
                    LevelPeekContent(icon: volumeIcon,
                                     level: volume.isMuted ? 0 : CGFloat(volume.volume),
                                     notchWidth: model.notchSize.width,
                                     height: model.notchSize.height + 6)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                } else if model.peek == .brightness {
                    LevelPeekContent(icon: brightness.brightness < 0.5 ? "sun.min.fill" : "sun.max.fill",
                                     level: CGFloat(brightness.brightness),
                                     notchWidth: model.notchSize.width,
                                     height: model.notchSize.height + 6)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                } else if model.peek == .timerDone {
                    TimerDonePeekContent(notchWidth: model.notchSize.width,
                                         height: model.notchSize.height + 6)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                } else if showPeek {
                    ChargingPeekContent(battery: battery, notchWidth: model.notchSize.width,
                                        height: model.notchSize.height + 6)
                        .transition(.opacity.combined(with: .scale(scale: 0.8)))
                } else {
                    CollapsedContent(battery: battery, timer: timer, music: music, notchWidth: model.notchSize.width,
                                     sideWidth: collapsedSideWidth,
                                     height: model.notchSize.height)
                        .transition(.opacity)
                }
            }
            .frame(width: size.width, height: size.height)
            .contentShape(Rectangle())
            .onHover { hovering in
                withAnimation(.spring(response: 0.35, dampingFraction: 0.75)) {
                    model.isExpanded = hovering
                }
                // Always open on the live page.
                if !hovering { model.page = 0 }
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
        .onChange(of: brightness.changeCount) { _, _ in
            show(.brightness, for: 1.5)
        }
        .onAppear {
            model.setHasLiveActivity(hasLiveActivity)
        }
        .onChange(of: hasLiveActivity) { _, hasLive in
            model.setHasLiveActivity(hasLive)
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

/// Small items on both sides of the real notch.
private struct CollapsedContent: View {
    @ObservedObject var battery: BatteryManager
    @ObservedObject var timer: TimerManager
    @ObservedObject var music: NowPlayingManager
    let notchWidth: CGFloat
    let sideWidth: CGFloat
    let height: CGFloat
    @AppStorage(SettingsKey.showMusic) private var showMusic = true
    @AppStorage(SettingsKey.showBatteryPercent) private var showBatteryPercent = true

    private var isOnPower: Bool {
        battery.isCharging || battery.isPluggedIn
    }

    var body: some View {
        HStack(spacing: 0) {
            Group {
                if showMusic && music.track?.isPlaying == true && !timer.isRunning {
                    EqualizerView()
                } else if timer.isRunning {
                    // Keep the countdown visible while the notch is closed.
                    Text(timer.remainingText)
                        .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(.orange)
                } else {
                    // Current time, updated every minute (no AM/PM so it fits).
                    TimelineView(.everyMinute) { context in
                        Text(context.date, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                            .font(.system(size: 11, weight: .semibold, design: .rounded).monospacedDigit())
                            .foregroundStyle(.white)
                    }
                }
            }
            .frame(width: sideWidth)
            Spacer().frame(width: notchWidth)
            HStack(spacing: 3) {
                Text("\(battery.level)%")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                if isOnPower {
                    Image(systemName: "battery.100.bolt")
                        .font(.system(size: 11))
                }
            }
            .foregroundStyle(isOnPower ? .green : .white)
            .opacity(showBatteryPercent ? 1 : 0)
            .frame(width: sideWidth)
        }
        .frame(height: height)
        .animation(.easeInOut(duration: 0.25), value: isOnPower)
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
    let topInset: CGFloat
    @AppStorage(SettingsKey.showMusic) private var showMusic = true
    @AppStorage(SettingsKey.showCalendar) private var showCalendar = true
    @AppStorage(SettingsKey.showTimer) private var showTimer = true

    private var hasLive: Bool {
        (showMusic && music.track != nil) || (showTimer && timer.isRunning)
    }

    var body: some View {
        VStack(spacing: 12) {
            header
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
        .foregroundStyle(.white)
        .padding(.horizontal, 24)
        .padding(.top, topInset + 8)
        .padding(.bottom, 10)
    }

    // MARK: Pages

    /// Only live things (shown when music or a timer is active).
    @ViewBuilder private var nowPage: some View {
        let hasMusic = showMusic && music.track != nil
        let hasTimer = showTimer && timer.isRunning
        VStack(spacing: 14) {
            if hasMusic { MusicRow(music: music) }
            if hasTimer { TimerRow(timer: timer) }
        }
    }

    /// Calendar, timer controls and the music player when idle.
    private var morePage: some View {
        VStack(alignment: .leading, spacing: 14) {
            if showCalendar { NextEventView(calendar: calendar) }
            if showTimer && !timer.isRunning { TimerRow(timer: timer) }
            if showMusic && music.track == nil { MusicRow(music: music) }
            if !showCalendar && !showTimer && !showMusic {
                Text("Everything is turned off in Settings")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: Header (every page)

    private var header: some View {
        HStack(spacing: 16) {
            TimelineView(.everyMinute) { context in
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.date, style: .time)
                        .font(.system(size: 24, weight: .semibold, design: .rounded))
                    Text(context.date.formatted(.dateTime.weekday(.wide).day().month()))
                        .font(.system(size: 11))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            Spacer()
            VStack(spacing: 4) {
                let onPower = battery.isCharging || battery.isPluggedIn
                Image(systemName: onPower ? "battery.100.bolt" : "battery.75")
                    .font(.system(size: 22))
                    .foregroundStyle(onPower ? .green : .white)
                Text("\(battery.level)%")
                    .font(.system(size: 12, weight: .medium, design: .rounded))
            }
        }
    }
}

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

/// Next calendar event, or a hint when access is missing.
private struct NextEventView: View {
    @ObservedObject var calendar: CalendarManager

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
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
        }
        .frame(maxWidth: 150, alignment: .leading)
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
