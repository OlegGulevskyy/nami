import Foundation
import Testing
@testable import NamiCore

private func clip(_ status: TrainingClip.Status = .confirmed, raw: String = "please call dolphin at noon",
                  date: Date = Date(timeIntervalSince1970: 1_780_000_000)) -> TrainingClip {
    var clip = TrainingClip(date: date, duration: 2.34567, speaker: "Oleg", language: "en", appBundleID: "com.apple.MobileSMS",
                            engine: "fast", rawTranscript: raw, insertedText: "Please call Dolphin at noon.")
    clip.status = status
    return clip
}

private func meta(_ clip: TrainingClip, discarded: Bool = false) -> LabsClipMeta {
    LabsClipMeta(clip: clip, device: "Oleg’s MacBook Pro", version: "1.4.5", discarded: discarded)!
}

@Test func clipMetaFollowsTheServerContract() throws {
    let confirmed = clip()
    let value = meta(confirmed)
    #expect(value.clipId == confirmed.id.uuidString.lowercased())
    #expect(value.createdAt == "2026-05-28T20:26:40Z")
    #expect(value.durationSec == 2.346 && value.app == "com.apple.MobileSMS" && value.speaker == "Oleg" && value.language == "en")
    #expect(value.text == "please call dolphin at noon" && value.source == .observed && value.status == .ready)
    #expect(value.device == "Oleg’s MacBook Pro" && value.naniVersion == "1.4.5")
    let json = try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any]
    #expect(Set(json?.keys.map { $0 } ?? []) == ["clipId", "createdAt", "durationSec", "speaker", "language", "app", "text",
                                                  "source", "status", "device", "naniVersion"])
    #expect(json?["status"] as? String == "ready")

    var flagged = clip(.unverified)
    flagged.finish(.edited("Please call Delphine at one."), spotCheck: false)
    #expect(flagged.status == .flagged)
    #expect(meta(flagged).status == .needsReview && meta(flagged).source == .observed && meta(flagged).text == flagged.reviewText)
    var spot = clip(.unverified)
    spot.finish(.notObserved, spotCheck: true)
    #expect(meta(spot).status == .needsReview && meta(spot).source == .auto)
    #expect(meta(clip(.unverified)).source == .auto && meta(clip(.corrected)).source == .observed)
    var reviewed = flagged
    reviewed.accept("Please call Delphine at one")
    #expect(meta(reviewed).status == .ready && meta(reviewed).source == .reviewed && meta(reviewed).text == "Please call Delphine at one")
    #expect(meta(reviewed, discarded: true).status == .discarded)
    let encoded = String(decoding: try JSONEncoder().encode(meta(spot)), as: UTF8.self)
    #expect(encoded.contains(#""status":"needs_review""#))
    #expect(LabsClipMeta(clip: clip(.observing), device: "Mac", version: "1") == nil)
}

@Test func queueCoalescesChangesPerClip() {
    var state = LabsSyncState(server: "https://ember.test")
    let first = clip(), id = first.id
    state.record(meta(first), id: id)
    state.record(meta(first), id: id)
    #expect(state.items.map(\.kind) == [.put])
    var changed = first
    changed.accept("please call Delphine at noon")
    state.record(meta(changed), id: id)
    #expect(state.items.count == 1 && state.items[0].kind == .put && state.items[0].meta?.text == "please call Delphine at noon")
    state.remove(id)
    #expect(state.items.isEmpty)

    state.record(meta(first), id: id)
    state.inFlight = id
    let sending = state.items[0]
    state.remove(id)
    #expect(state.items.map(\.kind) == [.delete])
    state.complete(sending, .done, at: Date(), jitter: 0.5)
    #expect(state.items.map(\.kind) == [.delete] && state.knows(id))
    state.complete(state.items[0], .done, at: Date(), jitter: 0.5)
    #expect(state.items.isEmpty && !state.knows(id))
}

