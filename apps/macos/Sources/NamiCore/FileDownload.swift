import CryptoKit
import Foundation

/// A resumable download into a file that reports progress as bytes arrive.
public enum FileDownload {
    public enum Failure: Error, LocalizedError, Equatable {
        case http(Int), size(got: Int64, expected: Int64), checksum

        public var errorDescription: String? {
            switch self {
            case .http(let status): "The download failed with HTTP \(status). Try again."
            case .size: "The download was incomplete. Try again."
            case .checksum: "The downloaded file didn't match its checksum. Try again."
            }
        }
    }

    public static func fetch(_ url: URL, to file: URL, session: URLSession = .shared,
                             progress: @escaping @Sendable (Int64) -> Void = { _ in }) async throws {
        let offset = size(of: file) ?? 0
        var request = URLRequest(url: url)
        if offset > 0 { request.setValue("bytes=\(offset)-", forHTTPHeaderField: "Range") }
        try await Writer(url: file, offset: offset, progress: progress).run(request, session: session)
    }

    public static func verify(_ file: URL, bytes: Int64, sha256 expected: String) throws {
        let got = size(of: file) ?? 0
        guard got == bytes else { throw Failure.size(got: got, expected: bytes) }
        guard try sha256(of: file) == expected else { throw Failure.checksum }
    }

    public static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    public static func size(of url: URL) -> Int64? {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.int64Value
    }

    private final class Writer: NSObject, URLSessionDataDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let url: URL
        private let offset: Int64
        private let progress: @Sendable (Int64) -> Void
        private var handle: FileHandle?
        private var written: Int64 = 0
        private var failure: Error?
        private var continuation: CheckedContinuation<Void, Error>?

        init(url: URL, offset: Int64, progress: @escaping @Sendable (Int64) -> Void) {
            self.url = url
            self.offset = offset
            self.progress = progress
            if !FileManager.default.fileExists(atPath: url.path) {
                FileManager.default.createFile(atPath: url.path, contents: nil)
            }
        }

        func run(_ request: URLRequest, session: URLSession) async throws {
            let task = session.dataTask(with: request)
            task.delegate = self
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                    lock.withLock { self.continuation = continuation }
                    task.resume()
                }
            } onCancel: {
                task.cancel()
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let opened: Bool = lock.withLock {
                guard status == 200 || status == 206, let handle = try? FileHandle(forWritingTo: url) else {
                    failure = Failure.http(status)
                    return false
                }
                let start = status == 206 ? offset : 0
                try? handle.truncate(atOffset: UInt64(start))
                _ = try? handle.seekToEnd()
                self.handle = handle
                written = start
                return true
            }
            completionHandler(opened ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let total: Int64? = lock.withLock {
                guard let handle else { return nil }
                do {
                    try handle.write(contentsOf: data)
                    written += Int64(data.count)
                    return written
                } catch {
                    failure = error
                    dataTask.cancel()
                    return nil
                }
            }
            if let total { progress(total) }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            let (continuation, result): (CheckedContinuation<Void, Error>?, Error?) = lock.withLock {
                try? handle?.close()
                handle = nil
                let continuation = self.continuation
                self.continuation = nil
                return (continuation, failure ?? error)
            }
            if let result { continuation?.resume(throwing: result) } else { continuation?.resume() }
        }
    }
}
