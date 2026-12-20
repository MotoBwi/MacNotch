#if !APP_STORE
import AppKit
import Foundation

/// Checks GitHub Releases for a newer version, downloads the DMG, verifies it,
/// replaces the running app and relaunches.
///
/// Safety: the new app is installed only if it is signed by the same Apple
/// team as the running app and passes Gatekeeper (notarized).
@MainActor
final class UpdateManager {
    static let shared = UpdateManager()

    private static let repo = "MotoBwi/MacNotch"
    private static let checkInterval: TimeInterval = 24 * 60 * 60
    private static let lastCheckKey = "lastUpdateCheck"

    /// Menu item whose title shows progress ("Downloading update…").
    weak var menuItem: NSMenuItem?

    private var isBusy = false
    private var timer: Timer?

    private struct Release {
        let version: String
        let notes: String
        let dmgURL: URL
        let pageURL: URL?
    }

    // MARK: Public

    /// Quiet check on launch and then once a day, if enabled in Settings.
    func startAutomaticChecks() {
        timer = Timer.scheduledTimer(withTimeInterval: 60 * 60, repeats: true) { _ in
            MainActor.assumeIsolated { UpdateManager.shared.checkIfDue() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 10) { self.checkIfDue() }
    }

    /// From the menu: always checks and always tells the result.
    func checkNow() {
        Task { await check(userInitiated: true) }
    }

    static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    // MARK: Checking

    private func checkIfDue() {
        guard UserDefaults.standard.bool(forKey: SettingsKey.autoUpdateCheck) else { return }
        let last = UserDefaults.standard.object(forKey: Self.lastCheckKey) as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= Self.checkInterval else { return }
        Task { await check(userInitiated: false) }
    }

    private func check(userInitiated: Bool) async {
        guard !isBusy else { return }
        isBusy = true
        setStatus("Checking for updates…")
        defer { isBusy = false; setStatus(nil) }

        do {
            let release = try await fetchLatestRelease()
            UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)

            guard Self.isNewer(release.version, than: Self.currentVersion) else {
                if userInitiated {
                    alert("You're up to date", "MacNotch \(Self.currentVersion) is the latest version.")
                }
                return
            }
            if askToInstall(release) {
                try await install(release)
            }
        } catch {
            if userInitiated {
                alert("Update failed", error.localizedDescription)
            }
        }
    }

    private func fetchLatestRelease() async throws -> Release {
        let url = URL(string: "https://api.github.com/repos/\(Self.repo)/releases/latest")!
        var request = URLRequest(url: url)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("MacNotch-Updater", forHTTPHeaderField: "User-Agent")

        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw UpdateError("Could not reach GitHub (no release found).")
        }
        struct Asset: Decodable { let name: String; let browser_download_url: URL }
        struct Payload: Decodable {
            let tag_name: String
            let body: String?
            let html_url: URL?
            let assets: [Asset]
        }
        let payload = try JSONDecoder().decode(Payload.self, from: data)
        guard let dmg = payload.assets.first(where: { $0.name.hasSuffix(".dmg") }) else {
            throw UpdateError("The latest release has no DMG file.")
        }
        let version = payload.tag_name.hasPrefix("v") ? String(payload.tag_name.dropFirst()) : payload.tag_name
        return Release(version: version, notes: payload.body ?? "",
                       dmgURL: dmg.browser_download_url, pageURL: payload.html_url)
    }

    /// "0.10.0" > "0.9.3", compared number by number.
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    // MARK: Installing

    private func install(_ release: Release) async throws {
        guard let myTeam = Self.teamID(ofApp: Bundle.main.bundlePath) else {
            // Local ad-hoc builds cannot verify the download; send to the page instead.
            if let page = release.pageURL { NSWorkspace.shared.open(page) }
            throw UpdateError("This is a local build, so it cannot update itself. The release page was opened instead.")
        }

        setStatus("Downloading update…")
        let (downloaded, _) = try await URLSession.shared.download(from: release.dmgURL)
        let work = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacNotchUpdate-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        let dmg = work.appendingPathComponent("MacNotch.dmg")
        try FileManager.default.moveItem(at: downloaded, to: dmg)

        setStatus("Installing update…")
        let newApp = try await Task.detached {
            try Self.extractAndVerify(dmg: dmg, work: work, expectedTeam: myTeam)
        }.value

        try relaunch(replacingWith: newApp)
    }

    /// Mounts the DMG, copies the app out, checks signature + Gatekeeper.
    nonisolated private static func extractAndVerify(dmg: URL, work: URL, expectedTeam: String) throws -> URL {
        let mount = work.appendingPathComponent("mount")
        try run("/usr/bin/hdiutil", ["attach", dmg.path, "-nobrowse", "-readonly", "-mountpoint", mount.path])
        defer { _ = try? run("/usr/bin/hdiutil", ["detach", mount.path, "-force"]) }

        let source = mount.appendingPathComponent("MacNotch.app")
        let copy = work.appendingPathComponent("MacNotch.app")
        try run("/usr/bin/ditto", [source.path, copy.path])

        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", copy.path])
        guard teamID(ofApp: copy.path) == expectedTeam else {
            throw UpdateError("The download is not signed by the same developer. Update cancelled.")
        }
        try run("/usr/sbin/spctl", ["--assess", "--type", "execute", copy.path])
        return copy
    }

    /// A tiny shell script waits for this app to quit, swaps the bundle, and opens it again.
    private func relaunch(replacingWith newApp: URL) throws {
        let target = Bundle.main.bundlePath
        let pid = String(ProcessInfo.processInfo.processIdentifier)
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        rm -rf "$2.old"
        mv "$2" "$2.old" && mv "$3" "$2" && rm -rf "$2.old"
        open "$2"
        """
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script, "_", pid, target, newApp.path]
        try process.run()
        NSApp.terminate(nil)
    }

    // MARK: Helpers

    /// Apple Team ID from an app's code signature, or nil for ad-hoc / unsigned.
    nonisolated static func teamID(ofApp path: String) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess
        else { return nil }
        return (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
    }

    @discardableResult
    nonisolated private static func run(_ tool: String, _ args: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = args
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        process.waitUntilExit()
        let output = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
        guard process.terminationStatus == 0 else {
            throw UpdateError("\(URL(fileURLWithPath: tool).lastPathComponent) failed: \(output)")
        }
        return output
    }

    private func askToInstall(_ release: Release) -> Bool {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = "MacNotch \(release.version) is available"
        let notes = release.notes.count > 600 ? String(release.notes.prefix(600)) + "…" : release.notes
        alert.informativeText = "You have \(Self.currentVersion).\n\n\(notes)"
        alert.addButton(withTitle: "Download & Install")
        alert.addButton(withTitle: "Later")
        return alert.runModal() == .alertFirstButtonReturn
    }

    private func alert(_ title: String, _ text: String) {
        NSApp.activate()
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = text
        alert.runModal()
    }

    private func setStatus(_ text: String?) {
        menuItem?.title = text ?? "Check for Updates…"
        menuItem?.isEnabled = text == nil
    }
}

struct UpdateError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
#endif
