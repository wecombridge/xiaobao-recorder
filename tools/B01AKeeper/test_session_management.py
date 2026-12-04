from pathlib import Path
ROOT=Path(__file__).parent

def source(name):return (ROOT/'Sources'/name).read_text()

def test_local_config_import_precedes_application_and_bluetooth_initialization():
 s=source('AppMain.swift').split('struct KeeperEntryPoint',1)[1]
 assert s.index('CloudConfigurationImportRequest.parse')<s.index('NSApplication.shared')
 assert s.index('CloudConfigurationImportRequest.parse')<s.index('B01AKeeperApp.main()')
 c=source('CloudConfigurationImport.swift')
 assert 'vault.save(fields)' in c and 'vault.load()' in c
 assert 'print(error' not in c and 'localizedDescription' not in c
 assert 'RecorderCloudClient' not in c and 'KeeperModel(' not in c
 assert 'networkCalled=false' in c

def test_trash_is_selected_session_confirmed_and_local_only():
 s=source('SessionLibraryView.swift')
 assert 'confirmationDialog(' in s and '移到废纸篓' in s
 for word in ['原始录音','转写','摘要','纪要','云端','恢复']:
  assert word in s
 assert 'workspace.moveToTrash(' in s
 w=source('SessionWorkspaceModel.swift').split('func moveToTrash(',1)[1].split('func ',1)[0]
 assert 'confirmedSessionID:session.id' in w and 'SessionTrash.moveToTrash' in w
 assert 'recordingStateProvider' in w
 assert 'SessionTrash' not in source('AppMain.swift')

def test_automatic_merge_is_queued_and_normal_recording_has_no_required_manual_merge_step():
 w=source('SessionWorkspaceModel.swift')
 assert 'pendingMerges' in w and 'drainPendingMerges' in w
 assert '当前任务结束后会自动合并' in w
 v=source('SessionLibraryView.swift')
 assert '停止录音后会自动合并' in v
 assert 'if !session.hasMergedAudio' in v and '补做合并' in v
 assert 'Button(session.hasMergedAudio ?' not in v
