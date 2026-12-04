"""Source guards accompany the native selection-binding continuous-frame regression."""
from pathlib import Path
ROOT=Path(__file__).parent

def test_library_reserves_inspector_before_selection_changes_scroll_topology():
    text=(ROOT/'Sources/SessionLibraryView.swift').read_text()
    assert text.index('GroupBox("本次录音")')<text.index('if let session=selected')
    assert 'Text("选择一条录音")' in text
    assert '.frame(minHeight:560,alignment:.topLeading)' in text
    assert 'product-library-list' in text and 'product-library-inspector' in text
    assert '.id(workspace.selectedSessionID)' not in text

def test_native_regression_uses_synthetic_sessions_binding_and_clip_samples():
    text=(ROOT/'Sources/LibrarySelectionSmoke.swift').read_text()
    for token in ['LibrarySelectionSynthetic-','workspace.isSmokeTest','workspace.selectedSessionID=rows[0].id','outerBaseline','inspectorBaseline','documentHeight','selection-frames.json','index<59']:
        assert token in text
    for forbidden in ['vault.load','config.json','NSWorkspace.shared.open','model.start(']:
        assert forbidden not in text
