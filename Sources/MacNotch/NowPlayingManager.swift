import AppKit
import Foundation

/// What is playing right now and simple playback controls.
///
/// Two sources, tried in order:
/// 1. MediaRemote (private framework, sees every app incl. browsers).
///    Newer macOS blocks it for third-party apps, so it may return nothing.
/// 2. AppleScript to Music, Spotify, and YouTube tabs in Chrome / Safari
///    (public, needs Automation permission per app).
@MainActor
final class NowPlayingManager: ObservableObject {
    struct Track: Equatable {
        var title: String
        var artist: String
        var isPlaying: Bool
        var appBundleID: String?
        /// Seconds into the song when we read it, and the song length. Nil if unknown.
        var position: Double?
        var duration: Double?
        /// Cover image on the web (YouTube thumbnail, Spotify cover).
        var artworkURL: URL?
        var fetchedAt = Date()

        /// Position right now, moving forward while playing (between 1.5 s polls).
        func currentPosition(at date: Date = Date()) -> Double? {
            guard let position else { return nil }
            let moved = isPlaying ? date.timeIntervalSince(fetchedAt) : 0
            return min(position + moved, duration ?? .greatestFiniteMagnitude)
        }
    }

    @Published private(set) var track: Track?
    /// Which source gave the current track, for debugging ("MediaRemote" / "AppleScript").
    @Published private(set) var source: String = "none"
    /// Cover image bytes from the Music app (it has no web URL).
    @Published private(set) var artworkData: Data?
    private var artworkForTitle: String?

    #if !APP_STORE
    private let mediaRemote = MediaRemoteBridge()
    #endif
    private let scriptQueue = DispatchQueue(label: "macnotch.applescript")
    private var timer: Timer?

    init() {
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    // MARK: Controls

    func playPause() {
        send(mediaRemote: 2, player: "playpause",
             js: "var v=document.querySelector('video'); if(v){v.paused?v.play():v.pause()}")
    }

    func next() {
        send(mediaRemote: 4, player: "next track",
             js: "var b=document.querySelector('.ytp-next-button'); if(b){b.click()}")
    }

    func previous() {
        send(mediaRemote: 5, player: "previous track",
             js: "var v=document.querySelector('video'); if(v){v.currentTime=0}")
    }

    /// Jump to `seconds` in the current song.
    func seek(to seconds: Double) {
        guard var current = track, let app = current.appBundleID, let kind = Player(bundleID: app) else { return }
        // Move the bar right away; the next poll confirms it.
        current.position = seconds
        current.fetchedAt = Date()
        track = current

        let value = String(format: "%.2f", seconds)
        let script: String
        switch kind {
        case .music, .spotify:
            script = "tell application \"\(kind.appName)\" to set player position to \(value)"
        case .chrome, .safari:
            script = kind.youTubeScript(body: kind.runJS(
                "var v=document.querySelector('video'); if(v){v.currentTime=\(value)}"))
        }
        scriptQueue.async { [weak self] in
            _ = Self.runScript(script)
            DispatchQueue.main.async { self?.refreshSoon() }
        }
    }

    private func send(mediaRemote command: Int32, player: String, js: String) {
        #if !APP_STORE
        if source == "MediaRemote", mediaRemote.send(command: command) {
            refreshSoon()
            return
        }
        #endif
        guard let app = track?.appBundleID, let kind = Player(bundleID: app) else { return }
        let script: String
        switch kind {
        case .music, .spotify:
            script = "tell application \"\(kind.appName)\" to \(player)"
        case .chrome, .safari:
            // Needs "Allow JavaScript from Apple Events" in the browser; fails silently otherwise.
            script = kind.youTubeScript(body: kind.runJS(js))
        }
        scriptQueue.async { [weak self] in
            _ = Self.runScript(script)
            DispatchQueue.main.async { self?.refreshSoon() }
        }
    }

    private func refreshSoon() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refresh() }
    }

    // MARK: Reading

    private func refresh() {
        #if !APP_STORE
        mediaRemote.fetch { [weak self] info in
            guard let self else { return }
            if let info, !info.title.isEmpty {
                self.track = info
                self.source = "MediaRemote"
            } else {
                self.refreshFromAppleScript()
            }
        }
        #else
        refreshFromAppleScript()
        #endif
    }

    /// Asks each running player in turn; first one with a track wins.
    private func refreshFromAppleScript() {
        let running = Set(NSWorkspace.shared.runningApplications.compactMap(\.bundleIdentifier))
        // Only talk to apps that are already running, so we never launch them.
        #if APP_STORE
        let allowedPlayers: [Player] = [.music]
        #else
        let allowedPlayers = Player.allCases
        #endif
        let players = allowedPlayers.filter { running.contains($0.bundleID) }
        guard !players.isEmpty else {
            track = nil
            source = "none"
            return
        }
        scriptQueue.async { [weak self] in
            var found: Track?
            for player in players {
                if let output = Self.runScript(player.readScript),
                   let track = player.parse(output) {
                    found = track
                    break
                }
            }
            DispatchQueue.main.async {
                self?.track = found
                self?.source = found == nil ? "none" : "AppleScript"
                self?.updateMusicArtwork()
            }
        }
    }

    /// The Music app only gives artwork as raw image bytes; fetch once per song.
    private func updateMusicArtwork() {
        guard let track, track.appBundleID == Player.music.bundleID else {
            artworkData = nil
            artworkForTitle = nil
            return
        }
        guard artworkForTitle != track.title else { return }
        artworkForTitle = track.title
        scriptQueue.async { [weak self] in
            var error: NSDictionary?
            let result = NSAppleScript(source: """
                tell application "Music" to get raw data of artwork 1 of current track
                """)?.executeAndReturnError(&error)
            let data = error == nil ? result?.data : nil
            DispatchQueue.main.async { self?.artworkData = data }
        }
    }

    nonisolated private static func runScript(_ source: String) -> String? {
        var error: NSDictionary?
        let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
        return error == nil ? result?.stringValue : nil
    }
}

