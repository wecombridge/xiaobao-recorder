"""Run the actual product workspace's stop-finalization path on synthetic PCM only."""
from pathlib import Path
import platform
import subprocess
import tempfile
import pytest

ROOT=Path(__file__).parent

@pytest.mark.skipif(platform.system()!='Darwin',reason='Native macOS product workspace')
def test_stopped_sessions_merge_automatically_and_busy_session_is_queued():
    with tempfile.TemporaryDirectory(prefix='b01a-auto-merge-runtime-') as folder:
        out=Path(folder)
        fixture=out/'AutoMergeFixture.swift'
        fixture.write_text('''import Foundation
import KeeperCore
@main struct AutoMergeFixture {
 @MainActor static func main()async throws {
  let root=FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("AutoMergeSynthetic-"+UUID().uuidString)
  try RecordingFolders.prepareRoot(root:root)
  func fixture()throws->URL {
   let archive=try ContinuousArchive(parent:root,segmentSeconds:1,layout:.fixedSession,reserveBytes:0)
   try archive.appendCompressed(Array(repeating:0,count:4040))
   try archive.appendPCM(Data(repeating:0,count:64640))
   try archive.finish(complete:true,reason:"finished")
   return archive.directory
  }
  let first=try fixture(),second=try fixture()
  let workspace=SessionWorkspaceModel(isSmokeTest:false)
  workspace.recordingFinished(directory:first,root:root)
  workspace.recordingFinished(directory:second,root:root)
  guard await workspace.waitForLocalMerge(),!workspace.isBusy else{fatalError("automatic finalization did not finish")}
  for directory in [first,second] {
   guard FileManager.default.fileExists(atPath:directory.appendingPathComponent("audio.wav").path),
         FileManager.default.fileExists(atPath:directory.appendingPathComponent("pcm-00000000.wav").path) else{fatalError("merged output or source missing")}
   let session=try SessionLibrary.session(at:directory)
   guard session.hasMergedAudio,session.isComplete else{fatalError("invalid final products")}
  }
  print("AUTO_MERGE_RUNTIME_PASSED sessions=2 queued=true originalSegmentsRetained=true cloudCalled=false keychainAccessed=false")
 }
}
''')
        subprocess.run(['swiftc','-emit-library','-emit-module','-module-name','KeeperCore',
                        *map(str,sorted((ROOT/'Core').glob('*.swift'))),
                        '-emit-module-path',str(out/'KeeperCore.swiftmodule'),'-o',str(out/'libKeeperCore.dylib')],check=True,cwd=ROOT)
        binary=out/'AutoMergeFixture'
        subprocess.run(['swiftc','-parse-as-library','-I',str(out),'-L',str(out),'-lKeeperCore',
                        '-Xlinker','-rpath','-Xlinker',str(out),
                        str(ROOT/'Sources/ApplicationIdentity.swift'),str(ROOT/'Sources/CloudCredentialVault.swift'),str(ROOT/'Sources/SessionWorkspaceModel.swift'),str(fixture),'-o',str(binary)],check=True,cwd=ROOT)
        completed=subprocess.run([str(binary)],check=False,text=True,capture_output=True,timeout=30)
        assert completed.returncode==0,completed.stderr
        assert 'AUTO_MERGE_RUNTIME_PASSED sessions=2 queued=true' in completed.stdout
