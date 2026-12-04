import Foundation

/// Incremental framecrc parser. Retains at most one incomplete (2 KiB) line, never metadata history.
struct SirenTimelineMetadata {
    enum Event:Equatable {case frame(Int64,UInt32),badPacket,saturation(Int64)}
    private var line=[UInt8]()
    private var headers=Set<String>()
    private var lastIndex:Int64 = -1
    private var sawFrame=false
    private var contexts=0,badPackets=0
    private let requireNative:Bool
    private var native=false,nativeNext:Int64=0
    private var pendingSaturation:Int64?
    init(requireNative:Bool=false){self.requireNative=requireNative}
    private static let required:[String:String]=[
        "tb":"#tb 0: 1/16000","media":"#media_type 0: audio","codec":"#codec_id 0: pcm_s16le",
        "rate":"#sample_rate 0: 16000","layout":"#channel_layout_name 0: mono"
    ]
    private static let bad="Error submitting packet to decoder: Invalid data found when processing input"
    // FFmpeg emits log contexts and message in separate writes; framecrc can be interleaved between them.
    private static let context=try! NSRegularExpression(pattern:#"\[(?:aist#0:0/siren|dec:siren) @ 0x[0-9a-fA-F]+\] "#)
    mutating func consume(_ data:Data,onEvent:(Event)throws->Void)throws {
        for byte in data {
            if byte==10 {
                guard let text=String(bytes:line,encoding:.utf8) else{throw SirenStreamDecoder.Failure.diagnostic}
                line.removeAll(keepingCapacity:true)
                try parse(text,onEvent:onEvent)
            } else {
                guard line.count<2048,byte>=32,byte<=126 else{throw SirenStreamDecoder.Failure.diagnostic}
                line.append(byte)
            }
        }
    }
    mutating func finish()throws {
        guard line.isEmpty,pendingSaturation==nil,(!requireNative || native),Set(Self.required.keys).isSubset(of:headers),contexts<=badPackets*2 else{throw SirenStreamDecoder.Failure.diagnostic}
    }
    private mutating func parse(_ original:String,onEvent:(Event)throws->Void)throws {
        if original=="#software: B01ASirenDecoder 1" {
            guard headers.isEmpty,!native else{throw SirenStreamDecoder.Failure.diagnostic}
            native=true;headers.insert("software");return
        }
        if original.hasPrefix("SIREN_") {
            guard native,Set(Self.required.keys).isSubset(of:headers) else{throw SirenStreamDecoder.Failure.diagnostic}
            let fields=original.split(separator:" ",omittingEmptySubsequences:false)
            guard fields.count>=2,fields[1].hasPrefix("frame="),let index=Int64(fields[1].dropFirst(6)),index==nativeNext,pendingSaturation==nil else{throw SirenStreamDecoder.Failure.diagnostic}
            if fields[0]=="SIREN_VALID_SATURATION",fields.count==2 {
                pendingSaturation=index;try onEvent(.saturation(index));return
            }
            if fields[0]=="SIREN_INVALID_FRAME",fields.count==3,fields[2].hasPrefix("reason="),["envelope","categories","padding","bits","tree","quantization","power","numeric"].contains(String(fields[2].dropFirst(7))),nativeNext<Int64.max {
                nativeNext+=1;badPackets+=1;try onEvent(.badPacket);return
            }
            throw SirenStreamDecoder.Failure.diagnostic
        }
        if native,(original.contains(Self.bad) || original.hasPrefix("[")) {throw SirenStreamDecoder.Failure.diagnostic}
        let matches=Self.context.matches(in:original,range:NSRange(original.startIndex...,in:original))
        contexts+=matches.count
        var text=Self.context.stringByReplacingMatches(in:original,range:NSRange(original.startIndex...,in:original),withTemplate:"")
        // Only the exact standard packet rejection is recoverable. All residual diagnostic text is fatal.
        while let range=text.range(of:Self.bad) {
            text.removeSubrange(range);badPackets+=1;try onEvent(.badPacket)
        }
        text=text.trimmingCharacters(in:.whitespaces)
        if text.isEmpty {guard !matches.isEmpty || original.contains(Self.bad) else{throw SirenStreamDecoder.Failure.diagnostic};return}
        if text.hasPrefix("#") {
            guard !sawFrame else{throw SirenStreamDecoder.Failure.diagnostic}
            if !requireNative,!native,text.hasPrefix("#software: Lavf"),text.count>15,text.dropFirst(15).split(separator:".",omittingEmptySubsequences:false).allSatisfy({!$0.isEmpty && $0.allSatisfy(\.isNumber)}),!headers.contains("software") {
                headers.insert("software");return
            }
            guard let key=Self.required.first(where:{$0.value==text})?.key,!headers.contains(key) else{throw SirenStreamDecoder.Failure.diagnostic}
            headers.insert(key);return
        }
        guard Set(Self.required.keys).isSubset(of:headers) else{throw SirenStreamDecoder.Failure.diagnostic}
        let fields=text.split(separator:",",omittingEmptySubsequences:false).map{$0.trimmingCharacters(in:.whitespaces)}
        guard fields.count==6,fields[0]=="0",let dts=Int64(fields[1]),let pts=Int64(fields[2]),dts==pts,pts>=0,pts%320==0,
              fields[3]=="320",fields[4]=="640",fields[5].hasPrefix("0x"),fields[5].count==10,UInt32(fields[5].dropFirst(2),radix:16) != nil else{throw SirenStreamDecoder.Failure.diagnostic}
        let index=pts/320
        guard index>lastIndex else{throw SirenStreamDecoder.Failure.sampleCount}
        if native {
            guard index==nativeNext,(pendingSaturation==nil || pendingSaturation==index),nativeNext<Int64.max else{throw SirenStreamDecoder.Failure.sampleCount}
            nativeNext+=1;pendingSaturation=nil
        }else if requireNative {throw SirenStreamDecoder.Failure.diagnostic}
        sawFrame=true;lastIndex=index;try onEvent(.frame(index,UInt32(fields[5].dropFirst(2),radix:16)!))
    }
}
