import Foundation
import KeeperCore
import IOKit.pwr_mgt

/// One explicit user-start, owned by KeeperModel on the main queue. No global recorder.
/// Only the pipeline itself crosses queues; controller state never does.
final class ContinuousSession {
    static var folderSelectionToken=UUID()
    let token=UUID()
    let validationOnly:Bool
    let lifecycle:UUID
    let peripheralIdentity:ObjectIdentifier
    let preparedAt:Double
    var scope=RecordingFlowScope()
    var disconnectWhenDone=false
    var dailyFolders=false
    var fixedSession=false
    var captureStartDate:Date?
    let recordingCalendar=Calendar.current
    var pipeline:ContinuousRecordingPipeline?
    var pipelineInitializing=true
    var pipelineCreationFailed=false
    var pipelineCompletion:ContinuousRecordingPipeline.Completion?
    var pipelineFinishRequested=false
    var pipelineFailure=false
    var timer:DispatchSourceTimer?
    var sleepAssertion:IOPMAssertionID=0
    var sleepProtectionFailed=false
    var enterEnqueued=false
    var preparing=true
    var startAccepted=false
    var stopRequested=false
    var stopConfirmed=false
    var stopDeadline:Double?
    var stoppedAt:Double?
    var exitStarted=false
    var exitResolved=false
    var exitSucceeded=false
    var exitDeadline:Double?
    var receiverFinished=false
    var transportComplete=false
    var incompleteReason:PipelineTransportEndReason = .transportUnconfirmed
    var cancelled=false
    var finalized=false
    var deviceEndedWithoutStop=false
    var failureMessage:String?
    var provisionalPrefix:[UInt8]=[] // <=1080 bytes, never a recording history
    var lastProgressAt:Double
    var lastKeepaliveAt:Double
    var lastBatteryAt:Double?
    var lastPartialAt:Double=0
    var sleepWarning=SleepWarningWindow()
    var receiverRecovery=ReceiverRecoveryWindow()
    var maintenanceInFlight=false

    init(validationOnly:Bool,lifecycle:UUID,peripheralIdentity:ObjectIdentifier,now:Double) {
        self.validationOnly=validationOnly;self.lifecycle=lifecycle
        self.peripheralIdentity=peripheralIdentity;preparedAt=now
        lastProgressAt=now;lastKeepaliveAt=now
        _=scope.authorize(now:now)
    }
    func releaseSleepAssertion() {
        if sleepAssertion != 0 {IOPMAssertionRelease(sleepAssertion);sleepAssertion=0}
    }
    deinit {timer?.cancel();releaseSleepAssertion()}
}
