import Foundation
import Testing
import NamiCore
@testable import NamiStudio

@MainActor private final class SyncHarness {
    let directory: URL
    let stub: EmberStub
    private(set) var library: LabsLibrary!

    init(stub: EmberStub = EmberStub()) {
        self.stub = stub
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("nami-labs-sync-" + UUID().uuidString)
        library = make()
    }

    private func make() -> LabsLibrary {
        LabsLibrary(directory: directory, environment: LabsEnvironment(focusedField: { FocusedField() }, random: { 1 },
                                                                       sync: stub.environment()))
    }

    var sync: LabsSync { library.sync }

    @discardableResult
    func store(_ status: TrainingClip.Status = .confirmed, speaker: String = "Oleg", language: String = "en",
               raw: String = "please call dolphin at noon", duration: Double = 3) throws -> TrainingClip {
        var clip = TrainingClip(date: Date(timeIntervalSince1970: 1_790_000_000 + Double(library.clips.count)), duration: duration,
                                speaker: speaker, language: language, appBundleID: "com.apple.MobileSMS", engine: "fast",
                                rawTranscript: raw, insertedText: "Please call Dolphin at noon.")
        switch status {
        case .flagged: clip.finish(.edited("Please call Delphine at one."), spotCheck: false)
        default: clip.finish(.notObserved, spotCheck: false); clip.status = status
        }
        try LabsStore.write(clip, samples: Array(repeating: 0.25, count: 1_600), in: library.clipsDirectory)
        return clip
    }

    func start(server: String? = nil) async {
        await library.load()
        library.configureSync(active: true, server: server ?? stub.base)
        await library.settle()
    }

    func relaunch(forgetting: Bool = false) async {
        await library.settle()
        if forgetting { try? FileManager.default.removeItem(at: directory.appendingPathComponent("sync.json")) }
        library = make()
    }

    func retry() async {
        sync.retryNow()
        await library.settle()
    }

    deinit { try? FileManager.default.removeItem(at: directory) }
}

private let contractKeys: Set<String> = ["clipId", "createdAt", "durationSec", "speaker", "language", "app", "text", "source",
                                         "status", "device", "naniVersion"]

@Test @MainActor func syncUploadsEachClipWithItsMetaAndAudio() async throws {
    let harness = SyncHarness()
    let confirmed = try harness.store(.confirmed)
    let flagged = try harness.store(.flagged, speaker: "Oleg", language: "fr")
    await harness.start()

    let stub = harness.stub
    #expect(stub.clips.count == 2)
    let stored = try #require(stub.clip(confirmed.id))
    #expect(stored.meta == LabsClipMeta(clip: confirmed, device: "Test Mac", version: "9.9"))
    #expect(stored.keys == contractKeys)
    #expect(stored.contentType.hasPrefix("multipart/form-data; boundary="))
    #expect(stored.audioHeaders.contains(#"filename="\#(LabsClipMeta.serverID(confirmed.id)).wav""#))
    #expect(stored.audioHeaders.contains("Content-Type: audio/wav"))
    let wav = try Data(contentsOf: harness.library.clipsDirectory.appendingPathComponent(confirmed.id.uuidString + ".wav"))
    #expect(stored.audio == wav && stored.audio.prefix(4) == Data("RIFF".utf8))
    let waiting = try #require(stub.clip(flagged.id))
    #expect(waiting.meta.status == .needsReview && waiting.meta.source == .observed && waiting.meta.language == "fr")
    #expect(stub.log.first == "GET /api/nami/labs/clips" && stub.since == ["1970-01-01T00:00:00Z"])
    #expect(stub.count("PUT /api/nami/labs/clips/") == 2 && stub.log.last == "GET /api/nami/labs/summary")
    #expect(harness.sync.state.pending == 0 && harness.sync.problem == nil)
    #expect(harness.sync.state.summary?.clips == 2 && harness.sync.state.summary?.totalSec == 6)
    #expect(harness.sync.statusLine(now: Date()) == "Synced just now · 2 clips")
}

