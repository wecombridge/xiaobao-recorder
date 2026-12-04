from pathlib import Path
ROOT=Path(__file__).parent

def test_busy_task_status_does_not_insert_a_row_above_navigation():
 text=(ROOT/'Sources/KeeperView.swift').read_text()
 before_nav=text.split('var body: some View {',1)[1].split('            navigationBar',1)[0]
 assert 'if workspace.isBusy' not in before_nav
 assert '            taskStatusBar' in text
 status=text.split('private var taskStatusBar:',1)[1].split('private var ',1)[0]
 for value in ['workspace.isBusy','ProgressView()', '.lineLimit(1)', '.frame(height:24)', '停止等待', '连接不会自动录音']:
  assert value in status

def test_native_regression_covers_busy_idle_and_long_status_text():
 text=(ROOT/'Sources/LibrarySelectionSmoke.swift').read_text()
 for value in ['--smoke-busy-navigation','navigationBaseline','headerBaseline','[5,25,45]','[15,35,55]','GUI_BUSY_NAVIGATION_PASSED','product-task-progress']:
  assert value in text
