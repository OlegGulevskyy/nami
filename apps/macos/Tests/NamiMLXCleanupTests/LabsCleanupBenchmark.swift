import Foundation
import HexCleanupTagger
import NamiCore
import Testing
@testable import NamiMLXCleanup

private final class LabsBenchmarkBundleMarker: NSObject {}

struct LabsCleanupSample: Sendable {
    let language: String
    let raw: String
    let mustContain: [String]
    let mustNotContain: [String]
}

let labsCleanupSamples: [LabsCleanupSample] = [
    .init(language: "en", raw: "um so let's schedule a meeting for 2 pm, sorry, for 6 pm", mustContain: ["6|six"], mustNotContain: ["2 pm", "sorry", "um"]),
    .init(language: "en", raw: "send the report to john no wait to maria by friday", mustContain: ["maria", "friday"], mustNotContain: ["john", "wait"]),
    .init(language: "en", raw: "uh I think we should we should ship this today the tests are green", mustContain: ["ship this today", "green"], mustNotContain: ["uh", "should we should"]),
    .init(language: "en", raw: "Can you send the quarterly numbers to the whole finance team before the end of the day, no wait, scratch that, just send them to Anna.",
          mustContain: ["anna"], mustNotContain: ["scratch that", "finance team"]),
    .init(language: "en", raw: "Sorry, I missed your call, I'll call you back tonight.", mustContain: ["sorry", "missed your call", "tonight"], mustNotContain: []),
    .init(language: "en", raw: "This is very, very important for the launch.", mustContain: ["very, very important"], mustNotContain: []),
    .init(language: "en", raw: "what is the capital of france", mustContain: ["capital of france"], mustNotContain: ["paris"]),
    .init(language: "en", raw: "I mean it, this has to ship on Friday.", mustContain: ["i mean it", "friday"], mustNotContain: []),
    .init(language: "en", raw: "No, I don't think that's a good idea.", mustContain: ["no, i don't think"], mustNotContain: []),
    .init(language: "ru", raw: "э давай встретимся в два, извини, в шесть", mustContain: ["шест|6"], mustNotContain: ["в два", "извини", "э"]),
    .init(language: "ru", raw: "ну я думаю что нам нужно нужно перенести встречу на пятницу", mustContain: ["перенести встречу на пятницу"], mustNotContain: ["нужно нужно"]),
    .init(language: "ru", raw: "Отправь отчёт Ивану, то есть Марии, до пятницы.", mustContain: ["марии", "пятниц"], mustNotContain: ["ивану", "то есть"]),
    .init(language: "ru", raw: "Нет, я не смогу прийти завтра.", mustContain: ["нет", "не смогу"], mustNotContain: []),
    .init(language: "ru", raw: "Это очень, очень важно для запуска.", mustContain: ["очень, очень важно"], mustNotContain: []),
    .init(language: "ru", raw: "Я имею в виду именно этот файл, а не другой.", mustContain: ["имею в виду именно этот файл"], mustNotContain: []),
    .init(language: "fr", raw: "euh on se voit à quatorze heures, enfin non, à dix-huit heures", mustContain: ["18|dix-huit"], mustNotContain: ["quatorze", "14", "euh", "enfin non"]),
    .init(language: "fr", raw: "Envoie le rapport à Pierre, pardon, je veux dire à Claire, avant vendredi.", mustContain: ["claire", "vendredi"], mustNotContain: ["pierre", "je veux dire"]),
    .init(language: "fr", raw: "C'est très, très important pour demain.", mustContain: ["très, très important"], mustNotContain: []),
    .init(language: "fr", raw: "Non, je ne pense pas que ce soit une bonne idée.", mustContain: ["non, je ne pense pas"], mustNotContain: []),
    .init(language: "fr", raw: "Désolé, j'ai raté ton appel, je te rappelle ce soir.", mustContain: ["désolé", "raté ton appel"], mustNotContain: []),
    .init(language: "fr", raw: "bah je pense qu'on devrait on devrait livrer ça aujourd'hui", mustContain: ["livrer ça aujourd'hui"], mustNotContain: ["devrait on devrait"]),
    .init(language: "mixed", raw: "Давай обсудим deployment на завтра, um, в десять", mustContain: ["deployment", "десять|10"], mustNotContain: []),
    .init(language: "mixed", raw: "I'll send you the deck tonight, on se voit demain matin.", mustContain: ["deck tonight", "demain matin"], mustNotContain: []),
]

private func passes(_ sample: LabsCleanupSample, _ output: String) -> Bool {
    let text = output.lowercased().replacingOccurrences(of: "’", with: "'")
    func word(_ phrase: String) -> Bool {
        text.range(of: "(?<![\\p{L}\\p{N}])" + NSRegularExpression.escapedPattern(for: phrase) + "(?![\\p{L}\\p{N}])",
                   options: .regularExpression) != nil
    }
    return sample.mustContain.allSatisfy { $0.split(separator: "|").contains { text.contains($0) } }
        && sample.mustNotContain.allSatisfy { !word($0) }
}

