import Foundation

public struct MouserProcessServices {
    public let sleep: SleepProcessService
    public let vpn: VPNProcessService
    public let cleanupIssues: ProcessCleanupIssueObserver
}

@MainActor
public enum MouserProcessServiceFactory {
    public static func make(appProcessID: Int32) -> MouserProcessServices {
        precondition(appProcessID > 0)

        let ownerQueue = DispatchQueue(label: "ca.glotov.mouser.app.process-owner")
        let manager = OwnedProcessManager(
            backend: SystemProcessBackend(),
            signaling: DarwinProcessSignaling(),
            deadlineScheduler: DispatchProcessDeadlineScheduler(ownerQueue: ownerQueue),
            ownerQueue: ownerQueue,
            outputConfiguration: .nullDevice
        )
        let cleanupIssues = ProcessCleanupIssueObserver()
        let completionDelivery = MainActorServiceCompletionDelivery()
        return MouserProcessServices(
            sleep: SleepProcessService(
                appProcessID: appProcessID,
                processManager: manager,
                issueObserver: cleanupIssues,
                completionDelivery: completionDelivery
            ),
            vpn: VPNProcessService(
                processManager: manager,
                issueObserver: cleanupIssues,
                completionDelivery: completionDelivery
            ),
            cleanupIssues: cleanupIssues
        )
    }
}
