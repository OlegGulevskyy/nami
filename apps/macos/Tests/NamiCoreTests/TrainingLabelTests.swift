import Foundation
import Testing
import NamiCore

@Test func labelWordsKeepPunctuationAsideAndCountUTF16() {
    let words = LabelText.words("“Bonjour,” ça va — très bien… C++ ok")
    #expect(words.map(\.body) == ["Bonjour", "ça", "va", "très", "bien", "C++", "ok"])
    #expect(words.map(\.key) == ["bonjour", "ça", "va", "très", "bien", "c++", "ok"])
    let text = "😀 hi"
    #expect(LabelText.words(text).first?.utf16Start == 3)
}

@Test func unchangedTextIsUnchangedEvenWithPunctuationEdits() {
    let raw = "so we meet at ten tomorrow"
    let inserted = "So we meet at ten tomorrow."
    #expect(TrainingLabel.evaluate(raw: raw, inserted: inserted, corrected: inserted) == .unchanged)
    #expect(TrainingLabel.evaluate(raw: raw, inserted: inserted, corrected: "So, we meet at ten tomorrow!") == .unchanged)
}

@Test func smallEditIsAcceptedAndMappedBackToRawForm() {
    let raw = "um I talked to dolphin about the posthog dashboard"
    let inserted = "I talked to Dolphin about the PostHog dashboard."
    let corrected = "I talked to Delphine about the PostHog dashboard."
    #expect(TrainingLabel.evaluate(raw: raw, inserted: inserted, corrected: corrected)
        == .accepted(label: "um I talked to Delphine about the posthog dashboard"))
}

@Test func mappingKeepsRawPunctuationAndFillersAroundTheFix() {
    let raw = "Okay, uh, send it to Oleg, then call Nammy."
    let inserted = "Okay, send it to Oleg, then call Nammy."
    let corrected = "Okay, send it to Oleg, then call Nami."
    #expect(TrainingLabel.mapCorrection(raw: raw, inserted: inserted, corrected: corrected)
        == "Okay, uh, send it to Oleg, then call Nami.")
}

@Test func mappingHandlesInsertionsAndDeletions() {
    let raw = "please book a table for Friday evening"
    let inserted = "Please book a table for Friday evening."
    #expect(TrainingLabel.mapCorrection(raw: raw, inserted: inserted, corrected: "Please book a small table for Friday evening.")
        == "please book a small table for Friday evening")
    #expect(TrainingLabel.mapCorrection(raw: raw, inserted: inserted, corrected: "Please book a table for evening.")
        == "please book a table for evening")
}

@Test func mappingIgnoresWordsCleanupAddedAndTheUserRemoved() {
    let raw = "we should ship it"
    let inserted = "We should definitely ship it."
    #expect(TrainingLabel.mapCorrection(raw: raw, inserted: inserted, corrected: "We should ship it.") == "we should ship it")
}

@Test func mappingGivesUpWhenCleanupRewroteTheTranscript() {
    let raw = "so basically what I wanted to say is that the build is broken again since Monday"
    let inserted = "Heads-up: CI has been failing since Monday."
    #expect(TrainingLabel.mapCorrection(raw: raw, inserted: inserted, corrected: "Heads-up: CI has been red since Monday.") == nil)
    #expect(TrainingLabel.evaluate(raw: raw, inserted: inserted, corrected: "Heads-up: CI has been red since Monday.")
        == .needsReview(suggestion: "Heads-up: CI has been red since Monday."))
}

@Test func editsAboveAQuarterOfTheWordsWaitForReview() {
    let raw = "the meeting is on Tuesday at noon with the design team"
    let inserted = "The meeting is on Tuesday at noon with the design team."
    let corrected = "The call is on Wednesday at one with the design team."
    #expect(TrainingLabel.evaluate(raw: raw, inserted: inserted, corrected: corrected)
        == .needsReview(suggestion: "the call is on Wednesday at one with the design team"))
}