/// Apps we can read through AppleScript, in priority order.
private enum Player: CaseIterable {
    case spotify, music, chrome, safari

    init?(bundleID: String) {
        guard let match = Player.allCases.first(where: { $0.bundleID == bundleID }) else { return nil }
        self = match
    }

    var bundleID: String {
        switch self {
        case .spotify: "com.spotify.client"
        case .music: "com.apple.Music"
        case .chrome: "com.google.Chrome"
        case .safari: "com.apple.Safari"
        }
    }

    var appName: String {
        switch self {
        case .spotify: "Spotify"
        case .music: "Music"
        case .chrome: "Google Chrome"
        case .safari: "Safari"
        }
    }

    /// Returns "title\nartist\nstate|position|duration\nartworkURL-or-pageURL",
    /// or "" when nothing is playing.
    var readScript: String {
        switch self {
        case .music, .spotify:
            // Spotify reports duration in milliseconds, Music in seconds.
            let duration = self == .spotify ? "((duration of current track) / 1000)" : "(duration of current track)"
            let artwork = self == .spotify ? "(artwork url of current track)" : "\"\""
            return """
            tell application "\(appName)"
                if player state is stopped then return ""
                set s to (player state as string) & "|" & (player position as string) & "|" & (\(duration) as string)
                return (name of current track) & "\\n" & (artist of current track) & "\\n" & s & "\\n" & \(artwork)
            end tell
            """
        case .chrome, .safari:
            // Tab title always works. State and position need the browser's
            // JavaScript permission, so default to "playing" with no position.
            let js = "(function(){var v=document.querySelector('video'); return v ? (v.paused?'paused':'playing')+'|'+v.currentTime+'|'+v.duration : 'playing||'})()"
            let state = """
            set s to "playing||"
            try
                set p to \(runJS(js))
                if p is not missing value then set s to p
            end try
            """
            return youTubeScript(body: "\(state)\nreturn (\(titleProperty) of t) & \"\\nYouTube\\n\" & s & \"\\n\" & (URL of t)")
        }
    }

    private var titleProperty: String { self == .safari ? "name" : "title" }

    /// Runs `body` with `t` bound to the first YouTube video tab.
    func youTubeScript(body: String) -> String {
        """
        tell application "\(appName)"
            repeat with w in windows
                repeat with t in tabs of w
                    if URL of t contains "youtube.com/watch" then
                        \(body)
                    end if
                end repeat
            end repeat
            return ""
        end tell
        """
    }