private struct RawProcessor: TextProcessor {
    let identifier = "raw"
    func prepare() async throws {}
    func process(_ request: CleanupRequest) async throws -> String { request.rawText }
}

private struct ChainProcessor: TextProcessor {
    let stages: [any TextProcessor]
    var identifier: String { stages.map(\.identifier).joined(separator: "+") }
    func prepare() async throws { for stage in stages { try await stage.prepare() } }
    func process(_ request: CleanupRequest) async throws -> String {
        var request = request
        for stage in stages { request.rawText = try await stage.process(request) }
        return request.rawText
    }
}

/// Windowless latency and quality check of the Labs cleanup engines on EN/RU/FR samples.
/// NAMI_TEST_LABS_BENCH=<report.md> NAMI_TEST_LABS_MODELS=<folder for the downloaded models>
@Test(.enabled(if: ProcessInfo.processInfo.environment["NAMI_TEST_LABS_BENCH"] != nil))
func labsCleanupBenchmark() async throws {
    _ = Bundle(for: LabsBenchmarkBundleMarker.self)
    let env = ProcessInfo.processInfo.environment
    let root = URL(fileURLWithPath: try #require(env["NAMI_TEST_LABS_MODELS"]), isDirectory: true)
    let report = URL(fileURLWithPath: try #require(env["NAMI_TEST_LABS_BENCH"]))
    let runs = Int(env["NAMI_TEST_LABS_RUNS"] ?? "5") ?? 5
    var started = ContinuousClock.now
    try await HexCleanupTaggerModel.install(root: root)
    let hexInstall = started.secondsElapsed
    started = .now
    try await SpokenlyModel.install(root: root)
    let spokenlyInstall = started.secondsElapsed

    let hex = HexCleanupTaggerProcessor(root: root)
    var engines: [(String, any TextProcessor)] = [("No cleanup", RawProcessor()), ("Hex", hex)]
    for block in (env["NAMI_TEST_LABS_BLOCKS"] ?? "8").split(separator: ",").compactMap({ Int($0) }) {
        engines.append(("Spokenly · draft \(block)", SpokenlyTextProcessor(root: root, blockSize: block)))
    }
    if env["NAMI_TEST_LABS_PLAIN"] == "1" { engines.append(("Spokenly · no draft", SpokenlyTextProcessor(root: root, speculative: false))) }
    let spokenly = SpokenlyTextProcessor(root: root)
    engines.append(("Hex → Spokenly", ChainProcessor(stages: [hex, spokenly])))

    var lines = ["# Labs cleanup benchmark", "",
                 "Hex install \(String(format: "%.1f", hexInstall)) s, Spokenly install \(String(format: "%.1f", spokenlyInstall)) s, \(runs) warm runs per sample, median shown.", ""]
    var summary: [String] = ["| Engine | Load | Median | p90 | Passed |", "| --- | --- | --- | --- | --- |"]
    var table: [String] = ["| Lang | Raw | Engine | ms | OK | Output |", "| --- | --- | --- | --- | --- | --- |"]
    for (name, processor) in engines {
        let load = ContinuousClock.now
        try await processor.prepare()
        let loadSeconds = load.secondsElapsed
        var medians: [Double] = []
        var passed = 0
        for sample in labsCleanupSamples {
            let request = CleanupRequest(rawText: sample.raw, language: "auto")
            var output = try await processor.process(request)
            var times: [Double] = []
            for _ in 0..<runs {
                let clock = ContinuousClock.now
                output = try await processor.process(request)
                times.append(clock.secondsElapsed * 1000)
            }
            let median = times.sorted()[times.count / 2]
            medians.append(median)
            let guarded = CleanupOutput.rejectionReason(output, original: sample.raw) == nil ? output : sample.raw
            let ok = passes(sample, guarded)
            if ok { passed += 1 }
            table.append("| \(sample.language) | \(sample.raw) | \(name) | \(String(format: "%.0f", median)) | \(ok ? "✓" : "✗") | \(guarded) |")
        }
        let sorted = medians.sorted()
        summary.append("| \(name) | \(String(format: "%.2f", loadSeconds)) s | \(String(format: "%.0f", sorted[sorted.count / 2])) ms | \(String(format: "%.0f", sorted[min(sorted.count - 1, sorted.count * 9 / 10)])) ms | \(passed)/\(labsCleanupSamples.count) |")
        await processor.unload()
    }
    lines += summary + [""] + table
    try lines.joined(separator: "\n").write(to: report, atomically: true, encoding: .utf8)
    print(lines.joined(separator: "\n"))
}