@Test func changesDuringAnUploadBecomeAPatch() {
    var state = LabsSyncState(server: "https://ember.test")
    let first = clip(), id = first.id
    state.record(meta(first), id: id)
    state.inFlight = id
    let sending = state.items[0]
    var reviewed = first
    reviewed.accept("please call Delphine")
    state.record(meta(reviewed), id: id)
    state.complete(sending, .done, at: Date(), jitter: 0.5)
    #expect(state.items.map(\.kind) == [.patch] && state.items[0].meta?.source == .reviewed)
    state.complete(state.items[0], .done, at: Date(), jitter: 0.5)
    #expect(state.items.isEmpty)
    state.record(meta(reviewed), id: id)
    #expect(state.items.isEmpty)

    state.discard(meta(reviewed, discarded: true), id: id)
    #expect(state.items.map(\.kind) == [.patch] && state.items[0].meta?.status == .discarded)
    let unsent = clip()
    state.record(meta(unsent), id: unsent.id)
    state.discard(meta(unsent, discarded: true), id: unsent.id)
    #expect(state.items.map(\.id) == [id])
}

@Test func failedRequestsBackOffAndGiveUp() {
    var state = LabsSyncState(server: "https://ember.test")
    let first = clip(), second = clip()
    let now = Date(timeIntervalSince1970: 1_000)
    state.record(meta(first), id: first.id)
    state.record(meta(second), id: second.id)
    state.complete(state.items[0], .unavailable("offline"), at: now, jitter: 0.5)
    #expect(state.items.map(\.id) == [first.id, second.id] && state.items[0].attempts == 0)
    state.complete(state.items[0], .rejected("422"), at: now, jitter: 0.5)
    #expect(state.items.map(\.id) == [second.id, first.id])
    #expect(state.items[1].attempts == 1 && state.items[1].notBefore == now.addingTimeInterval(5))
    #expect(state.next(at: now)?.id == second.id && state.nextRetry == now.addingTimeInterval(5))
    state.complete(state.items[0], .done, at: now, jitter: 0.5)
    #expect(state.next(at: now) == nil && state.next(at: now.addingTimeInterval(5))?.id == first.id)
    for _ in 1..<LabsSyncState.maximumAttempts { state.complete(state.items[0], .rejected("422"), at: now, jitter: 0.5) }
    #expect(state.items.isEmpty && !state.knows(first.id) && state.knows(second.id))

    #expect(LabsSyncBackoff.delay(attempt: 1, jitter: 0.5) == 5)
    #expect(LabsSyncBackoff.delay(attempt: 2, jitter: 0.5) == 10)
    #expect(LabsSyncBackoff.delay(attempt: 4, jitter: 0.5) == 40)
    #expect(LabsSyncBackoff.delay(attempt: 30, jitter: 0.5) == 300)
    #expect(LabsSyncBackoff.delay(attempt: 1, jitter: 0) == 4 && LabsSyncBackoff.delay(attempt: 1, jitter: 1) == 6)
}

@Test func missingClipsAreUploadedAgainAndMissingDeletesAreDone() {
    var state = LabsSyncState(server: "https://ember.test")
    let first = clip(), id = first.id
    state.record(meta(first), id: id)
    state.complete(state.items[0], .done, at: Date(), jitter: 0.5)
    var reviewed = first
    reviewed.accept("please call Delphine")
    state.record(meta(reviewed), id: id)
    #expect(state.items.map(\.kind) == [.patch])
    state.complete(state.items[0], .missing, at: Date(), jitter: 0.5)
    #expect(state.items.map(\.kind) == [.put] && !state.knows(id))
    state.complete(state.items[0], .done, at: Date(), jitter: 0.5)
    state.remove(id)
    state.complete(state.items[0], .missing, at: Date(), jitter: 0.5)
    #expect(state.items.isEmpty && !state.knows(id))
}

