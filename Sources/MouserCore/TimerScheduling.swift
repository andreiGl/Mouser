import Foundation

@MainActor
public protocol TimerHandle: AnyObject {
    var token: GenerationToken { get }
    func cancel()
}

@MainActor
public protocol TimerScheduling: AnyObject {
    func schedule(
        token: GenerationToken,
        at fireDate: Date,
        callback: @escaping @MainActor (GenerationToken) -> Void
    ) -> TimerHandle
}
