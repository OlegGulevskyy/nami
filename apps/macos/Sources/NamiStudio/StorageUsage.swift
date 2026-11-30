import Foundation
import NamiMLXCleanup

/// Disk space taken by Nami's own files, grouped the way Settings shows them.
struct StorageUsage: Equatable, Sendable {
    struct Item: Identifiable, Equatable, Sendable {
        var id: String { title }
        let title: String
        let detail: String
        let folders: [URL]
        let bytes: Int64
    }

    let items: [Item]
    var total: Int64 { items.reduce(0) { $0 + $1.bytes } }

    static var appSupport: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Nami", isDirectory: true)
    }
    static var caches: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Caches", isDirectory: true)
    }

    /// Walks every folder, so call it off the main thread.
    static func measure(history: URL, models: URL = QwenModelAssets.root, appSupport: URL = appSupport,
                        caches: URL = caches, bundleID: String? = Bundle.main.bundleIdentifier) -> StorageUsage {
        let fileManager = FileManager.default
        // Models and history usually live inside the app folder; count them once.
        let separate = Set([models, history].map { $0.standardizedFileURL.path })
        let other = ((try? fileManager.contentsOfDirectory(at: appSupport, includingPropertiesForKeys: nil)) ?? [])
            .filter { !separate.contains($0.standardizedFileURL.path) }
        // The app's own cache folder, plus the folders Nami's tools and system frameworks create for it.
        let cacheFolders = ((try? fileManager.contentsOfDirectory(at: caches, includingPropertiesForKeys: nil)) ?? [])
            .filter { url in
                let name = url.lastPathComponent.lowercased()
                return name == bundleID?.lowercased() || name == "nami" || name.hasPrefix("nami-") || name.hasPrefix("local.nami.")
            }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        return StorageUsage(items: [
            Item(title: "Models", detail: "Downloaded transcription and language models", folders: [models], bytes: size(of: [models])),
            Item(title: "Recording history", detail: "Recordings and transcripts", folders: [history], bytes: size(of: [history])),
            Item(title: "Other app data", detail: "Settings, snippets, actions, and debugging data", folders: [appSupport], bytes: size(of: other)),
            Item(title: "Caches", detail: "Compiled model and download caches", folders: cacheFolders, bytes: size(of: cacheFolders)),
        ])
    }

    /// Space on disk, including hidden files and package contents.
    static func size(of urls: [URL]) -> Int64 {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .totalFileAllocatedSizeKey, .fileAllocatedSizeKey]
        func fileSize(_ url: URL) -> Int64 {
            guard let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true else { return 0 }
            return Int64(values.totalFileAllocatedSize ?? values.fileAllocatedSize ?? 0)
        }
        return urls.reduce(Int64(0)) { total, url in
            guard let files = FileManager.default.enumerator(at: url, includingPropertiesForKeys: Array(keys)) else {
                return total + fileSize(url)
            }
            return files.reduce(total + fileSize(url)) { sum, item in sum + ((item as? URL).map(fileSize) ?? 0) }
        }
    }
}
