"""Static no-mutation contract, not BLE/runtime validation."""
from pathlib import Path
import re

SOURCE = Path(__file__).parent / "Sources" / "ReadOnlyBluetoothProbe.swift"


def source():
    return SOURCE.read_text(encoding="utf-8")


def test_passive_entry_bypasses_swiftui_and_is_parsed_before_audio_mode():
    text=(SOURCE.parent / "AppMain.swift").read_text(encoding="utf-8")
    launch=text.split("func applicationDidFinishLaunching",1)[1].split("guard CommandLine.arguments.contains(\"--smoke-test\")",1)[0]
    assert launch.index("ReadOnlyBluetoothProbeRequest.parse") < launch.index("AudioProbeRequest.parse")
    entry=text.split("struct KeeperEntryPoint",1)[1].split("struct B01AKeeperApp",1)[0]
    assert 'contains("--readonly-bluetooth-probe")' in entry
    assert "application.run()" in entry and "withExtendedLifetime(delegate)" in entry
    assert "else{B01AKeeperApp.main()}" in entry and "KeeperView" not in entry


def test_native_probe_exists_without_mutating_or_recording_apis():
    text = source()
    forbidden = [r"\bconnect\s*\(", r"cancelPeripheralConnection", r"setNotifyValue", r"writeValue", r"readValue", r"discoverServices", r"discoverCharacteristics", r"CBPeripheralDelegate", r"KeeperModel", r"startUserRecording", r"startContinuousRecording", r"\bProcess\s*\(", r"\bNSTask\b", r"subprocess", r"FileManager", r"contentsOf:", r"AVAudio", r"AudioServices", r"runningApplications", r"terminateApplication", r"AXUIElement"]
    for pattern in forbidden:
        assert not re.search(pattern, text), pattern
    for expected in ["retrieveConnectedPeripherals", "scanForPeripherals(withServices:nil", "stopScan()", "queue:.main"]:
        assert expected in text


def test_probe_constructor_does_not_start_bluetooth():
    text = source()
    constructor = text.split("init(request:", 1)[1].split("func start()", 1)[0]
    assert "CBCentralManager(" not in constructor
    assert "scanForPeripherals" not in constructor
    assert "request=request" in constructor


def test_output_contains_only_static_metadata_not_device_identifiers_or_names():
    text = source()
    report = text.split('let report:[String:Any]=', 1)[1].split("do {", 1)[0]
    for expected in ['"read_only_bluetooth_diagnostic"', '"microphone_commands":false', '"target_seen"', '"target_already_connected"', '"authorization"', '"central_state"', '"elapsed_seconds"', '"reason"', '"target_service_advertisement_seen"']:
        assert expected in report
    for forbidden in ["uuidString", "identifier", "advertisementData", "peripheral.name", "path", "SN"]:
        assert forbidden not in report


def test_name_prefix_signal_remains_available_if_pinned_identifier_changes():
    discover = source().split("didDiscover peripheral:", 1)[1].split("private func finish", 1)[0]
    assert discover.index("targetNamePrefixMatches=true") < discover.index("peripheral.identifier.uuidString==targetID")


def test_only_own_windows_are_hidden_and_late_callbacks_are_gated():
    text = source()
    assert "NSApp.setActivationPolicy(.accessory)" in text
    assert "NSApp.windows" in text
    assert "guard began,!ended,central===self.central" in text
    assert "guard !ended else{return}" in text
    assert "timer?.cancel()" in text
    assert "NSApp.terminate(nil)" in text
