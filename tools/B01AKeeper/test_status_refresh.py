"""Native integration contracts; not a substitute for real Bluetooth validation."""
from pathlib import Path

ROOT=Path(__file__).parent

def text(name):
    return (ROOT/'Sources'/name).read_text(encoding='utf-8')

def test_status_timer_is_connection_scoped_and_cleared_on_disconnect():
    code=text('DeviceStatusOperations.swift')
    assert 'engine.isConnected,deviceStatusTimer==nil' in code
    assert 'DispatchSource.makeTimerSource(queue:.main)' in code
    assert 'repeating:1' in code
    assert 'deviceStatusTimer?.cancel();deviceStatusTimer=nil' in code
    assert 'deviceStatusToken=UUID();deviceStatusRefresh.reset()' in code
    assert 'self.ensureDeviceStatusRefresh()' in text('KeeperModel.swift')
    assert 'stopDeviceStatusRefresh()' in text('KeeperModel.swift').split('func clearSession()',1)[1]

def test_all_automatic_status_commands_are_reads_through_shared_writer():
    code=text('DeviceStatusOperations.swift')
    assert '!$0.isMutation && quarantine.allows($0)' in code
    assert 'enqueue(nil)' in code and 'enqueue(command)' in code
    for forbidden in ['setVolume','setName','setLamp','setSleep','writeValue','readValue','setNotifyValue','.record(']:
        assert forbidden not in code
    assert 'case .battery:' in code and 'case .initialStatus:' in code and 'case .dynamicStatus:' in code
    assert '[.readSN,.readCharging' in code

def test_recording_maintenance_remains_separate_and_battery_is_thirty_seconds():
    code=text('DeviceStatusOperations.swift')
    assert 'continuousSession==nil' in code and 'writeOwner==nil' in code
    assert 'activeJob==nil && jobs.isEmpty' in code and 'deviceStatusInFlight' in code
    assert 'session.lastBatteryAt.map({now-$0>=30})' in text('ContinuousOperations.swift')

def test_battery_refresh_is_timestamped_and_old_value_invalidated():
    assert 'case .battery(let n):didRefreshBattery(n)' in text('PanelOperations.swift')
    assert 'batteryUpdatedText="更新于 "' in text('DeviceStatusOperations.swift')
    model=text('KeeperModel.swift')
    assert 'batteryText="未知";batteryUpdatedText="未连接"' in model
    assert '.help("电量状态：\\(model.batteryUpdatedText)")' in text('KeeperView.swift')

def test_explicit_readonly_connect_rejects_mixed_modes_and_never_records():
    main=text('AppMain.swift')
    block=main.split('if CommandLine.arguments.contains("--connect-readonly")',1)[1].split('if let request=try AudioProbeRequest.parse',1)[0]
    assert 'Array(CommandLine.arguments.dropFirst())==["--connect-readonly"]' in block
    assert 'model.start();return' in block and 'exit(2)' in block
    assert 'startContinuousRecording' not in block and 'startUserRecording' not in block
