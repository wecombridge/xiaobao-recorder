import Foundation

/// Minimal streaming Matroska carrier: each source packet owns its original 20 ms timestamp.
/// No codec reset, lacing, inferred timestamp, duration rewrite, or seekable output is used.
enum MatroskaSiren {
    private static func bytes(_ value:UInt64)->[UInt8] {
        let count=max(1,(64-value.leadingZeroBitCount+7)/8)
        return (0..<count).reversed().map{UInt8(truncatingIfNeeded:value >> ($0*8))}
    }
    private static func element(_ tag:UInt64,_ payload:[UInt8])->[UInt8] {
        var width=1
        while UInt64(payload.count)>=(UInt64(1) << (width*7))-1 {width+=1}
        let size=UInt64(payload.count) | (UInt64(1) << (width*7))
        return bytes(tag)+(0..<width).reversed().map{UInt8(truncatingIfNeeded:size >> ($0*8))}+payload
    }
    private static func uint(_ tag:UInt64,_ value:UInt64)->[UInt8] {element(tag,bytes(value))}
    private static func string(_ tag:UInt64,_ value:String)->[UInt8] {element(tag,Array(value.utf8))}
    static var header:Data {
        let ebml=element(0x1a45dfa3,uint(0x4286,1)+uint(0x42f7,1)+uint(0x42f2,4)+uint(0x42f3,8)+string(0x4282,"matroska")+uint(0x4287,4)+uint(0x4285,2))
        let info=element(0x1549a966,uint(0x2ad7b1,1_000_000)+string(0x4d80,"B01A local")+string(0x5741,"B01A local"))
        let wave:[UInt8]=[0x8e,0x02,1,0,0x80,0x3e,0,0,0xd0,0x07,0,0,40,0,0,0,0,0]
        let sampleRate=(0..<8).reversed().map{UInt8(truncatingIfNeeded:Double(16000).bitPattern >> ($0*8))}
        let audio=element(0xe1,element(0xb5,sampleRate)+uint(0x9f,1))
        let track=uint(0xd7,1)+uint(0x73c5,1)+uint(0x83,2)+uint(0x23e383,20_000_000)+string(0x86,"A_MS/ACM")+element(0x63a2,wave)+audio
        return Data(ebml+[0x18,0x53,0x80,0x67,0x01,0xff,0xff,0xff,0xff,0xff,0xff,0xff]+info+element(0x1654ae6b,element(0xae,track)))
    }
    static func packet<Frame:Collection>(_ frame:Frame,index:Int64)->Data where Frame.Element==UInt8 {
        precondition(frame.count==40 && index>=0 && index<=Int64.max/20)
        return Data(element(0x1f43b675,uint(0xe7,UInt64(index)*20)+element(0xa3,[0x81,0,0,0x80]+Array(frame))))
    }
}
