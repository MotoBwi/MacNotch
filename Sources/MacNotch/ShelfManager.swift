import AppKit
import Foundation

/// Temporary drag-and-drop file shelf inside the notch.
@MainActor
final class ShelfManager: ObservableObject {
    @Published private(set) var files: [URL] = []

    func add(urls: [URL]) {
        for url in urls {
            let standardized = url.standardizedFileURL
            if !files.contains(where: { $0.standardizedFileURL == standardized }) {
                files.append(standardized)
            }
        }
    }

    func remove(_ url: URL) {
        files.removeAll { $0 == url }
    }

    func clear() {
        files.removeAll()
    }

    func airDropAll() {
        guard !files.isEmpty,
              let service = NSSharingService(named: .sendViaAirDrop) else { return }
        service.perform(withItems: files)
    }

    func open(_ url: URL) {
        NSWorkspace.shared.open(url)
    }

    /// Zips all shelf items into a single archive in /tmp and reveals it in Finder.
    func zipAll() {
        guard !files.isEmpty else { return }
        let items = files
        let zipURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("MacNotch-Shelf-\(Int(Date().timeIntervalSince1970)).zip")

        DispatchQueue.global(qos: .userInitiated).async {
            let stage = FileManager.default.temporaryDirectory
                .appendingPathComponent("MacNotch-Stage-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: stage, withIntermediateDirectories: true)
            defer { try? FileManager.default.removeItem(at: stage) }

            for item in items {
                let dest = stage.appendingPathComponent(item.lastPathComponent)
                try? FileManager.default.copyItem(at: item, to: dest)
            }

            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            process.arguments = ["-c", "-k", "--sequesterRsrc", stage.path, zipURL.path]
            try? process.run()
            process.waitUntilExit()

            if process.terminationStatus == 0 {
                DispatchQueue.main.async {
                    NSWorkspace.shared.activateFileViewerSelecting([zipURL])
                }
            }
        }
    }
}
