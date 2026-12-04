public enum SirenWAVError: Error { case invalidInput }

/// Interoperability wrapper, not a codec. The carrier MUST be decoded as generic Siren.
public enum SirenWAV {
    static func le(_ value:Int,_ length:Int)->[UInt8] { (0..<length).map{UInt8((value>>(8*$0))&255)} }
    static func number(_ bytes:[UInt8],_ offset:Int,_ count:Int)->Int {
        (0..<count).reduce(0){$0 | (Int(bytes[offset+$1])<<(8*$1))}
    }
    public static func carrier(_ compressed:[UInt8]) throws -> [UInt8] {
        guard !compressed.isEmpty,compressed.count%40==0,compressed.count<=400000 else{throw SirenWAVError.invalidInput}
        let format=le(0x028E,2)+le(1,2)+le(16000,4)+le(2000,4)+le(40,2)+le(0,2)+le(0,2)
        var body=Array("WAVEfmt ".utf8)+le(format.count,4)+format
        body += Array("fact".utf8)+le(4,4)+le(compressed.count/40*320,4)
        body += Array("data".utf8)+le(compressed.count,4)+compressed
        return Array("RIFF".utf8)+le(body.count,4)+body
    }
    public static func validatePCM(_ bytes:[UInt8],compressedBytes:Int)->Bool {
        guard compressedBytes>0,compressedBytes<=400000,compressedBytes%40==0,
              bytes.count>=44,bytes.count<=6500000,Array(bytes[0..<4])==Array("RIFF".utf8),
              Array(bytes[8..<12])==Array("WAVE".utf8),number(bytes,4,4)==bytes.count-8 else{return false}
        var offset=12,sawFormat=false,sawData=false
        while offset+8<=bytes.count {
            let size=number(bytes,offset+4,4),start=offset+8
            guard size<=bytes.count-start else{return false}
            let tag=Array(bytes[offset..<offset+4])
            if tag==Array("fmt ".utf8) {
                guard !sawFormat,size>=16,number(bytes,start,2)==1,number(bytes,start+2,2)==1,
                      number(bytes,start+4,4)==16000,number(bytes,start+8,4)==32000,
                      number(bytes,start+12,2)==2,number(bytes,start+14,2)==16 else{return false}
                sawFormat=true
            } else if tag==Array("data".utf8) {
                guard !sawData,size==compressedBytes/40*640 else{return false};sawData=true
            }
            offset=start+size+(size&1)
        }
        return sawFormat && sawData && offset==bytes.count
    }
}
