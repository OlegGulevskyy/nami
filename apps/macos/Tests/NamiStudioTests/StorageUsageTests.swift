import Foundation
import Testing
@testable import NamiStudio

@Test func storageUsageCountsEachFolderOnceAndFindsNamiCaches() throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("nami-storage-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let app = root.appendingPathComponent("Nami"), caches = root.appendingPathComponent("Caches")
    func write(_ path: String, in folder: URL, bytes: Int) throws {
        let url = folder.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: url)
    }
    try write("Models/model.bin", in: app, bytes: 40_000)
    try write("History/one.wav", in: app, bytes: 20_000)
    try write("nami.json", in: app, bytes: 10)
    try write("local.nami.studio/.hidden/cache.bin", in: caches, bytes: 30_000)
    try write("nami-lab/state.json", in: caches, bytes: 10)
    try write("com.other.app/cache.bin", in: caches, bytes: 90_000)

    let usage = StorageUsage.measure(history: app.appendingPathComponent("History"), models: app.appendingPathComponent("Models"),
                                     appSupport: app, caches: caches, bundleID: "local.nami.studio")
    let bytes = Dictionary(uniqueKeysWithValues: usage.items.map { ($0.title, $0.bytes) })

    #expect(bytes["Models"]! >= 40_000 && bytes["Models"]! < 60_000)
    #expect(bytes["Recording history"]! >= 20_000 && bytes["Recording history"]! < 40_000)
    #expect(bytes["Other app data"]! < 20_000)
    #expect(bytes["Caches"]! >= 30_000 && bytes["Caches"]! < 60_000)
    #expect(usage.items.first { $0.title == "Caches" }?.folders.map(\.lastPathComponent) == ["local.nami.studio", "nami-lab"])
    #expect(usage.total == usage.items.reduce(0) { $0 + $1.bytes })
}