@Test func exactlyAQuarterIsAccepted() {
    let raw = "one two three four five six seven eight"
    let corrected = "one too three four five six seven ate"
    #expect(TrainingLabel.evaluate(raw: raw, inserted: raw, corrected: corrected) == .accepted(label: corrected))
}

@Test func wholesaleRewritesAreNotLabels() {
    let raw = "let us grab lunch on Friday near the office"
    let inserted = "Let's grab lunch on Friday near the office."
    #expect(TrainingLabel.evaluate(raw: raw, inserted: inserted, corrected: "Can't make it this week, sorry!") == .rewrite)
    #expect(TrainingLabel.evaluate(raw: raw, inserted: inserted, corrected: "") == .rewrite)
}

@Test func aSingleFixInAShortDictationIsReviewedNotDropped() {
    #expect(TrainingLabel.evaluate(raw: "Dolphin", inserted: "Dolphin", corrected: "Delphine")
        == .needsReview(suggestion: "Delphine"))
    #expect(TrainingLabel.evaluate(raw: "call Dolphin now", inserted: "Call Dolphin now.", corrected: "Call Delphine now.")
        == .needsReview(suggestion: "call Delphine now"))
}

@Test func wordAlignmentProducesEditsInOrder() {
    let steps = WordAlignment.align(["a", "b", "c"], ["a", "x", "c", "d"])
    #expect(steps == [.equal(0, 0), .substitute(1, 1), .equal(2, 2), .insert(3)])
    #expect(WordAlignment.distance(["a", "b"], []) == 2)
    #expect(WordAlignment.distance([], []) == 0)
}

@Test func spanIsFoundAmongOtherTextAndFollowsSmallEdits() {
    let inserted = "Let's meet at ten tomorrow."
    let field = "Hi Anna,\nLet's meet at eleven tomorrow. Bring the slides.\nOleg"
    let span = try! #require(SpanLocator.locate(inserted, in: field))
    #expect(span.text == "Let's meet at eleven tomorrow.")
    #expect(span.distance == 1)
    let start = (field as NSString).range(of: "Let's").location
    #expect(span.utf16Start == start)
}

@Test func spanIgnoresTextTypedRightAfterIt() {
    let span = SpanLocator.locate("Sounds good to me", in: "Sounds good to me, see you there!")
    #expect(span?.text == "Sounds good to me,")
}

@Test func spanPrefersTheOccurrenceNearTheCursor() {
    let field = "ok thanks. Later: ok thanks."
    let near = try! #require(SpanLocator.locate("ok thanks", in: field, near: 18))
    #expect(near.utf16Start == 18)
    let first = try! #require(SpanLocator.locate("ok thanks", in: field, near: 0))
    #expect(first.utf16Start == 0)
}

@Test func spanIsMissingWhenTheTextWasRewrittenOrRemoved() {
    #expect(SpanLocator.locate("Let's meet at ten tomorrow", in: "Totally different words in this field now") == nil)
    #expect(SpanLocator.locate("Let's meet", in: "") == nil)
    #expect(SpanLocator.locate("", in: "anything") == nil)
}

@Test func watchFollowsEditsUntilFocusLeaves() {
    var watch = CorrectionWatch(inserted: "Call Dolphin at noon.")
    #expect(watch.observe(FieldReading(value: "Call Dolphin at noon.", cursor: 21)) == nil)
    #expect(watch.observe(FieldReading(value: "Call Delphine at noon.")) == nil)
    #expect(watch.observe(FieldReading(value: "Call Delphine at noon.", focused: false)) == .edited("Call Delphine at noon."))
}

@Test func watchKeepsTheLastTextWhenAChatFieldIsSentAndCleared() {
    var watch = CorrectionWatch(inserted: "On my way")
    #expect(watch.observe(FieldReading(value: "On my way")) == nil)
    #expect(watch.observe(FieldReading(value: "On my way!!")) == nil)
    #expect(watch.observe(FieldReading(value: "")) == .edited("On my way!!"))
}

