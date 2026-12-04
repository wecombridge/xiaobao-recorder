from pathlib import Path
ROOT=Path(__file__).parent

def test_configuration_check_exits_before_application_and_never_reads_cloud_credentials():
 text=(ROOT/'Sources/AppMain.swift').read_text()
 entry=text.split('struct KeeperEntryPoint',1)[1]
 assert '--offline-configuration-check' in entry
 assert entry.index('--offline-configuration-check')<entry.index('CloudConfigurationImportRequest.parse')
 assert 'OfflineConfigurationCheck.run()' in entry
 checker=(ROOT/'Sources/OfflineConfigurationCheck.swift').read_text()
 for forbidden in ['CBCentralManager(', 'NSApplication.shared','SecItemCopyMatching','vault.load','URLSession']:
  assert forbidden not in checker
 assert 'loadPrivateFile' in checker and 'KeeperEngine(targetID:' in checker
 assert 'deviceConfigured' in checker
