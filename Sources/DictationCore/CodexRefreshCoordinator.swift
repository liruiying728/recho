import Foundation

/// Coalesces refreshes of the rotating shared session. Cancelling one caller cannot kill another's refresh.
actor CodexRefreshCoordinator {
    static let shared = CodexRefreshCoordinator()
    private var task: Task<Void, Never>?
    private var waiters: [UUID: CheckedContinuation<CodexCredentials, Error>] = [:]

    func refresh(operation: @escaping @Sendable () async throws -> CodexCredentials) async throws -> CodexCredentials {
        try Task.checkCancellation()
        let id = UUID()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiters[id] = continuation
                guard task == nil else { return }
                task = Task {
                    let result: Result<CodexCredentials, Error>
                    do { result = .success(try await operation()) }
                    catch { result = .failure(error) }
                    let completions = waiters.values
                    waiters.removeAll()
                    task = nil
                    for completion in completions { completion.resume(with: result) }
                }
            }
        } onCancel: {
            Task { await self.cancelWaiter(id) }
        }
    }

    private func cancelWaiter(_ id: UUID) {
        waiters.removeValue(forKey: id)?.resume(throwing: CancellationError())
    }
}
