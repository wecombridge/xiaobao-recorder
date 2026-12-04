"""Controller wiring contracts; runtime ordering is exercised by Swift reducers.
These tests do not launch the application or claim real BLE timing validation.
"""
from pathlib import Path
import pytest
ROOT=Path(__file__).parent

def scheduling_contracts():
 s=(ROOT/'Sources/PanelOperations.swift').read_text()
 e=s.split('    func enqueue(',1)[1].split('    func pumpPanel()',1)[0]
 p=s.split('    func pumpWrites()',1)[1].split('    func armOperationTimeout',1)[0]
 f=s.split('    func finishJob(',1)[1].split('    func cancelPanelOperations',1)[0]
 return {
 'att_barrier_before_ack':p.index('guard writeOwner==nil')<p.index('audioACKs.removeFirst()'),
 'no_fake_owner_release':'writeOwner =' not in e and 'writeOwner=' not in e,
 'same_deferred_object':'jobs.insert(active,at:0);activeJob=nil' in e,
 'no_transaction_reset':'transaction=' not in e and '.completion=' not in e,
 'priority_allowlist':e.index('guard priority.allows(command)')<e.index('let op=PanelJob'),
 'stop_guard':e.index('if stopInProgress')<e.index('let op=PanelJob'),
 'connection_quarantine_mtu':all(e.index(x)<e.index('let op=PanelJob') for x in ['guard engine.isConnected','guard quarantine.allows(command)','packet.count<=p.maximumWriteValueLength']),
 'started_aware':'shouldDeferActive(started:active.started' in e,
 'blocked_started_logged':'else if priority == .sleepWarning,active.started' in e and 'traceControl("blocked"' in e,
 'two_real_submits':p.count('traceControl("submit",opcode:op.command?.expectedOpcode,urgent:op.priority == .sleepWarning,recordAction:op.command?.diagnosticRecordAction)')==2,
 'failure_semantics':'abortContinuous(' in f and 'quarantine.isolate(' in f and 'op.completion(result)' in f and 'traceControl("complete"' in f,
 'export_timeline':'object["control_timeline"]=controlDiagnostics.map{$0.exportObject}' in s,
 }

@pytest.mark.parametrize('name',list(scheduling_contracts()))
def test_scheduling_contract(name):
 assert scheduling_contracts()[name]

def test_warning_uses_sdk_read_lamp_and_is_not_periodic_throttled():
 s=(ROOT/'Sources/ContinuousOperations.swift').read_text()
 warning=s.split('    private func continuousServiceSleepWarning',1)[1].split('    private func continuousUpdateEvidence',1)[0]
 assert 'enqueue(.readLamp,front:true,priority:.sleepWarning)' in warning
 assert 'lastKeepaliveAt' not in warning and 'maintenanceInFlight' not in warning
 assert '.setSleep' not in s and '.setLamp' not in s
 assert 'session.sleepWarning.receive(now:now)' in s
 assert 'session.sleepWarning.noteDeadlineMiss(now:now)' in s
 assert 'warningKeepalivePending' not in s

def test_recovery_nack_is_bound_to_real_att_submission_and_owned_session():
 s=(ROOT/'Sources/PanelOperations.swift').read_text()
 p=s.split('    func pumpWrites()',1)[1].split('    func armOperationTimeout',1)[0]
 assert '$0.token==token && $0.lifecycle==lifecycle && $0.peripheralIdentity==ObjectIdentifier(p)' in p
 assert p.index('acknowledgementForSubmission(packet)')<p.index('acknowledgementSubmitted(packet)')<p.index('p.writeValue(Data(packet)')
 assert p.index('guard writeOwner==nil')<p.index('acknowledgementSubmitted(packet)')
 enqueue=s.split('    func enqueue(',1)[1].split('    func pumpPanel()',1)[0]
 assert 'acknowledgementSubmitted' not in enqueue
 c=(ROOT/'Sources/ContinuousOperations.swift').read_text()
 assert 'duplicateRecovery:.nackConfirmedRetransmission' in c
 assert 'receiverRecovery.expired(now:now)' in c and 'receiverRecovery.expired(now:continuousNow)' in c
 assert 'recoveryACKNeeded == true' in c

