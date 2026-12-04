import Foundation
import Darwin
import KeeperCore

enum LocalDecodeError:Error {case unavailable,rejected,storage}

/// One lock protects the bounded accumulator, credits, and terminal result. Never call
/// into the decoder while holding it: callbacks arrive under the decoder's own lock order.
private final class FiniteDecoderOutput:@unchecked Sendable {
    private let condition=NSCondition()
    private let expectedBytes:Int
    private var pcm=Data()
    private var credits=64
    private var failed=false
    private var completion:Result<SirenTimelineDecoder.Statistics,SirenTimelineDecoder.Failure>?
    init(expectedBytes:Int) {self.expectedBytes=expectedBytes;pcm.reserveCapacity(expectedBytes)}
    func admit(_ frame:Data,index:Int64)->Bool {
        condition.lock();defer{condition.unlock()}
        guard !failed,completion==nil,frame.count==640,index==Int64(pcm.count/640),
              frame.count<=expectedBytes-pcm.count else {
            failed=true;condition.broadcast();return false
        }
        pcm.append(frame);credits+=1;condition.signal();return true
    }
    func rejectGap()->Bool {
        condition.lock();failed=true;condition.broadcast();condition.unlock();return false
    }
    func complete(_ result:Result<SirenTimelineDecoder.Statistics,SirenTimelineDecoder.Failure>) {
        condition.lock();completion=result;condition.broadcast();condition.unlock()
    }
    func takeCredit(until deadline:Date)->Bool {
        condition.lock();defer{condition.unlock()}
        while credits==0,!failed,completion==nil {
            guard condition.wait(until:deadline) else{return false}
        }
        guard !failed,completion==nil,Date()<deadline else{return false}
        credits-=1;return true
    }
    @discardableResult func wait(until deadline:Date)->Bool {
        condition.lock();defer{condition.unlock()}
        while completion==nil {
            guard condition.wait(until:deadline) else{return completion != nil}
        }
        return true
    }
    func validatedPCM(compressedBytes:Int)->Data? {
        condition.lock();defer{condition.unlock()}
        guard !failed,case let .success(stats)?=completion,
              stats.compressedBytes==compressedBytes,stats.pcmBytes==expectedBytes,
              stats.missingFrames==0,pcm.count==expectedBytes else{return nil}
        return pcm
    }
}

/// Bounded in-memory adapter around the same stateful native decoder used by long recordings.
enum LocalAudioDecoder {
    static func decode(_ frames:[UInt8],onProcess:@escaping(Process?)->Void={_ in})->Result<Data,LocalDecodeError> {
        guard !frames.isEmpty,frames.count%40==0,frames.count<=400_000 else{return .failure(.rejected)}
        let expectedBytes=frames.count/40*640
        guard expectedBytes<=6_400_000 else{return .failure(.rejected)}
        let deadline=Date().addingTimeInterval(15)
        let output=FiniteDecoderOutput(expectedBytes:expectedBytes)
        let decoder:SirenTimelineDecoder
        do {
            decoder=try SirenTimelineDecoder(maxQueuedInputBytes:65_536,
                onFrame:{output.admit($0,index:$1)},onGap:{_,_ in output.rejectGap()},
                onComplete:{output.complete($0)})
        }catch{return .failure(.unavailable)}
        defer{onProcess(nil)}
        // Cancellation closes the pipes, terminates, then escalates to SIGKILL after two
        // seconds in Core. All adapter waits are finite, including early producer failure.
        func stop() {
            decoder.cancel()
            _=output.wait(until:Date().addingTimeInterval(3))
            if let child=decoder.runningProcess,child.isRunning {
                _=Darwin.kill(child.processIdentifier,SIGKILL)
                _=output.wait(until:Date().addingTimeInterval(1))
            }
        }
        do {
            try decoder.start()
            onProcess(decoder.runningProcess)
            // At most 64 unacknowledged source frames (2560 B), below Core's hard
            // 65536 B input budget. Completion broadcasts even if no frame was emitted.
            for offset in stride(from:0,to:frames.count,by:40) {
                guard output.takeCredit(until:deadline) else{stop();return .failure(.rejected)}
                try decoder.append(Array(frames[offset..<offset+40]))
            }
            decoder.finish()
            guard output.wait(until:deadline),let pcm=output.validatedPCM(compressedBytes:frames.count) else {
                stop();return .failure(.rejected)
            }
            func le(_ value:Int,_ count:Int)->Data {Data((0..<count).map{UInt8((value>>(8*$0))&255)})}
            var wav=Data("RIFF".utf8)
            wav.append(le(36+pcm.count,4));wav.append(Data("WAVEfmt ".utf8))
            wav.append(le(16,4));wav.append(le(1,2));wav.append(le(1,2))
            wav.append(le(16000,4));wav.append(le(32000,4));wav.append(le(2,2));wav.append(le(16,2))
            wav.append(Data("data".utf8));wav.append(le(pcm.count,4));wav.append(pcm)
            guard wav.count==44+expectedBytes,SirenWAV.validatePCM(Array(wav),compressedBytes:frames.count) else {
                return .failure(.rejected)
            }
            return .success(wav)
        }catch{stop();return .failure(.rejected)}
    }
}