@Test func watchKeepsTheLastTextWhenTheFieldGoesAway() {
    var watch = CorrectionWatch(inserted: "See you soon")
    _ = watch.observe(FieldReading(value: "See you soon"))
    #expect(watch.observe(FieldReading(value: nil, alive: false)) == .edited("See you soon"))
}

@Test func watchWaitsForThePasteThenGivesUp() {
    var watch = CorrectionWatch(inserted: "Hello there", graceReadings: 3)
    #expect(watch.observe(FieldReading(value: "")) == nil)
    #expect(watch.observe(FieldReading(value: "")) == nil)
    #expect(watch.observe(FieldReading(value: "")) == .unreadable)
    var unreadable = CorrectionWatch(inserted: "Hello there")
    #expect(unreadable.observe(FieldReading(value: nil)) == .unreadable)
}

@Test func watchReportsARewriteAsLost() {
    var watch = CorrectionWatch(inserted: "We could try the new place on Friday")
    _ = watch.observe(FieldReading(value: "We could try the new place on Friday"))
    #expect(watch.observe(FieldReading(value: "Nope, forget it. Maybe next month instead")) == nil)
    #expect(watch.observe(FieldReading(value: "Nope, forget it. Maybe next month instead", focused: false)) == .lost)
}

@Test func watchTimeoutReadsTheFieldOnceMore() {
    var watch = CorrectionWatch(inserted: "Ship it today")
    _ = watch.observe(FieldReading(value: "Ship it today"))
    #expect(watch.timedOut(FieldReading(value: "Ship it tonight")) == .edited("Ship it tonight"))
    #expect(watch.timedOut(FieldReading(value: "")) == .edited("Ship it today"))
    #expect(watch.timedOut(FieldReading(value: "Something unrelated entirely here and there")) == .lost)
    #expect(watch.timedOut(nil) == .edited("Ship it today"))
    #expect(CorrectionWatch(inserted: "x y").timedOut(FieldReading(value: "x y")) == .unreadable)
}

private func clip(raw: String = "call dolphin at noon", inserted: String? = "Call Dolphin at noon.",
                  confidence: RecognitionConfidence? = nil, duration: Double = 4) -> TrainingClip {
    TrainingClip(duration: duration, speaker: "Oleg", language: "en", appBundleID: "com.tinyspeck.slackmacgap",
                 engine: "fast", rawTranscript: raw, insertedText: inserted, confidence: confidence)
}

@Test func finishedClipsTakeTheirLabelFromTheObservation() {
    var corrected = clip(raw: "please call dolphin at noon today", inserted: "Please call Dolphin at noon today.")
    corrected.finish(.edited("Please call Delphine at noon today."), spotCheck: false)
    #expect(corrected.status == .corrected)
    #expect(corrected.label == "please call Delphine at noon today")
    #expect(corrected.source == "auto" && corrected.exportable)

    var confirmed = clip()
    confirmed.finish(.edited("Call Dolphin at noon."), spotCheck: false)
    #expect(confirmed.status == .confirmed && confirmed.label == "call dolphin at noon")

    var big = clip(raw: "the meeting is on Tuesday at noon with the design team",
                   inserted: "The meeting is on Tuesday at noon with the design team.")
    big.finish(.edited("The call is on Wednesday at one with the design team."), spotCheck: false)
    #expect(big.status == .flagged && big.flags == [.bigCorrection])
    #expect(big.reviewText == "the call is on Wednesday at one with the design team")
    #expect(big.label == "the meeting is on Tuesday at noon with the design team")
    #expect(!big.exportable)

    for outcome in [ObservationOutcome.notObserved, .unreadable, .lost, .edited("Something else entirely, not this")] {
        var plain = clip(raw: "let us grab lunch on Friday near the office", inserted: "Let's grab lunch on Friday near the office.")
        plain.finish(outcome, spotCheck: false)
        #expect(plain.status == .unverified)
        #expect(plain.label == "let us grab lunch on Friday near the office")
    }
}