def test_unsubmitted_ack_updates_coalesce_without_relaxing_real_att_or_group_cap():
 core=(ROOT/'Core/AudioACKCoalescer.swift').read_text()
 audio=(ROOT/'Sources/AudioOperations.swift').read_text()
 queue=audio.split('    func queueAudioACK(',1)[1].split('    func attemptAudioFinish()',1)[0]
 assert 'maxQueuedGroups=12' in core
 assert 'AudioACKCoalescer.decide(packet:packet,queued:audioACKs)' in queue
 assert 'audioACKs[index]=packet' in queue
 assert 'acknowledgementSubmitted' not in queue
 assert 'writeOwner=' not in queue and 'writeOwner =' not in queue
 assert 'case .overflow:captureRecordingFailure(.ackBacklog)' in queue

def test_boundary_window_is_ram_only_and_exported_after_capture_without_audio():
 c=(ROOT/'Sources/ContinuousOperations.swift').read_text()
 p=(ROOT/'Sources/PanelOperations.swift').read_text()
 r=(ROOT/'Sources/AudioProbeRunner.swift').read_text()
 capture=c.split('    func receiveContinuousAudio(',1)[1].split('    private func continuousAcceptVerified',1)[0]
 assert capture.index('packetDiagnostic(for:packet')<capture.index('.ingest(packet)')
 assert 'exportObjects' not in capture
 assert 'acknowledgementDiagnostic(packet,id:recordingACKSubmissionID' in p
 assert 'packet_boundary_window' in p and 'packet_boundary_window' in r
 assert 'packet_boundary_contains_audio_or_hashes' in p and 'packet_boundary_mapping_is_inferred' in r

def test_large_report_uses_tested_writer_and_lossless_bounded_fallback_after_stop():
 r=(ROOT/'Sources/AudioProbeRunner.swift').read_text()
 w=(ROOT/'Core/AudioProbeOutput.swift').read_text()
 assert 'private final class AudioProbeOutput' not in r
 assert 'maximumReportBytes = 1_048_576' in w
 assert 'AudioProbeReportFallback.line(for:data)' in r and 'if let fallback=fallback{print(fallback)}' in r
 assert r.index('model.continuousSession==nil')<r.index('output.commit(data)')
 assert 'O_NOFOLLOW' in w and 'O_EXCL' in w and 'AT_SYMLINK_NOFOLLOW' in w
 assert 'fs.st_size == 0' in w and 'fs.st_nlink == 1' in w

def test_ordinary_partial_is_quiet_timeout_and_actual_current_snapshot_is_fresh():
 c=(ROOT/'Sources/ContinuousOperations.swift').read_text()
 core=(ROOT/'Core/AudioReceiver.swift').read_text()
 assert 'PartialACKTiming.isDue(now:now,lastNewDataAt:session.lastProgressAt,lastPartialAt:session.lastPartialAt)' in c
 assert 'now-session.lastPartialAt>=0.5' not in c
 submit=core.split('public func acknowledgementForSubmission(',1)[1].split('public mutating func acknowledgementSubmitted(',1)[0]
 assert 'return bitmap()' in submit and 'conflicts[nextFrame] != nil' not in submit
 assert 'if audioReceiver?.recoveryACKNeeded == true' in c

def test_first_failure_survives_cleanup_and_exports_automatically():
 model=(ROOT/'Sources/KeeperModel.swift').read_text()
 controller=(ROOT/'Sources/ContinuousOperations.swift').read_text()
 export=(ROOT/'Sources/PanelOperations.swift').read_text()
 assert 'captureRecordingFailure(.audioACKWrite,error:error)' in model
 assert 'captureRecordingFailure(.audioNotification,error:error)' in model
 assert 'captureRecordingFailure(.audioSubscription,error:error)' in model
 assert 'captureRecordingFailure(.receiverValidation,packetLength:packet.count' in controller
 assert 'first_recording_failure' in export
 clear=model.split('    func clearSession()',1)[1].split('    func record(',1)[0]
 assert 'recordingFailure' not in clear
 assert 'recordingFailure.beginNewSession()' in controller

def test_disconnect_retains_code_without_description_or_userinfo():
 model=(ROOT/'Sources/KeeperModel.swift').read_text()
 diag=(ROOT/'Sources/ControlDiagnostics.swift').read_text()
 assert 'traceConnectionEnded(event:"disconnected",error:error)' in model
 assert 'errorDomain:e?.domain,errorCode:e?.code' in diag
 assert 'e?.localizedDescription' not in diag and 'e?.userInfo' not in diag
 assert 'controlDiagnostics.count>64' in diag
