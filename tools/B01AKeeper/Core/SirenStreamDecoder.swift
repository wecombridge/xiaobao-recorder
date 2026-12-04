import Foundation
import Darwin

/// A single local decoder process for the whole recording; codec state survives segment rotation.
/// Callbacks run on a private serial queue. onPCM must only admit to a bounded downstream queue.
public final class SirenStreamDecoder:@unchecked Sendable {
    public enum Failure:String,Error,Sendable {case unavailable,invalidState,invalidFrame,backpressure,launch,process,diagnostic,timeout,cancelled,sampleCount,readFailure}
    public struct Statistics:Sendable,Equatable {
        public let compressedBytes:Int
        public let pcmBytes:Int
    }
    private let process=Process(),stdinPipe=Pipe(),stdoutPipe=Pipe(),stderrPipe=Pipe()
    private let inputQueue=DispatchQueue(label:"B01AKeeper.decoder.input")
    private let stateQueue=DispatchQueue(label:"B01AKeeper.decoder.state")
    private let outputQueue=DispatchQueue(label:"B01AKeeper.decoder.output",qos:.userInitiated)
    private let errorQueue=DispatchQueue(label:"B01AKeeper.decoder.errors")
    private let lock=NSLock()
    private let binary:URL
    private let inputLimit:Int
    private let outputLimit=1_048_576
    private let onPCM:(Data)->Bool
    private let onComplete:(Result<Statistics,Failure>)->Void
    // Nil in production; permits deterministic scheduling tests without replacing the executable.
    var inputAdmissionHook:(()->Void)?
    // Protected by lock; never retain unbounded audio or stderr.
    private var started=false,accepting=false,finishing=false,completed=false
    private var inputPending=0,outputPending=0,acceptedBytes=0,stderrCount=0
    private var firstFailure:Failure?
    // Confined to stateQueue.
    private var outputEOF=false,errorEOF=false,inputClosed=false
    private var exitStatus:Int32?
    private var pcmBytes=0
    private var oddPCM:UInt8?

    public init(maxQueuedInputBytes:Int=65_536,onPCM:@escaping(Data)->Bool,onComplete:@escaping(Result<Statistics,Failure>)->Void) throws {
        guard maxQueuedInputBytes>=40,maxQueuedInputBytes<=1_048_576 else{throw Failure.invalidState}
        guard let path=["/opt/homebrew/bin/ffmpeg","/usr/local/bin/ffmpeg"].first(where:{FileManager.default.isExecutableFile(atPath:$0)}) else{throw Failure.unavailable}
        binary=URL(fileURLWithPath:path);inputLimit=maxQueuedInputBytes
        self.onPCM=onPCM;self.onComplete=onComplete
    }
    public var queuedInputBytes:Int {lock.lock();defer{lock.unlock()};return inputPending}
    public var queuedOutputBytes:Int {lock.lock();defer{lock.unlock()};return outputPending}
    private var fault:Failure? {lock.lock();defer{lock.unlock()};return firstFailure}

    public func start() throws {
        let header=Data(try SirenWAV.carrier(Array(repeating:0,count:40)).prefix(58))
        lock.lock()
        guard !started,!completed,firstFailure==nil else{lock.unlock();throw Failure.invalidState}
        started=true
        // Linearize launch/header admission with append/cancel; no audio can precede the header.
        process.executableURL=binary
        // Declared one-frame length is deliberately ignored; EOF closes the real stream.
        // This avoids a fake 0xffffffff RIFF size warning and does not trim later frames.
        process.arguments=["-nostdin","-hide_banner","-v","warning","-xerror","-protocol_whitelist","pipe", "-f","wav","-ignore_length","1","-probesize","32","-analyzeduration","0","-max_size","40","-c:a","siren","-i","pipe:0","-map","0:a:0","-c:a","pcm_s16le","-f","s16le","-flush_packets","1","pipe:1"]
        process.environment=["LC_ALL":"C","LANG":"C","PATH":"/usr/bin:/bin"]
        process.standardInput=stdinPipe;process.standardOutput=stdoutPipe;process.standardError=stderrPipe
        // Per-FD suppression, not a process-wide SIGPIPE handler.
        guard fcntl(stdinPipe.fileHandleForWriting.fileDescriptor,F_SETNOSIGPIPE,1)==0 else{
            accepting=false;firstFailure = .launch;lock.unlock();throw Failure.launch
        }
        process.terminationHandler={ [weak self] p in
            guard let s=self else{return}
            s.stateQueue.async{[weak s] in
                guard let s=s else{return};s.exitStatus=p.terminationStatus
                s.lock.lock();let ending=s.finishing || s.firstFailure != nil;s.lock.unlock()
                if !ending{s.fail(.process)}
                s.checkCompletion()
            }
        }
        do {try process.run()} catch {
            accepting=false;firstFailure = .launch;lock.unlock();throw Failure.launch
        }
        startReader(stdoutPipe.fileHandleForReading,errors:false)
        startReader(stderrPipe.fileHandleForReading,errors:true)
        inputQueue.async{[weak self] in
            guard let s=self,s.fault==nil else{return}
            do {try s.stdinPipe.fileHandleForWriting.write(contentsOf:header)}catch{s.fail(.process)}
        }
        accepting=true;lock.unlock()
    }
    public func append(_ compressed:[UInt8]) throws {
        guard !compressed.isEmpty,compressed.count%40==0 else{throw Failure.invalidFrame}
        lock.lock()
        guard started,accepting,!completed,firstFailure==nil else{lock.unlock();throw Failure.invalidState}
        guard compressed.count<=inputLimit-inputPending,
              compressed.count<=Int(UInt32.max)-acceptedBytes else{lock.unlock();throw Failure.backpressure}
        inputPending+=compressed.count;acceptedBytes+=compressed.count
        inputAdmissionHook?()
        let data=Data(compressed)
        // Admission and queue order share the lock with finish/cancel. No accepted tail can follow EOF.
        inputQueue.async{[weak self] in
            guard let s=self else{return}
            defer{s.lock.lock();s.inputPending-=data.count;s.lock.unlock()}
            guard s.fault==nil else{return}
            do {try s.stdinPipe.fileHandleForWriting.write(contentsOf:data)}catch{s.fail(.process)}
        }
        lock.unlock()
    }
    public func finish() {
        lock.lock()
        guard started else{lock.unlock();fail(.invalidState);return}
        guard !finishing,!completed,firstFailure==nil else{lock.unlock();return}
        finishing=true;accepting=false
        closeInputAfterQueuedFrames()
        lock.unlock()
        DispatchQueue.global().asyncAfter(deadline:.now()+10){[weak self] in
            guard let s=self else{return}
            s.lock.lock();let waiting = !s.completed;s.lock.unlock()
            if waiting{s.fail(.timeout)}
        }
    }
    public func cancel() {fail(.cancelled)}

