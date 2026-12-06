import Foundation
import Synchronization

/// Collects bounded binary responses per task. Large originals remain file-backed.
final class HTTPBodyReader: NSObject, URLSessionDataDelegate, URLSessionDownloadDelegate {
    private struct Pending {
        var data = Data()
        let limit: Int64
        let completion: CheckedContinuation<(Data, HTTPURLResponse), any Error>
        func bound(for response: HTTPURLResponse) -> Int64 {
            (200..<300).contains(response.statusCode) ? limit : 65_536
        }
    }
    private let pending = Mutex<[Int: Pending]>([:])

    func receive(_ task: URLSessionTask, limit: Int64) async throws -> (Data, HTTPURLResponse) {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { completion in
                pending.withLock { $0[task.taskIdentifier] = Pending(limit: limit, completion: completion) }
                if Task.isCancelled {
                    finish(task, error: CancellationError())
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }
    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest
    ) async -> URLRequest? { nil }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let response = dataTask.response as? HTTPURLResponse else { return }
        let oversized = pending.withLock { state in
            let id = dataTask.taskIdentifier
            guard let limit = state[id]?.bound(for: response), let count = state[id]?.data.count else { return false }
            guard count <= limit - Int64(data.count) else { return true }
            state[id]?.data.append(data)
            return false
        }
        if oversized { reject(dataTask) }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        guard let response = downloadTask.response as? HTTPURLResponse,
            let limit = pending.withLock({ $0[downloadTask.taskIdentifier]?.bound(for: response) })
        else { return }
        if totalBytesWritten > limit || totalBytesExpectedToWrite > limit { reject(downloadTask) }
    }
    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo file: URL) {
        guard let response = downloadTask.response as? HTTPURLResponse,
            let limit = pending.withLock({ $0[downloadTask.taskIdentifier]?.bound(for: response) })
        else { return }
        do {
            guard let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize, size <= limit else {
                throw URLError(.dataLengthExceedsMaximum)
            }
            // Foundation removes this temporary file after the callback. The mapping owns its bytes.
            let mapped = size == 0 ? Data() : try Data(contentsOf: file, options: .alwaysMapped)
            pending.withLock { $0[downloadTask.taskIdentifier]?.data = mapped }
        } catch { finish(downloadTask, error: error) }
    }
    private func reject(_ task: URLSessionTask) {
        finish(task, error: URLError(.dataLengthExceedsMaximum))
        task.cancel()
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        finish(task, error: error)
    }
    private func finish(_ task: URLSessionTask, error: (any Error)?) {
        guard let request = pending.withLock({ $0.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let error {
            request.completion.resume(throwing: error)
        } else if let http = task.response as? HTTPURLResponse {
            request.completion.resume(returning: (request.data, http))
        } else {
            request.completion.resume(throwing: URLError(.badServerResponse))
        }
    }
}
