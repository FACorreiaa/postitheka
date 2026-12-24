import Foundation

/// Sends a file straight to storage with the presigned URL the API returned.
/// The bytes never pass through the API.
public protocol Uploader: Sendable {
    func upload(file: URL, to upload: Upload, progress: @escaping @Sendable (Double) -> Void) async throws
}

/// Storage answered, and said no. 403 is also what an address past its time gets.
public struct UploadRefused: LocalizedError, Equatable {
    public let status: Int
    public var errorDescription: String? { "Upload failed (\(status))." }
}

/// Uploads in a background session (IOS-004): the system carries the transfer, so it goes on
/// while the app is off screen, and wakes the app when it is done.
///
/// A background session reports to its delegate only; the `async` upload calls are not for it.
/// One session may exist for an identifier, so the app has one of these, `shared`.
public final class BackgroundUploader: NSObject, Uploader, URLSessionDataDelegate, @unchecked Sendable {
    public static let identifier = "com.fernandocorreia.postitheka.uploads"
    public static let shared = BackgroundUploader(configuration: .background(withIdentifier: identifier))

    private struct Waiting {
        let progress: @Sendable (Double) -> Void
        let done: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var waiting: [Int: Waiting] = [:]
    private var allDelivered: (@Sendable () -> Void)?
    private var session: URLSession!

    init(configuration: URLSessionConfiguration) {
        super.init()
        // Someone is watching the progress bar: not for when the system finds it convenient.
        configuration.isDiscretionary = false
        // The server removes an upload no post uses after a day.
        configuration.timeoutIntervalForResource = 24 * 60 * 60
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    public func upload(file: URL, to upload: Upload, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard let url = URL(string: upload.upload_url) else { throw APIError.message("The upload address is not valid.") }
        // The session raises an exception for a missing file, which nothing can catch.
        guard FileManager.default.isReadableFile(atPath: file.path) else { throw CocoaError(.fileReadNoSuchFile) }
        try Task.checkCancellation()
        var request = URLRequest(url: url)
        request.httpMethod = upload.method.rawValue
        for (name, value) in upload.headers.additionalProperties {
            request.setValue(value, forHTTPHeaderField: name)
        }
        let task = session.uploadTask(with: request, fromFile: file)
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { done in
                lock.withLock { waiting[task.taskIdentifier] = Waiting(progress: progress, done: done) }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
        progress(1)
    }

    /// Stops transfers left by an earlier run of the app. The draft they were for lived in
    /// memory and is gone, so nothing will ever use them.
    public func cancelLeftovers() {
        session.getAllTasks { [self] tasks in
            for task in tasks where lock.withLock({ waiting[task.taskIdentifier] == nil }) { task.cancel() }
        }
    }

    /// The system woke the app to hear about finished transfers; `done` lets it sleep again.
    public func deliverEvents(then done: @escaping @Sendable () -> Void) {
        lock.withLock { allDelivered = done }
    }

    public func urlSession(_: URLSession, task: URLSessionTask, didSendBodyData _: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard totalBytesExpectedToSend > 0 else { return }
        lock.withLock { waiting[task.taskIdentifier] }?.progress(Double(totalBytesSent) / Double(totalBytesExpectedToSend))
    }

    public func urlSession(_: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let waiting = lock.withLock({ waiting.removeValue(forKey: task.taskIdentifier) }) else { return }
        // A refusal by storage is an answer, not an error, to the session.
        let status = (task.response as? HTTPURLResponse)?.statusCode ?? 0
        if let error {
            waiting.done.resume(throwing: error)
        } else if (200..<300).contains(status) {
            waiting.done.resume()
        } else {
            waiting.done.resume(throwing: UploadRefused(status: status))
        }
    }

    public func urlSessionDidFinishEvents(forBackgroundURLSession _: URLSession) {
        lock.withLock {
            defer { allDelivered = nil }
            return allDelivered
        }?()
    }
}