    private func closeInputAfterQueuedFrames() {
        inputQueue.async{[weak self] in
            guard let s=self else{return}
            try? s.stdinPipe.fileHandleForWriting.close()
            s.stateQueue.async{[weak s] in s?.inputClosed=true;s?.checkCompletion()}
        }
    }
    private func fail(_ failure:Failure) {
        lock.lock()
        guard !completed,firstFailure==nil else{lock.unlock();return}
        firstFailure=failure;accepting=false
        let wasStarted=started;lock.unlock()
        if !wasStarted {
            stateQueue.async{[weak self] in
                guard let s=self else{return}
                s.outputEOF=true;s.errorEOF=true;s.inputClosed=true;s.exitStatus = -1;s.checkCompletion()
            }
            return
        }
        closeInputAfterQueuedFrames()
        if process.isRunning{process.terminate()}
        let child=process
        DispatchQueue.global().asyncAfter(deadline:.now()+2){if child.isRunning{_ = Darwin.kill(child.processIdentifier,SIGKILL)}}
    }
    private func startReader(_ handle:FileHandle,errors:Bool) {
        let queue=errors ? errorQueue : outputQueue
        queue.async{[weak self,handle] in
            let fd=handle.fileDescriptor
            var buffer=Array(repeating:UInt8(0),count:32_768)
            while true {
                let count=Darwin.read(fd,&buffer,buffer.count)
                if count>0 {
                    let data=Data(buffer.prefix(count))
                    if errors{self?.receiveDiagnostics(data)}else{self?.admitPCM(data)}
                }else if count==0 {
                    self?.readerEnded(errors:errors);return
                }else if errno != EINTR {
                    self?.fail(.readFailure);self?.readerEnded(errors:errors);return
                }
            }
        }
    }
    private func receiveDiagnostics(_ data:Data) {
        lock.lock();stderrCount=min(65_537,stderrCount+data.count);let overflow=stderrCount>65_536;lock.unlock()
        if overflow || data.contains(where:{![9,10,13,32].contains($0)}) {fail(.diagnostic)}
    }
    private func admitPCM(_ data:Data) {
        lock.lock()
        guard firstFailure==nil,!completed else{lock.unlock();return}
        guard data.count<=outputLimit-outputPending else{lock.unlock();fail(.backpressure);return}
        outputPending+=data.count;lock.unlock()
        stateQueue.async{[weak self] in
            guard let s=self else{return}
            defer{s.lock.lock();s.outputPending-=data.count;s.lock.unlock()}
            guard s.fault==nil else{return}
            var block=Data()
            if let byte=s.oddPCM{block.append(byte);s.oddPCM=nil}
            block.append(data)
            if block.count%2 != 0{s.oddPCM=block.removeLast()}
            guard !block.isEmpty else{return}
            s.lock.lock();let maximumPCM=s.acceptedBytes/40*640;s.lock.unlock()
            guard block.count<=maximumPCM-s.pcmBytes else{s.fail(.sampleCount);return}
            guard s.onPCM(block) else{s.fail(.backpressure);return}
            s.pcmBytes+=block.count
        }
    }
    private func readerEnded(errors:Bool) {
        stateQueue.async{[weak self] in
            guard let s=self else{return}
            if errors{s.errorEOF=true}else{s.outputEOF=true}
            s.checkCompletion()
        }
    }
    private func checkCompletion() {
        guard outputEOF,errorEOF,inputClosed,let status=exitStatus else{return}
        lock.lock()
        guard !completed else{lock.unlock();return}
        let accepted=acceptedBytes,finishingNormally=finishing
        var error=firstFailure
        if error==nil && (!finishingNormally || status != 0){error = .process}
        if error==nil && (accepted==0 || oddPCM != nil || pcmBytes != accepted/40*640){error = .sampleCount}
        completed=true;accepting=false;lock.unlock()
        if let error=error{onComplete(.failure(error))}
        else{onComplete(.success(.init(compressedBytes:accepted,pcmBytes:pcmBytes)))}
    }
    deinit {
        try? stdinPipe.fileHandleForWriting.close()
        if process.isRunning{
            process.terminate()
            let child=process
            DispatchQueue.global().asyncAfter(deadline:.now()+2){if child.isRunning{_ = Darwin.kill(child.processIdentifier,SIGKILL)}}
        }
    }
}