@Test func lowConfidenceAndSpotChecksAreFlagged() {
    let unsure = RecognitionConfidence(overall: 0.93, words: [.init(text: "Delphine", confidence: 0.31), .init(text: "at", confidence: 0.99)])
    #expect(unsure.isLow && unsure.uncertainWords == ["Delphine"])
    var low = clip(confidence: unsure)
    low.finish(.notObserved, spotCheck: false)
    #expect(low.status == .flagged && low.flags == [.lowConfidence])
    #expect(low.uncertainWords == ["Delphine"])

    var fixed = clip(raw: "please call dolphin at noon today", inserted: "Please call Dolphin at noon today.", confidence: unsure)
    fixed.finish(.edited("Please call Delphine at noon today."), spotCheck: false)
    #expect(fixed.status == .corrected && fixed.flags.isEmpty)

    var sampled = clip()
    sampled.finish(.notObserved, spotCheck: true)
    #expect(sampled.status == .flagged && sampled.flags == [.spotCheck])

    var reviewed = sampled
    reviewed.accept("  Call   Delphine at noon. ")
    #expect(reviewed.status == .reviewed && reviewed.label == "Call Delphine at noon." && reviewed.source == "reviewed")
    #expect(reviewed.exportable)
}

@Test func clipsRoundTripThroughJSON() throws {
    var original = clip(confidence: RecognitionConfidence(overall: 0.6, words: []))
    original.finish(.notObserved, spotCheck: false)
    let decoded = try JSONDecoder().decode(TrainingClip.self, from: JSONEncoder().encode(original))
    #expect(decoded == original)
}

@Test func summaryAddsUpSpeakersAndLanguages() {
    let clips = [
        TrainingClip(duration: 6_600, speaker: "Oleg", language: "en", appBundleID: nil, engine: "fast", rawTranscript: "a", insertedText: nil),
        TrainingClip(duration: 4_920, speaker: "Delphine", language: "fr", appBundleID: nil, engine: "fast", rawTranscript: "b", insertedText: nil),
        TrainingClip(duration: 30, speaker: "Oleg", language: "ru", appBundleID: nil, engine: "fast", rawTranscript: "c", insertedText: nil),
    ]
    let summary = TrainingSummary(clips)
    #expect(TrainingDuration.text(summary.seconds) == "3 h 12")
    #expect(summary.speakerLine == "Oleg 1 h 50 · Delphine 1 h 22")
    #expect(summary.languageLine == "EN 1 h 50 · FR 1 h 22 · RU 30 s")
    #expect(summary.clips == 3 && summary.exportableClips == 0 && summary.waiting == 0)
    #expect(TrainingDuration.text(0) == "0 s" && TrainingDuration.text(59.6) == "1 min" && TrainingDuration.text(3_600) == "1 h 00")
    #expect(TrainingDuration.clock(7.4) == "0:07" && TrainingDuration.clock(75) == "1:15")
}

@Test func manifestLinesAreNeMoJSON() throws {
    var reviewed = clip(duration: 3.4567)
    reviewed.accept("Il a dit « bonjour » à C:\\temp/éè\n\"ok\"")
    let line = DatasetManifest.line(for: reviewed, audioPath: "audio/\(reviewed.id.uuidString).wav")
    #expect(line.hasPrefix("{\"audio_filepath\": \"audio/"))
    #expect(!line.contains("\n"))
    let object = try #require(try JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
    #expect(object["audio_filepath"] as? String == "audio/\(reviewed.id.uuidString).wav")
    #expect(object["duration"] as? Double == 3.457)
    #expect(object["text"] as? String == "Il a dit « bonjour » à C:\\temp/éè \"ok\"")
    #expect(object["speaker"] as? String == "Oleg")
    #expect(object["language"] as? String == "en")
    #expect(object["source"] as? String == "reviewed")
}
