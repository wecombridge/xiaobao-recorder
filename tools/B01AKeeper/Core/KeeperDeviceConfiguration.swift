import Foundation
import CoreFoundation
import Darwin

/// The only private value needed by device matching. Never include build/cloud credentials.
public struct KeeperDeviceConfiguration:Sendable,Equatable,CustomStringConvertible,CustomDebugStringConvertible {
    public enum Failure:Error,LocalizedError {
        case invalid
        public var errorDescription:String?{"设备配置缺失或未通过安全检查；请使用本人确认的私有设备配置构建。"}
    }
    public let targetID:String
    public var description:String{"KeeperDeviceConfiguration(<redacted>)"}
    public var debugDescription:String{description}
    public init(targetID:String)throws {
        guard targetID.utf8.count==36,let uuid=UUID(uuidString:targetID),uuid.uuidString != "00000000-0000-0000-0000-000000000000" else{throw Failure.invalid}
        self.targetID=uuid.uuidString
    }
    public static func importDocument(_ data:Data)throws->Self {
        guard data.count>0,data.count<=16_384,
              let fields=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
              Set(fields.keys)==["schemaVersion","deviceUUID"],
              let version=fields["schemaVersion"] as? NSNumber,CFGetTypeID(version) != CFBooleanGetTypeID(),version.doubleValue==1,
              let id=fields["deviceUUID"] as? String else{throw Failure.invalid}
        return try Self(targetID:id)
    }
    public static func loadPrivateFile(_ url:URL)throws->Self {
        do {
            guard url.isFileURL else{throw Failure.invalid}
            let parent=try RecordingFolders.openDirectory(url.deletingLastPathComponent())
            let fd=openat(parent.fd,url.lastPathComponent,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
            guard fd>=0 else{throw Failure.invalid};defer{Darwin.close(fd)}
            var first=stat()
            guard fstat(fd,&first)==0,first.st_mode&S_IFMT==S_IFREG,first.st_uid==geteuid(),first.st_nlink==1,
                  first.st_mode&0o777==0o600,first.st_size>0,first.st_size<=16_384 else{throw Failure.invalid}
            var data=Data(),buffer=[UInt8](repeating:0,count:4096),offset:Int64=0
            while offset<first.st_size {
                let n=pread(fd,&buffer,min(buffer.count,Int(first.st_size-offset)),off_t(offset))
                if n<0 && errno==EINTR{continue}
                guard n>0 else{throw Failure.invalid};data.append(contentsOf:buffer.prefix(n));offset+=Int64(n)
            }
            try parent.verify();var current=stat(),path=stat()
            guard fstat(fd,&current)==0,fstatat(parent.fd,url.lastPathComponent,&path,AT_SYMLINK_NOFOLLOW)==0,
                  path.st_mode&S_IFMT==S_IFREG,path.st_dev==first.st_dev,path.st_ino==first.st_ino,path.st_nlink==1,
                  current.st_size==first.st_size,current.st_mtimespec.tv_sec==first.st_mtimespec.tv_sec,current.st_mtimespec.tv_nsec==first.st_mtimespec.tv_nsec,
                  current.st_ctimespec.tv_sec==first.st_ctimespec.tv_sec,current.st_ctimespec.tv_nsec==first.st_ctimespec.tv_nsec else{throw Failure.invalid}
            return try importDocument(data)
        }catch{throw Failure.invalid}
    }
}