@Test func deleteAllRemovesEverythingThisMacSent() {
    var state = LabsSyncState(server: "https://ember.test")
    let sent = clip(), discarded = clip(), unsent = clip()
    for value in [sent, discarded] {
        state.record(meta(value), id: value.id)
        state.complete(state.items[0], .done, at: Date(), jitter: 0.5)
    }
    state.discard(meta(discarded, discarded: true), id: discarded.id)
    state.complete(state.items[0], .done, at: Date(), jitter: 0.5)
    state.record(meta(unsent), id: unsent.id)
    state.removeAll()
    #expect(Set(state.items.map(\.id)) == [sent.id, discarded.id] && state.items.allSatisfy { $0.kind == .delete })
}

@Test func reconcilingFixesWhatTheServerLostOrChanged() {
    var state = LabsSyncState(server: "https://ember.test")
    let kept = clip(), lost = clip(), drifted = clip(), never = clip()
    for value in [kept, lost, drifted] {
        state.record(meta(value), id: value.id)
        state.complete(state.items[0], .done, at: Date(), jitter: 0.5)
    }
    let local = Dictionary(uniqueKeysWithValues: [kept, lost, drifted, never].map { ($0.id, meta($0)) })
    func remote(_ value: TrainingClip, text: String? = nil) -> LabsRemoteClip {
        let m = meta(value)
        return LabsRemoteClip(clipId: m.clipId, text: text ?? m.text, status: m.status.rawValue, source: m.source.rawValue,
                              speaker: m.speaker, language: m.language, device: m.device)
    }
    let other = LabsRemoteClip(clipId: UUID().uuidString.lowercased(), text: "bonjour", status: "ready", source: "auto",
                               speaker: "Delphine", language: "fr", device: "Delphine’s MacBook Air")
    var incremental = state
    incremental.reconcile(local: local, listing: [remote(drifted, text: "edited elsewhere"), other], full: false)
    #expect(incremental.items.map(\.id) == [drifted.id] && incremental.items[0].kind == .patch)

    state.reconcile(local: local, listing: [remote(kept), remote(drifted, text: "edited elsewhere"), other], full: true)
    #expect(state.item(kept.id) == nil)
    #expect(state.item(lost.id)?.kind == .put && state.item(drifted.id)?.kind == .patch && state.item(never.id)?.kind == .put)
    #expect(state.items.count == 3)

    var deleted = LabsSyncState(server: "https://ember.test")
    deleted.record(meta(kept), id: kept.id)
    deleted.complete(deleted.items[0], .done, at: Date(), jitter: 0.5)
    var tombstone = remote(kept)
    tombstone.deleted = true
    deleted.reconcile(local: [kept.id: meta(kept)], listing: [tombstone], full: false)
    #expect(deleted.items.map(\.kind) == [.put])
}

@Test func syncStateSurvivesARelaunch() throws {
    var state = LabsSyncState(server: "https://ember.test")
    let first = clip()
    state.record(meta(first), id: first.id)
    state.inFlight = first.id
    state.reconciledAt = Date(timeIntervalSince1970: 1_780_000_000)
    state.summary = LabsServerSummary(totalSec: 60, bySpeaker: [TrainingShare(name: "Oleg", seconds: 60)],
                                      byLanguage: [TrainingShare(name: "en", seconds: 60)], clips: 1, readyClips: 1)
    let encoder = JSONEncoder(), decoder = JSONDecoder()
    encoder.dateEncodingStrategy = .iso8601
    decoder.dateDecodingStrategy = .iso8601
    var restored = try decoder.decode(LabsSyncState.self, from: encoder.encode(state))
    #expect(restored.inFlight == nil)
    restored.inFlight = first.id
    #expect(restored == state)
}

