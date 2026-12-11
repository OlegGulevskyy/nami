import Foundation
import NamiCore
import Testing
@testable import NamiMLXCleanup

private final class FakeHub: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let name = request.url?.lastPathComponent ?? ""
        let size = SpokenlyModel.files.first { $0.name == name }.map { Int($0.bytes) } ?? 0
        client?.urlProtocol(self, didReceive: HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil,
                                                              headerFields: ["Content-Length": "\(size)"])!,
                            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(repeating: 0x20, count: size))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@Test func spokenlyPromptFollowsTheModelCard() {
    #expect(SpokenlyPrompt.text("um send it to anna") == "text: um send it to anna\nout:")
    #expect(SpokenlyPrompt.text("send it", app: "Slack", site: "github.com\n", tone: "")
        == "app: Slack\nsite: github.com\ntext: send it\nout:")
    var request = CleanupRequest(rawText: "call dolphin", language: "en")
    request.screenContext = ScreenContext(appName: "Mail")
    #expect(SpokenlyPrompt.text(for: request) == "app: Mail\ntext: call dolphin\nout:")
}

@Test func spokenlyRejectsADownloadThatFailsItsChecksum() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("nami-spokenly-" + UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [FakeHub.self]
    let session = URLSession(configuration: configuration)
    await #expect(throws: FileDownload.Failure.checksum) { try await SpokenlyModel.install(root: root, session: session) }
    #expect(!SpokenlyModel.isInstalled(root: root))
    #expect(!FileManager.default.fileExists(atPath: SpokenlyModel.folder(root: root).path))
    let staged = (try? FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(".spokenly-download").path)) ?? []
    #expect(staged.isEmpty)
    await #expect(throws: CleanupFailure.self) { try await SpokenlyTextProcessor(root: root).prepare() }
    try SpokenlyModel.remove(root: root)
    #expect(!FileManager.default.fileExists(atPath: root.appendingPathComponent(".spokenly-download").path))
}