@Test @MainActor func offlineClipsWaitOnDiskAndCatchUpWithBackoff() async throws {
    let harness = SyncHarness()
    harness.stub.mode = .offline
    try harness.store()
    try harness.store(.reviewed)
    await harness.start()
    #expect(harness.stub.clips.isEmpty && harness.sync.state.pending == 2)
    #expect(harness.sync.problem == LabsSync.unreachable && harness.sync.retryDelay == 5)
    #expect(harness.sync.statusLine(now: Date()) == "Can’t reach Ember · 2 waiting")

    let attempts = harness.stub.log.count
    harness.library.collect(TrainingCapture(samples: Array(repeating: 0.1, count: 8_000), duration: 0.5,
                                            rawTranscript: "one more while offline", insertedText: nil, language: "en",
                                            speaker: "Oleg", engine: "fast", confidence: nil, observe: false))
    await harness.library.settle()
    #expect(harness.sync.state.pending == 3 && harness.stub.log.count == attempts)
    await harness.retry()
    #expect(harness.sync.retryDelay == 10)
    await harness.retry()
    #expect(harness.sync.retryDelay == 20 && harness.stub.clips.isEmpty)

    await harness.relaunch()
    #expect(harness.sync.state.pending == 3)
    harness.stub.mode = .online
    await harness.start()
    #expect(harness.stub.clips.count == 3 && harness.sync.state.pending == 0)
    #expect(harness.sync.problem == nil && harness.sync.retryDelay == nil)
}

@Test @MainActor func serverErrorsAreRetriedAndBadClipsBackOffAlone() async throws {
    let harness = SyncHarness()
    harness.stub.fail([503, 503])
    let good = try harness.store()
    let bad = try harness.store(.reviewed)
    harness.stub.reject(bad.id)
    await harness.start()
    #expect(harness.sync.problem == "Ember had a problem (503)" && harness.sync.retryDelay == 5)
    await harness.retry()
    #expect(harness.sync.retryDelay == 10 && harness.stub.clips.isEmpty)
    await harness.retry()
    #expect(harness.stub.clip(good.id) != nil && harness.stub.clip(bad.id) == nil)
    #expect(harness.sync.problem == nil && harness.sync.retryDelay == nil)
    let left = try #require(harness.sync.state.item(bad.id))
    #expect(left.attempts == 1 && left.notBefore != nil && harness.stub.count("GET /api/nami/labs/clips") == 3)
}

@Test @MainActor func uploadsAreIdempotentAcrossRelaunches() async throws {
    let harness = SyncHarness()
    let first = try harness.store()
    try harness.store(.reviewed)
    await harness.start()
    #expect(harness.stub.count("PUT") == 2)
    let requests = harness.stub.log.count
    await harness.library.load()
    await harness.library.settle()
    #expect(harness.stub.log.count == requests)

    await harness.relaunch(forgetting: true)
    await harness.start()
    #expect(harness.stub.count("PUT") == 2 && harness.stub.count("PATCH") == 0 && harness.stub.clips.count == 2)
    #expect(harness.sync.state.knows(first.id) && harness.sync.state.pending == 0)
}

@Test @MainActor func reviewsDiscardsAndDeleteAllReachTheServer() async throws {
    let harness = SyncHarness()
    let other = LabsClipMeta(clipId: UUID().uuidString.lowercased(), createdAt: "2026-12-01T09:00:00Z", durationSec: 4,
                             speaker: "Delphine", language: "fr", app: "net.whatsapp.WhatsApp", text: "on se voit demain",
                             source: .auto, status: .ready, device: "Delphine’s MacBook Air", naniVersion: "9.9")
    harness.stub.seed(other)
    let flagged = try harness.store(.flagged)
    let ready = try harness.store(.confirmed)
    let third = try harness.store(.unverified, speaker: "Oleg", language: "ru")
    await harness.start()
    #expect(harness.stub.clips.count == 4)
    #expect(harness.sync.state.summary?.speakerLine == "Oleg 9 s · Delphine 4 s")

    harness.library.accept(flagged.id, text: "Please call Delphine at one")
    await harness.library.settle()
    let reviewed = try #require(harness.stub.clip(flagged.id)?.meta)
    #expect(reviewed.status == .ready && reviewed.source == .reviewed && reviewed.text == "Please call Delphine at one")
    #expect(harness.stub.count("PATCH /api/nami/labs/clips/\(LabsClipMeta.serverID(flagged.id))") == 1)

    harness.library.discard(ready.id)
    await harness.library.settle()
    #expect(harness.stub.clip(ready.id)?.meta.status == .discarded)
    #expect(harness.sync.state.summary?.clips == 3)

    harness.library.deleteAll()
    await harness.library.settle()
    #expect(harness.stub.clip(flagged.id) == nil && harness.stub.clip(ready.id) == nil && harness.stub.clip(third.id) == nil)
    #expect(harness.stub.clips.keys.sorted() == [other.clipId])
    #expect(harness.stub.count("DELETE") == 3 && harness.sync.state.sentClips == 0 && harness.sync.state.pending == 0)
}