@Test func serverSummaryAndListingDecodeFlexibly() throws {
    let summary = try JSONDecoder().decode(LabsServerSummary.self, from: Data(#"""
    {"totalSec": 11520, "bySpeaker": {"Oleg": 6600, "Delphine": 4920},
     "byLanguage": [{"language": "en", "totalSec": 7260}, {"language": "fr", "sec": 3480}, {"language": "ru", "seconds": 780}],
     "bySpeakerLanguage": {"Oleg": {"en": 5820}}, "clips": 214, "readyClips": 201, "lastSyncAt": "2026-12-09T10:15:30.123Z"}
    """#.utf8))
    #expect(summary.totalSec == 11_520 && summary.clips == 214 && summary.readyClips == 201)
    #expect(summary.speakerLine == "Oleg 1 h 50 · Delphine 1 h 22")
    #expect(summary.languageLine == "EN 2 h 01 · FR 58 min · RU 13 min")
    #expect(summary.lastSyncAt == LabsSyncTime.date("2026-12-09T10:15:30.123Z") && summary.lastSyncAt != nil)
    let sparse = try JSONDecoder().decode(LabsServerSummary.self, from: Data(#"{"bySpeaker": [{"speaker": "Oleg", "totalSec": 30}]}"#.utf8))
    #expect(sparse.totalSec == 30 && sparse.clips == 0 && sparse.byLanguage.isEmpty)
    let roundTrip = try JSONDecoder().decode(LabsServerSummary.self, from: JSONEncoder().encode(summary))
    #expect(roundTrip == summary)

    let listing = try JSONDecoder().decode(LabsRemoteListing.self, from: Data(#"""
    {"clips": [{"clipId": "a", "text": "hi", "status": "ready"}, {"nope": 1}, {"id": "b", "deleted": true, "hasAudio": false}],
     "serverTime": "2026-12-09T10:00:00Z"}
    """#.utf8))
    #expect(listing.clips.map(\.clipId) == ["a", "b"] && listing.clips[1].deleted && !listing.clips[1].hasAudio)
    #expect(listing.clips[0].hasAudio && !listing.clips[0].deleted)
    #expect(listing.serverTime == LabsSyncTime.date("2026-12-09T10:00:00Z"))
    let bare = try JSONDecoder().decode(LabsRemoteListing.self, from: Data(#"[{"clipId": "c"}]"#.utf8))
    #expect(bare.clips.map(\.clipId) == ["c"] && bare.serverTime == nil)

    let sent = meta(clip(.reviewed))
    var measured = sent
    measured.durationSec = 2.29
    let echoed = try JSONDecoder().decode(LabsRemoteListing.self, from: Data("[\(String(decoding: try JSONEncoder().encode(measured), as: UTF8.self))]".utf8))
    #expect(echoed.clips.map(\.clipId) == [sent.clipId] && echoed.clips[0].fingerprint == sent.fingerprint)
    var state = LabsSyncState(server: "https://ember.test")
    let id = try #require(UUID(uuidString: sent.clipId))
    state.record(sent, id: id)
    state.complete(state.items[0], .done, at: Date(), jitter: 0.5)
    state.reconcile(local: [id: sent], listing: echoed.clips, full: true)
    #expect(state.items.isEmpty && state.knows(id))
}

@Test func syncStatusLineReadsCalmly() {
    let now = Date(timeIntervalSince1970: 10_000)
    #expect(LabsSyncStatusText.line(syncing: false, problem: nil, pending: 0, syncedAt: now.addingTimeInterval(-120),
                                    serverClips: 214, now: now) == "Synced 2 min ago · 214 clips")
    #expect(LabsSyncStatusText.line(syncing: false, problem: nil, pending: 3, syncedAt: now.addingTimeInterval(-20),
                                    serverClips: 1, now: now) == "Synced just now · 1 clip · 3 waiting")
    #expect(LabsSyncStatusText.line(syncing: true, problem: nil, pending: 12, syncedAt: nil, serverClips: nil, now: now)
            == "Syncing · 12 to send")
    #expect(LabsSyncStatusText.line(syncing: false, problem: "Can’t reach Ember", pending: 12, syncedAt: now, serverClips: 5, now: now)
            == "Can’t reach Ember · 12 waiting")
    #expect(LabsSyncStatusText.line(syncing: false, problem: nil, pending: 2, syncedAt: nil, serverClips: nil, now: now)
            == "Waiting to sync · 2 to send")
    #expect(LabsSyncStatusText.ago(now.addingTimeInterval(-7_300), now: now) == "2 h ago")
    #expect(LabsSyncStatusText.ago(now.addingTimeInterval(-200_000), now: now) == "2 d ago")
}
