from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]

def test_hooks_check_index_and_entire_outgoing_history_without_values_in_source():
 for name,mode in [('pre-commit','--index'),('pre-push','--history')]:
  text=(ROOT/'.githooks'/name).read_text()
  assert 'privacy_gate.py' in text and mode in text
  assert 'xiaobao.privateProfile' in text and '--private-profile "$profile"' in text
  assert 'git push' not in text and 'curl' not in text

def test_privacy_ci_is_readonly_and_checks_full_history():
 text=(ROOT/'.github/workflows/privacy.yml').read_text()
 assert 'contents: read' in text and 'fetch-depth: 0' in text
 assert '--history' in text and '--working-tree' in text
 assert 'secrets.' not in text and 'git push' not in text
