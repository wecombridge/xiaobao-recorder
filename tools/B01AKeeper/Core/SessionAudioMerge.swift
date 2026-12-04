import Foundation
import CryptoKit
import Darwin

/// Offline PCM concatenation only: never decodes, resamples or touches ACK/codec state.
/// Only versioned, complete fixed-directory sessions can be processed automatically.
public enum SessionAudioMerge {
    public static func checkedRIFFSize(pcmBytes: Int64) throws -> UInt32 {
        guard pcmBytes >= 0, pcmBytes % 2 == 0 else { throw SessionStorageError.invalidWAV }
        guard pcmBytes <= Int64(UInt32.max) - 36 else { throw SessionStorageError.riffLimitExceeded }
        return UInt32(pcmBytes + 36)
    }
    static func header(_ bytes: Int64) throws -> Data {
        let riff = try checkedRIFFSize(pcmBytes: bytes)
        var data = Data()
        func text(_ value: String) { data.append(contentsOf: value.utf8) }
        func u16(_ value: UInt16) { data.append(UInt8(value & 255)); data.append(UInt8(value >> 8)) }
        func u32(_ value: UInt32) { for shift in stride(from: 0, to: 32, by: 8) { data.append(UInt8((value >> shift) & 255)) } }
        text("RIFF"); u32(riff); text("WAVEfmt "); u32(16); u16(1); u16(1)
        u32(16000); u32(32000); u16(2); u16(16); text("data"); u32(UInt32(bytes))
        return data
    }
    static func hex(_ digest: SHA256.Digest) -> String { digest.map { String(format: "%02x", $0) }.joined() }
    static func digest(_ data: Data) -> String { hex(SHA256.hash(data: data)) }
    static func hash(_ file: SessionIO.File) throws -> String {
        var hasher = SHA256(), offset: Int64 = 0
        while offset < file.initial.st_size {
            let data = try file.read(offset: offset, count: Int(min(65536, file.initial.st_size - offset)))
            hasher.update(data: data); offset += Int64(data.count)
        }
        try file.verify()
        return hex(hasher.finalize())
    }
    @discardableResult public static func merge(session: SessionRecord) throws -> URL {
        guard !session.isLegacySplit else { throw SessionStorageError.legacySplit }
        guard session.canProcess else { throw SessionStorageError.incompleteSession }
        let directory = try SessionIO.directory(session.directory)
        guard UInt64(directory.device) == session.device, UInt64(directory.inode) == session.inode else { throw SessionStorageError.changedDuringRead }
        let lock = try SessionIO.Lock(directory, name: ".merge.lock")
        let inspection = try SessionLibrary.inspect(directory)
        guard inspection.sourceIdentities == session.sourceIdentities else { throw SessionStorageError.changedDuringRead }
        _ = try checkedRIFFSize(pcmBytes: inspection.totalPCMBytes)
        let expectedHeader = try header(inspection.totalPCMBytes)
        let manifestHash = try hash(inspection.manifestFile), journalHash = try hash(inspection.journalFile)
        // Read sources once in bounded chunks. Hash the exact concatenation including its canonical header.
        func copy(_ destination: SessionIO.File?) throws -> String {
            var hasher = SHA256(); hasher.update(data: expectedHeader)
            if let destination { try SessionIO.write(destination.fd, expectedHeader) }
            for segment in inspection.segments {
                try lock.verify()
                let file = try SessionIO.File(directory, segment.name)
                guard SessionIO.same(file.initial, segment.info),
                      try file.read(offset: 0, count: 44) == header(segment.pcmBytes) else { throw SessionStorageError.invalidWAV }
                var offset: Int64 = 44
                while offset < file.initial.st_size {
                    let bytes = try file.read(offset: offset, count: Int(min(65536, file.initial.st_size - offset)))
                    hasher.update(data: bytes)
                    if let destination { try destination.verify(content: false); try SessionIO.write(destination.fd, bytes) }
                    offset += Int64(bytes.count)
                }
                try file.verify()
            }
            try inspection.verify(); try lock.verify()
            return hex(hasher.finalize())
        }
        let result = directory.url.appendingPathComponent("audio.wav")
        if try SessionIO.info(directory, "audio.wav") != nil {
            // A pre-existing output without a matching durable ownership receipt is never overwritten.
            let receiptFile = try SessionIO.File(directory, "audio.merge.json")
            let receipt = try SessionIO.json(receiptFile.bounded(16384))
            let audio = try SessionIO.File(directory, "audio.wav")
            guard receipt["schemaVersion"] as? Int == 1, receipt["sessionID"] as? String == session.id,
                  receipt["manifestSHA256"] as? String == manifestHash, receipt["eventsSHA256"] as? String == journalHash,
                  try SessionLibrary.integer(receipt, "pcmBytes") == inspection.totalPCMBytes,
                  receipt["device"] as? UInt64 == UInt64(audio.initial.st_dev), receipt["inode"] as? UInt64 == UInt64(audio.initial.st_ino),
                  audio.initial.st_mode & 0o777 == 0o600, audio.initial.st_size == inspection.totalPCMBytes + 44,
                  try audio.read(offset: 0, count: 44) == expectedHeader else { throw SessionStorageError.invalidMetadata }
            let sourceHash = try copy(nil)
            guard receipt["sha256"] as? String == sourceHash, try hash(audio) == sourceHash else { throw SessionStorageError.changedDuringRead }
            try receiptFile.verify(); try inspection.verify(); try lock.verify()
            return result
        }
        guard try SessionIO.info(directory, "audio.merge.json") == nil else { throw SessionStorageError.alreadyExists }
        var outputHash = ""
        _ = try SessionIO.atomic(directory, name: "audio.wav") { file in outputHash = try copy(file) }
        let output = try SessionIO.File(directory, "audio.wav")
        guard output.initial.st_size == inspection.totalPCMBytes + 44, try hash(output) == outputHash else { throw SessionStorageError.io }
        try inspection.verify(); try lock.verify()
        let receipt: [String: Any] = ["schemaVersion": 1, "sessionID": session.id, "pcmBytes": inspection.totalPCMBytes,
                                      "sha256": outputHash, "manifestSHA256": manifestHash, "eventsSHA256": journalHash,
                                      "device": UInt64(output.initial.st_dev), "inode": UInt64(output.initial.st_ino)]
        _ = try SessionIO.atomic(directory, name: "audio.merge.json") { file in
            try SessionIO.write(file.fd, SessionIO.encode(receipt))
        }
        try output.verify(); try inspection.verify(); try lock.verify()
        return result
    }
}
