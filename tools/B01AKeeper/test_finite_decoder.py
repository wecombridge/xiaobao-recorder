"""Independent swiftc tests: no SwiftPM, private audio, or shared build directory."""
import pathlib
import subprocess
import tempfile
import unittest

ROOT = pathlib.Path(__file__).resolve().parent
MOCK = r'''
import Foundation
public final class SirenTimelineDecoder {
 public enum Failure: Error { case unavailable, process }
 public struct Statistics {
  public let compressedBytes: Int, pcmBytes: Int, missingFrames: Int
 }
 let frame: (Data, Int64)->Bool
 let gap: (Int64, Int64)->Bool
 let complete: (Result<Statistics, Failure>)->Void
 let queue = DispatchQueue(label:"finite.mock")
 let process = Process()
 var count = 0
 var mode: UInt8 = 0
 var ended = false
 public var runningProcess: Process? { process }
 public init(maxQueuedInputBytes:Int=65536,onFrame:@escaping(Data,Int64)->Bool,onGap:@escaping(Int64,Int64)->Bool,onComplete:@escaping(Result<Statistics,Failure>)->Void) throws {
  precondition(maxQueuedInputBytes <= 65536)
  frame=onFrame;gap=onGap;complete=onComplete
 }
 public func start() throws {
  process.executableURL=URL(fileURLWithPath:"/bin/sleep");process.arguments=["60"]
  try process.run()
 }
 public func append(_ bytes:[UInt8]) throws {
  precondition(bytes.count == 40)
  let index=count;count += 1;mode=bytes[0]
  let value=mode
  queue.async { [self] in
   guard !ended else{return}
   if !process.isRunning || value == 3 { end(.failure(.process));return }
   if value == 1 { if !gap(Int64(index),1) { end(.failure(.process)) };return }
   if value == 4 { return }
   if !frame(Data(repeating:7,count:value == 2 ? 638:640),Int64(index)) { end(.failure(.process)) }
  }
 }
 public func finish() { queue.async { [self] in
  guard !ended else{return}
  end(.success(Statistics(compressedBytes:count*40,pcmBytes:count*640,missingFrames:mode == 5 ? 1:0)))
 } }
 func end(_ result:Result<Statistics,Failure>) {
  guard !ended else{return};ended=true
  if process.isRunning { process.terminate();process.waitUntilExit() }
  complete(result)
 }
 public func cancel() { queue.async { [self] in end(.failure(.process)) } }
}
'''
MAIN = r'''
import Foundation
func check(_ test:Bool,_ label:String) { if !test { fatalError(label) } }
func rejected(_ bytes:[UInt8]) {
 if case .success = LocalAudioDecoder.decode(bytes) { fatalError("unexpected success") }
}
@main struct Runner {
 static func main() {
  let mode=CommandLine.arguments[1]
  if mode == "valid" {
   for size in [40,2600,400000] {
    var events=[Bool]()
    let result=LocalAudioDecoder.decode(Array(repeating:0,count:size),onProcess:{ events.append($0 != nil) })
    guard case let .success(wav)=result else { fatalError("valid decode failed") }
    check(wav.count == 44+size/40*640,"exact WAV length")
    check(Array(wav.suffix(size/40*640)).allSatisfy{$0 == 7},"PCM preserved")
    check(events == [true,false],"process lifecycle")
   }
  } else if mode == "invalid" {
   for size in [0,1,39,41,400040] { rejected(Array(repeating:0,count:size)) }
  } else if mode == "cancel" {
   var child:Process?
   let result=LocalAudioDecoder.decode(Array(repeating:4,count:400000),onProcess:{ p in
    if let p=p { child=p;p.terminate() }
   })
   if case .success=result { fatalError("cancel accepted") }
   check(child?.isRunning == false,"cancelled child remains")
  } else if mode == "stall" {
   rejected(Array(repeating:4,count:400000))
  } else {
   let value=UInt8(mode)!
   rejected(Array(repeating:value,count:400000))
  }
  print("PASS \(mode)")
 }
}
'''


class FiniteDecoderTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.temp = tempfile.TemporaryDirectory(prefix="finite-decoder-tests-")
        cls.directory = pathlib.Path(cls.temp.name)
        (cls.directory / "Mock.swift").write_text(MOCK)
        (cls.directory / "Main.swift").write_text(MAIN)
        subprocess.run([
            "swiftc", "-emit-library", "-emit-module", "-module-name", "KeeperCore",
            str(cls.directory / "Mock.swift"), str(ROOT / "Core/SirenWAV.swift"),
            "-o", str(cls.directory / "libKeeperCore.dylib"),
            "-emit-module-path", str(cls.directory / "KeeperCore.swiftmodule"),
        ], check=True, capture_output=True, text=True)
        cls.binary = cls.directory / "finite-tests"
        subprocess.run([
            "swiftc", "-I", str(cls.directory), "-L", str(cls.directory),
            "-lKeeperCore", "-Xlinker", "-rpath", "-Xlinker", str(cls.directory),
            str(ROOT / "Sources/LocalAudioDecoder.swift"), str(cls.directory / "Main.swift"),
            "-o", str(cls.binary),
        ], check=True, capture_output=True, text=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def run_case(self, mode, timeout=10):
        result = subprocess.run([str(self.binary), mode], capture_output=True, timeout=timeout)
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace")[-2000:])

    def test_valid_and_maximum_exact_wav(self):
        self.run_case("valid")

    def test_input_boundaries(self):
        self.run_case("invalid")

    def test_gap_fails_closed(self):
        self.run_case("1")

    def test_bad_pcm_size_fails_closed(self):
        self.run_case("2")

    def test_early_failure_wakes_producer(self):
        self.run_case("3")

    def test_stats_mismatch_fails_closed(self):
        self.run_case("5")

    def test_external_process_cancellation(self):
        self.run_case("cancel", timeout=20)

    def test_stalled_producer_deadline(self):
        self.run_case("stall", timeout=20)


REAL_MAIN = r'''
import Foundation
import KeeperCore
@main struct RealRunner {
 static func main() throws {
  let input=try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
  let mode=CommandLine.arguments[2]
  var bytes=Array(input)
  if mode == "maximum" { bytes=Array(repeating:bytes,count:400000/bytes.count+1).flatMap{$0};bytes=Array(bytes.prefix(400000)) }
  var child:Process?
  let result=LocalAudioDecoder.decode(bytes,onProcess:{ p in
   if let p=p { child=p;if mode == "cancel" {p.terminate()} }
  })
  if child?.isRunning == true { fatalError("child leaked") }
  if mode == "cancel" {
   if case .success=result { fatalError("cancel succeeded") };print("PASS cancellation");return
  }
  guard case let .success(wav)=result else { fatalError("real helper decode failed") }
  guard wav.count == 44+bytes.count/40*640,SirenWAV.validatePCM(Array(wav),compressedBytes:bytes.count) else { fatalError("invalid WAV") }
  if mode != "maximum" {
   let expected=Array(try Data(contentsOf:URL(fileURLWithPath:mode)))
   let actual=Array(wav.dropFirst(44))
   guard actual.count == expected.count else {fatalError("reference length mismatch")}
   for offset in stride(from:0,to:actual.count,by:2) {
    let a=Int(Int16(bitPattern:UInt16(actual[offset]) | UInt16(actual[offset+1])<<8))
    let b=Int(Int16(bitPattern:UInt16(expected[offset]) | UInt16(expected[offset+1])<<8))
    guard abs(a-b)<=1 else {fatalError("reference exceeds 1 LSB")}
   }
  }
  print("PASS real helper exact WAV/reference")
 }
}
'''


class RealFiniteDecoderTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        if not (ROOT / ".build/native/B01ASirenDecoder").is_file():
            raise unittest.SkipTest("Root-built native helper is not available")
        cls.temp = tempfile.TemporaryDirectory(prefix="finite-real-tests-")
        cls.directory = pathlib.Path(cls.temp.name)
        (cls.directory / "Main.swift").write_text(REAL_MAIN)
        core = ["SirenWAV", "SirenStreamDecoder", "SirenTimelineMetadata", "SirenTimelineDecoder"]
        subprocess.run([
            "swiftc", "-DDEBUG", "-emit-library", "-emit-module", "-module-name", "KeeperCore",
            *[str(ROOT / "Core" / (name + ".swift")) for name in core],
            "-o", str(cls.directory / "libKeeperCore.dylib"),
            "-emit-module-path", str(cls.directory / "KeeperCore.swiftmodule"),
        ], check=True, capture_output=True, text=True)
        cls.binary = cls.directory / "real-tests"
        subprocess.run([
            "swiftc", "-I", str(cls.directory), "-L", str(cls.directory),
            "-lKeeperCore", "-Xlinker", "-rpath", "-Xlinker", str(cls.directory),
            str(ROOT / "Sources/LocalAudioDecoder.swift"), str(cls.directory / "Main.swift"),
            "-o", str(cls.binary),
        ], check=True, capture_output=True, text=True)

    @classmethod
    def tearDownClass(cls):
        cls.temp.cleanup()

    def run_real(self, raw, expected):
        result = subprocess.run([str(self.binary), str(raw), str(expected)], capture_output=True, timeout=22)
        self.assertEqual(result.returncode, 0, result.stderr.decode(errors="replace")[-2000:])

    def test_five_independent_reference_vectors(self):
        reference = ROOT / "Tests/Fixtures/SirenReference"
        for name in ["tone0", "tone1", "synthetic_encoder_saturation", "checknetwork_en", "power_not_good_en"]:
            with self.subTest(name=name):
                raw = reference / (name + ".g722")
                self.assertTrue(raw.is_file(), "missing tracked public compressed fixture")
                suffix = ".ref.s16le" if name.startswith("tone") else ".s16le"
                self.run_real(raw, reference / (name + suffix))

    def test_real_maximum_and_cancel(self):
        raw = ROOT / "Tests/Fixtures/SirenReference/tone0.g722"
        self.run_real(raw, "maximum")
        self.run_real(raw, "cancel")


if __name__ == "__main__":
    unittest.main()
