"""A release executable outside an app bundle must not execute a source-tree helper."""
from pathlib import Path
import subprocess

def test_release_requires_bundled_helper(tmp_path):
    root=Path(__file__).parent
    main=tmp_path/'main.swift'
    main.write_text('''import Foundation
let package=URL(fileURLWithPath:"/source/package")
let loose=URL(fileURLWithPath:"/tmp/loose-command")
let app=URL(fileURLWithPath:"/Applications/Recorder.app")
let selected=SirenTimelineDecoder.helperURL(bundle:loose,package:package)
precondition(selected == nil,"release must never use a source-tree executable")
precondition(SirenTimelineDecoder.helperURL(bundle:app,package:package)?.path=="/Applications/Recorder.app/Contents/Helpers/B01ASirenDecoder")
print("RELEASE_HELPER_SCOPE_VERIFIED")
''')
    output=tmp_path/'scope'
    result=subprocess.run(['/usr/bin/swiftc','-O',*[str(p) for p in sorted((root/'Core').glob('*.swift'))],str(main),'-o',str(output)],capture_output=True,text=True,timeout=60)
    assert result.returncode==0,result.stderr
    run=subprocess.run([str(output)],capture_output=True,text=True,timeout=10)
    assert run.returncode==0, 'release helper scope verification failed; no audio was used'
    assert 'RELEASE_HELPER_SCOPE_VERIFIED' in run.stdout
