"""Static safety/wiring contracts; native smoke covers actual page/scroll visibility."""
from pathlib import Path
ROOT=Path(__file__).parent

def text(name):return (ROOT/'Sources'/name).read_text()

def test_normal_recording_uses_fixed_session_without_changing_ack_logic():
 c=text('ContinuousOperations.swift')
 assert 'startContinuousRecording(validationOnly:false,fixedSession:true)' in c
 assert 'layout:fixedSession ? .fixedSession:nil' in c
 assert 'recordingDidArchive?' in c
 assert 'PartialACKTiming.isDue' in c and 'acknowledgementSubmitted' not in c

def test_only_complete_new_recordings_trigger_local_merge_not_cloud():
 c=text('ContinuousOperations.swift')
 assert 'localComplete && session.transportComplete && session.stopConfirmed && session.exitSucceeded' in c
 workspace=text('SessionWorkspaceModel.swift')
 local=workspace.split('func recordingFinished(',1)[1].split('func ',1)[0]
 assert 'merge' in local.lower()
 assert 'workflow.process' not in local and 'submitASR' not in local

def test_library_cloud_action_requires_explicit_per_session_consent():
 v=text('SessionLibraryView.swift')
 for required in ['OSS','Paraformer','Qwen','费用','不会自动删除','上传并开始']:
  assert required in v
 assert 'allowRepeatPaidRequest: true' in v
 assert 'NSWorkspace.shared.activateFileViewerSelecting' in v

def test_cloud_configuration_is_private_and_has_no_auto_upload_switch():
 v=text('CloudSettingsView.swift');vault=text('CloudCredentialVault.swift')
 assert v.count('SecureField(')>=3
 assert 'importPrivateFile' in v and 'config.example' not in v
 assert 'kSecClassGenericPassword' in vault and 'kSecAttrAccessibleWhenUnlockedThisDeviceOnly' in vault
 assert 'hasSavedCredentials' in vault and 'interactionNotAllowed=true' in vault
 assert 'print(' not in vault and 'NSLog(' not in vault
 assert 'Toggle("自动上传"' not in v

def test_workspace_does_not_read_historical_audio_on_start_or_smoke():
 w=text('SessionWorkspaceModel.swift')
 assert 'isSmokeTest' in w
 assert 'SessionLibrary.scan' in w
 assert 'RecorderCloudWorkflow' in w
 assert 'hasSavedCredentials' in w
 assert 'func cancelWaiting()' in w

def test_product_keeps_shared_navigation_and_adds_recording_library():
 v=text('KeeperView.swift')
 assert 'case .library:' in v and 'SessionLibraryView(' in v
 assert 'CloudSettingsView(' in v
 assert '.id(model.selectedPage)' in v
 assert 'engineeringExpanded' not in v
 assert '默认本机保存 · 上传需确认' in v
 assert '录音仅保存在本机' not in v
 assert 'waitForLocalMerge()' in text('AppMain.swift')
 assert 'MainActor.assumeIsolated' in text('AppMain.swift')