    /// AppleScript snippet that runs JavaScript in tab `t`.
    func runJS(_ js: String) -> String {
        let escaped = js.replacingOccurrences(of: "\"", with: "\\\"")
        return self == .safari
            ? "do JavaScript \"\(escaped)\" in t"
            : "execute t javascript \"\(escaped)\""
    }

    func parse(_ output: String) -> NowPlayingManager.Track? {
        let parts = output.components(separatedBy: "\n")
        guard parts.count >= 3, !parts[0].isEmpty else { return nil }
        var title = parts[0]
        if title.hasSuffix(" - YouTube") { title = String(title.dropLast(10)) }
        title = title.replacingOccurrences(of: #"^\(\d+\) "#, with: "", options: .regularExpression)
        // "playing|12.5|240" (some locales use a comma as decimal separator).
        let fields = parts[2].replacingOccurrences(of: ",", with: ".").components(separatedBy: "|")
        let number = { (i: Int) -> Double? in
            guard fields.count > i, let v = Double(fields[i]), v.isFinite, v >= 0 else { return nil }
            return v
        }
        return NowPlayingManager.Track(title: title, artist: parts[1],
                                       isPlaying: fields.first == "playing", appBundleID: bundleID,
                                       position: number(1), duration: number(2).flatMap { $0 > 0 ? $0 : nil },
                                       artworkURL: parts.count > 3 ? artworkURL(from: parts[3]) : nil)
    }

    /// Spotify gives an image URL directly; for YouTube we build the thumbnail URL
    /// from the video ID in the page URL (`watch?v=ID`).
    private func artworkURL(from text: String) -> URL? {
        guard !text.isEmpty, let url = URL(string: text) else { return nil }
        switch self {
        case .spotify:
            return url
        case .chrome, .safari:
            let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                .queryItems?.first { $0.name == "v" }?.value
            // mqdefault is 16:9 with no black bars, good for a square crop.
            return id.flatMap { URL(string: "https://i.ytimg.com/vi/\($0)/mqdefault.jpg") }
        case .music:
            return nil
        }
    }
}

#if !APP_STORE
/// Thin wrapper over the private MediaRemote framework, loaded at runtime.
@MainActor
private final class MediaRemoteBridge {
    private typealias GetInfoFn = @convention(c) (DispatchQueue, @escaping @convention(block) ([String: Any]?) -> Void) -> Void
    private typealias SendFn = @convention(c) (Int32, CFDictionary?) -> Bool

    private let getInfo: GetInfoFn?
    private let sendCommand: SendFn?

    init() {
        let path = "/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote"
        let handle = dlopen(path, RTLD_LAZY)
        getInfo = handle.flatMap { dlsym($0, "MRMediaRemoteGetNowPlayingInfo") }
            .map { unsafeBitCast($0, to: GetInfoFn.self) }
        sendCommand = handle.flatMap { dlsym($0, "MRMediaRemoteSendCommand") }
            .map { unsafeBitCast($0, to: SendFn.self) }
    }

    func fetch(_ completion: @escaping (NowPlayingManager.Track?) -> Void) {
        guard let getInfo else { completion(nil); return }
        getInfo(.main) { info in
            let title = info?["kMRMediaRemoteNowPlayingInfoTitle"] as? String ?? ""
            let artist = info?["kMRMediaRemoteNowPlayingInfoArtist"] as? String ?? ""
            let rate = info?["kMRMediaRemoteNowPlayingInfoPlaybackRate"] as? Double ?? 0
            let track = title.isEmpty ? nil
                : NowPlayingManager.Track(
                    title: title, artist: artist, isPlaying: rate > 0, appBundleID: nil,
                    position: info?["kMRMediaRemoteNowPlayingInfoElapsedTime"] as? Double,
                    duration: info?["kMRMediaRemoteNowPlayingInfoDuration"] as? Double)
            MainActor.assumeIsolated { completion(track) }
        }
    }

    func send(command: Int32) -> Bool {
        sendCommand?(command, nil) ?? false
    }
}
#endif
