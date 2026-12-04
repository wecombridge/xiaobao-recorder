"""Product surface contracts; native route/scroll visibility is covered by smoke tests."""
from pathlib import Path
import re

ROOT = Path(__file__).parent
VIEW = ROOT / 'Sources/KeeperView.swift'
RECORDING = ROOT / 'Sources/ContinuousPresentation.swift'
MENU = ROOT / 'Sources/RecorderMenuBar.swift'

def source():
    return VIEW.read_text(encoding='utf-8')

def member(name):
    text=source()
    match=re.search(r'    private (?:static )?var '+name+r'\b',text)
    assert match, f'missing presentation member {name}'
    rest=text[match.start():]
    next_member=re.search(r'\n    (?:private |@ViewBuilder|var body)',rest[1:])
    return rest[:next_member.start()+1] if next_member else rest

def test_product_has_only_three_pages_and_no_engineering_surfaces():
    text=source()
    assert 'KeeperPage.allCases' in text
    for forbidden in ['工程诊断','功能诊断','全局自测','30秒','5秒','语言 MD5','数据包大小','停止数据流','featureChecks','technicalConnectionDetails','lastHeartbeatText','heartbeatCount','model.events','model.runSelfTest','model.startShortRecording','model.startContinuousRecording(validationOnly: true)']:
        assert forbidden not in text

def test_shared_header_and_navigation_do_not_disappear_or_resize_by_page():
    header=member('connectionHeader')
    assert 'selectedPage' not in header and 'selectedTab' not in header
    assert 'model.detailText' not in header
    assert 'ProductConnectionPresentation' in header
    assert 'productLayoutProbe("product-header")' in header
    assert 'productLayoutProbe("product-navigation")' in member('navigationBar')
    assert 'selectedTab != .recording' not in source() and 'selectedPage != .recording' not in source()

def test_one_scroll_container_owns_all_pages_and_resets_route_identity():
    selected=member('selectedContent')
    assert 'panel {' in selected
    assert '.id(model.selectedPage)' in selected
    for page in ['overview','recording','settings']:
        assert 'panel {' not in member(page)
        assert f'product-page-{page}' in member(page)
    assert source().count('ScrollView {')==1

def test_start_requires_connection_without_engineering_qualification():
    gate=member('canStartContinuous')
    shared_gate = RECORDING.read_text(encoding='utf-8').split('func canStartUserRecording', 1)[1].split('var recordingConsentMessage', 1)[0]
    for view in (gate, MENU.read_text(encoding='utf-8')):
        assert 'model.canStartUserRecording(workspaceBusy: workspace.isBusy)' in view
    assert 'canControl && !hasPendingRestore && !workspaceBusy' in shared_gate
    assert 'liveTransportVerified' not in source() and 'continuousSourceConfirmed' not in source()
    assert 'model.startUserRecording()' in source()

def test_daily_recording_keeps_timer_stop_and_real_warnings():
    daily=member('recording')
    for expected in ['continuousOutputSetup','continuousElapsedText','continuousUserStatus','Button("停止录音"','Label("开始录音"']:
        assert expected in daily
    assert '.system(size: 64' in daily
    assert 'model.panelMessage' not in daily

def test_folder_is_optional_and_segmentation_is_explained_in_product_language():
    output=member('continuousOutputSetup')
    assert 'chooseContinuousFolder()' in output and 'revealContinuousOutput()' in output
    assert '每10分钟' in output and '按日期' in output
    assert 'Picker(' not in output and 'continuousSegmentSeconds' not in source()
    assert 'disabled(!hasContinuousFolder)' not in output

def test_global_recording_banner_is_page_independent_and_keeps_stop():
    assert 'if continuousBusy {' in source()
    banner=member('continuousActivityBanner')
    assert 'continuousElapsedText' in banner and 'model.stopRecording()' in banner
    assert 'selectedPage' not in banner

def test_disconnect_cannot_accidentally_end_active_recording():
    header=member('connectionHeader')
    assert '.disabled(!model.isRunning || continuousBusy || model.isRecording)' in header

def test_settings_remain_explicit_and_hide_protocol_details():
    settings=member('settings')
    for name in ['applyVolume','applySleep','applyLamp','rename']:
        assert f'model.{name}(' in settings
    assert 'ProductSettingsFeedback' in settings
    assert 'Text(model.panelMessage)' not in settings
    assert '协议' not in source() and 'UTF-8' not in source()

def test_unsaved_drafts_survive_refresh_but_clean_values_follow_device():
    text=source()
    for kind in ['volume','sleep','lamp']:
        assert f'if !{kind}Edited' in text
        assert f'{kind}Draft = $0; {kind}Edited = true' in text
    assert 'Button("撤销更改")' in text
    assert 'resetSettingDrafts()' in text

def test_recording_warnings_are_global_and_timer_action_are_native_tested():
    body=source().split('private var connectionHeader:',1)[0]
    assert 'if !model.continuousUserWarning.isEmpty' in body
    assert 'product-recording-timer' in member('recording')
    assert 'product-recording-action' in member('recording')

def test_daily_start_confirmation_retains_consent_and_no_automatic_restart():
    text=source().split('case .continuousRecording:',1)[1].split('secondaryButton:',1)[0]
    assert 'model.recordingConsentMessage' in text and 'model.recordingConsentMessage' in MENU.read_text(encoding='utf-8')
    message = RECORDING.read_text(encoding='utf-8').split('var recordingConsentMessage', 1)[1].split('var continuousUserStatus', 1)[0]
    for expected in ['现场','同意','本机','自动唤醒','手动睡眠','断线','不自动恢复','随时停止','云转写需另行确认']:
        assert expected in message
    assert '自测' not in text and '先验证' not in text
