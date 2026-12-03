import Foundation
import Darwin

/// Owns only the CLI child created here. Output and lifetime are bounded even if the child stalls.
final class CodexProcessSession: @unchecked Sendable {
    let process: Process
    let lines: AsyncThrowingStream<String, Error>
    private let input = Pipe()
    private let output = Pipe()
    private let continuation: AsyncThrowingStream<String, Error>.Continuation
    private let lock = NSLock()
    private let failure: DictationError
    private var pending = Data()
    private var ended = false
    private var reader: DispatchSourceRead?
    private var watchdog: DispatchWorkItem?
    static let maximumLineBytes = 1_048_576

    init(timeout: TimeInterval, failure: DictationError, executable: URL? = nil) throws {
        let stream = AsyncThrowingStream<String, Error>.makeStream(bufferingPolicy: .bufferingOldest(16))
        lines = stream.stream
        continuation = stream.continuation
        self.failure = failure
        process = Process()
        if let executable { process.executableURL = executable } else { try CodexExecutable.configure(process) }
        process.arguments = ["app-server", "--stdio"]
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // A child that exits before send() must produce an EPIPE error, never kill the GUI with SIGPIPE.
        guard fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw failure }
        let descriptor = output.fileHandleForReading.fileDescriptor
        let flags = fcntl(descriptor, F_GETFL)
        guard flags != -1, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != -1 else { throw failure }
        try process.run()
        let reader = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: .global(qos: .utility))
        self.reader = reader
        reader.setEventHandler { [weak self] in self?.readAvailable(descriptor) }
        reader.resume()
        let watchdog = DispatchWorkItem { [weak self] in self?.finish(throwing: failure) }
        self.watchdog = watchdog
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: watchdog)
    }

    func send(_ object: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0a)
        lock.lock()
        defer { lock.unlock() }
        guard !ended else { throw failure }
        try input.fileHandleForWriting.write(contentsOf: data)
    }

    func cancel() { finish(throwing: CancellationError()) }
    func close() { finish(throwing: nil) }

    private func readAvailable(_ descriptor: Int32) {
        var messages: [String] = []
        var shouldFinish = false
        var readError = false
        lock.lock()
        if ended { lock.unlock(); return }
        var buffer = [UInt8](repeating: 0, count: 8192)
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count > 0 {
            pending.append(contentsOf: buffer.prefix(count))
            while let newline = pending.firstIndex(of: 0x0a) {
                let line = pending[..<newline]
                guard line.count <= Self.maximumLineBytes, let text = String(data: line, encoding: .utf8) else {
                    readError = true; break
                }
                messages.append(text)
                pending.removeSubrange(...newline)
            }
            if pending.count > Self.maximumLineBytes { readError = true }
        } else if count == 0 { shouldFinish = true }
        else if errno != EAGAIN && errno != EINTR { readError = true }
        lock.unlock()
        if readError { finish(throwing: failure); return }
        for message in messages {
            if case .dropped = continuation.yield(message) { finish(throwing: failure); return }
        }
        if shouldFinish { finish(throwing: failure) }
    }

    private func finish(throwing error: Error?) {
        lock.lock()
        guard !ended else { lock.unlock(); return }
        ended = true
        pending.removeAll()
        reader?.cancel()
        reader = nil
        watchdog?.cancel()
        watchdog = nil
        try? input.fileHandleForWriting.close()
        try? output.fileHandleForReading.close()
        lock.unlock()
        continuation.finish(throwing: error)
        let child = process
        if child.isRunning {
            child.terminate()
            DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 0.5) {
                if child.isRunning { _ = Darwin.kill(child.processIdentifier, SIGKILL) }
            }
        }
    }

    deinit { close() }
}