@Test @MainActor func launchReconcilesWithTheServer() async throws {
    let harness = SyncHarness()
    let lost = try harness.store()
    let drifted = try harness.store(.reviewed)
    await harness.start()
    harness.stub.drop(lost.id)
    harness.stub.edit(drifted.id, text: "changed on the server")

    await harness.relaunch()
    await harness.start()
    #expect(harness.stub.since.last == LabsSyncTime.string(harness.stub.now.addingTimeInterval(-300)))
    #expect(harness.stub.clip(drifted.id)?.meta.text == LabsClipMeta(clip: drifted, device: "Test Mac", version: "9.9")?.text)
    #expect(harness.stub.clip(lost.id) == nil && harness.stub.count("PUT") == 2)

    await harness.relaunch(forgetting: true)
    await harness.start()
    #expect(harness.stub.since.last == "1970-01-01T00:00:00Z")
    #expect(harness.stub.clip(lost.id) != nil && harness.stub.count("PUT") == 3)
}

@Test @MainActor func syncNeedsAValidServerAndAChangeStartsFresh() async throws {
    #expect(LabsSyncRequests.baseURL("ember-1.tail4eeac.ts.net")?.absoluteString == "https://ember-1.tail4eeac.ts.net")
    #expect(LabsSyncRequests.baseURL(" https://ember.test/ ")?.absoluteString == "https://ember.test")
    #expect(LabsSyncRequests.baseURL("http://100.64.0.1:8080")?.absoluteString == "http://100.64.0.1:8080")
    #expect(LabsSyncRequests.baseURL("ftp://ember.test") == nil && LabsSyncRequests.baseURL("") == nil)
    #expect(LabsSyncRequests.clipURL(URL(string: "https://ember.test")!, id: UUID(uuidString: "6F9619FF-8B86-D011-B42D-00C04FC964FF")!)
        .absoluteString == "https://ember.test/api/nami/labs/clips/6f9619ff-8b86-d011-b42d-00c04fc964ff")

    let harness = SyncHarness()
    let clip = try harness.store()
    await harness.start(server: "https://")
    #expect(!harness.sync.active && harness.sync.problem == "Check the Ember address" && harness.stub.log.isEmpty)
    await harness.start()
    #expect(harness.stub.clip(clip.id) != nil)

    let second = EmberStub()
    await harness.start(server: second.base)
    #expect(second.clip(clip.id) != nil && harness.sync.state.server == second.base)
}

@Test @MainActor func syncStaysQuietWhenSwitchedOff() async throws {
    let harness = SyncHarness()
    let clip = try harness.store()
    await harness.library.load()
    harness.library.configureSync(active: false, server: harness.stub.base)
    harness.library.accept(clip.id, text: "please call Delphine")
    harness.sync.refresh()
    await harness.library.settle()
    #expect(harness.stub.log.isEmpty && !harness.sync.active && harness.sync.statusLine(now: Date()) == nil)

    let offline = LabsLibrary(directory: harness.directory.appendingPathComponent("unavailable"), environment: .unavailable)
    offline.configureSync(active: true, server: LabsSettings.defaultServer)
    #expect(!offline.sync.active)
}
