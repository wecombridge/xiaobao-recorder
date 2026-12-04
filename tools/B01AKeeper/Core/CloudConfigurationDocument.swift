import Foundation
import Darwin

public enum CloudConfigurationError:String,Error,LocalizedError {
    case invalidDocument,missingFields,invalidValues,unsupportedService
    public var errorDescription:String? {
        switch self {
        case .invalidDocument:return "配置文件格式不正确，未导入任何内容。"
        case .missingFields:return "请完整填写转写密钥和OSS配置。"
        case .invalidValues:return "配置内容不合法，请检查密钥、存储区域和目录。"
        case .unsupportedService:return "当前版本仅支持中国区阿里云Paraformer-v2与Qwen Plus。"
        }
    }
}
/// Secret-bearing, intentionally NOT Codable. Only explicit keychainData() serializes it.
/// Never persist this document to preferences, support exports, logs or recording tasks.
public struct CloudConfigurationFields:Sendable,CustomStringConvertible,CustomDebugStringConvertible {
    public let apiKey:String
    public let accessKeyID:String
    public let accessKeySecret:String
    public let endpoint:String
    public let bucket:String
    public let prefix:String
    public let apiBase:String
    public var description:String {"CloudConfigurationFields(<redacted>)"}
    public var debugDescription:String {description}
    public var publicPreferences:[String:String] {["endpoint":endpoint,"bucket":bucket,"prefix":prefix,"apiBase":apiBase]}

    public init(apiKey:String,accessKeyID:String,accessKeySecret:String,endpoint:String,bucket:String,prefix:String="recordings",apiBase:String="https://dashscope.aliyuncs.com") throws {
        func match(_ s:String,_ p:String)->Bool{s.range(of:p,options:.regularExpression) != nil}
        let rawEndpoint=endpoint.trimmingCharacters(in:.whitespacesAndNewlines)
        let normalized=rawEndpoint.hasPrefix("https://") ? rawEndpoint:"https://"+rawEndpoint
        guard let u=URLComponents(string:normalized),u.scheme=="https",let host=u.host,
              match(host,"^oss-cn-[a-z0-9-]+\\.aliyuncs\\.com$"),u.user==nil,u.password==nil,u.port==nil,
              u.path.isEmpty,u.query==nil,u.fragment==nil,
              match(bucket,"^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$"),
              match(apiKey,"^[A-Za-z0-9._-]{8,4096}$"),match(accessKeyID,"^[A-Za-z0-9_-]{5,128}$"),
              accessKeySecret.utf8.count>=8,accessKeySecret.utf8.count<=512,
              accessKeySecret.unicodeScalars.allSatisfy({$0.value>=33 && $0.value<=126}),
              prefix.utf8.count<=256,!prefix.isEmpty,
              prefix.split(separator:"/",omittingEmptySubsequences:false).allSatisfy({!$0.isEmpty && $0 != "." && $0 != ".." && match(String($0),"^[A-Za-z0-9._-]+$")})
        else{throw CloudConfigurationError.invalidValues}
        guard let api=URLComponents(string:apiBase.trimmingCharacters(in:.whitespacesAndNewlines)),api.scheme=="https",let apiHost=api.host,
              apiHost=="dashscope.aliyuncs.com" || match(apiHost,"^llm-[a-z0-9-]+\\.cn-beijing\\.maas\\.aliyuncs\\.com$"),
              api.user==nil,api.password==nil,api.port==nil,api.query==nil,api.fragment==nil,["","/"].contains(api.path)
        else{throw CloudConfigurationError.unsupportedService}
        self.apiBase="https://"+apiHost
        self.apiKey=apiKey;self.accessKeyID=accessKeyID;self.accessKeySecret=accessKeySecret
        self.endpoint=normalized;self.bucket=bucket;self.prefix=prefix
    }
    public static func importDocument(_ data:Data) throws -> Self {
        guard data.count<=16_384,let object=try? JSONSerialization.jsonObject(with:data),let fields=object as? [String:Any] else{throw CloudConfigurationError.invalidDocument}
        if let base=fields["api_base"],!(base is String){throw CloudConfigurationError.invalidDocument}
        for (key,expected) in [("asr_model","paraformer-v2"),("llm_model","qwen-plus")] {
            if let actual=fields[key],actual as? String != expected{throw CloudConfigurationError.unsupportedService}
        }
        func required(_ name:String)throws->String{guard let s=fields[name] as? String,!s.isEmpty else{throw CloudConfigurationError.missingFields};return s}
        return try Self(apiKey:required("dashscope_api_key"),accessKeyID:required("oss_access_key_id"),accessKeySecret:required("oss_access_key_secret"),endpoint:required("oss_endpoint"),bucket:required("oss_bucket"),prefix:(fields["oss_dir"] as? String) ?? "recordings",apiBase:(fields["api_base"] as? String) ?? "https://dashscope.aliyuncs.com")
    }
    /// Explicit user-selected local private file. No path re-resolution or ancestor links.
    public static func importPrivateFile(_ url:URL)throws->Self {
        guard url.isFileURL,(try? url.resourceValues(forKeys:[.volumeIsLocalKey]).volumeIsLocal)==true else{throw CloudConfigurationError.invalidDocument}
        let parent=try RecordingFolders.openDirectory(url.deletingLastPathComponent())
        let fd=openat(parent.fd,url.lastPathComponent,O_RDONLY|O_NOFOLLOW|O_CLOEXEC|O_NONBLOCK)
        guard fd>=0 else{throw CloudConfigurationError.invalidDocument};defer{Darwin.close(fd)}
        var initial=stat();guard fstat(fd,&initial)==0,initial.st_mode&S_IFMT==S_IFREG,initial.st_uid==geteuid(),initial.st_nlink==1,
              initial.st_mode&0o777==0o600,initial.st_size>0,initial.st_size<=16_384 else{throw CloudConfigurationError.invalidDocument}
        var data=Data(),offset:Int64=0,buffer=[UInt8](repeating:0,count:4096)
        while offset<initial.st_size {
            let n=pread(fd,&buffer,min(buffer.count,Int(initial.st_size-offset)),off_t(offset))
            if n<0 && errno==EINTR{continue}
            guard n>0 else{throw CloudConfigurationError.invalidDocument};data.append(contentsOf:buffer.prefix(n));offset+=Int64(n)
        }
        try parent.verify();var current=stat(),path=stat()
        guard fstat(fd,&current)==0,fstatat(parent.fd,url.lastPathComponent,&path,AT_SYMLINK_NOFOLLOW)==0,
              path.st_mode&S_IFMT==S_IFREG,path.st_dev==initial.st_dev,path.st_ino==initial.st_ino,path.st_nlink==1,
              current.st_size==initial.st_size,current.st_mtimespec.tv_sec==initial.st_mtimespec.tv_sec,
              current.st_mtimespec.tv_nsec==initial.st_mtimespec.tv_nsec,current.st_ctimespec.tv_sec==initial.st_ctimespec.tv_sec,
              current.st_ctimespec.tv_nsec==initial.st_ctimespec.tv_nsec else{throw CloudConfigurationError.invalidDocument}
        return try importDocument(data)
    }
    /// Call only to pass bytes directly to the macOS Keychain API, never a file writer.
    public func keychainData() throws -> Data {
        try JSONSerialization.data(withJSONObject:["dashscope_api_key":apiKey,"oss_access_key_id":accessKeyID,"oss_access_key_secret":accessKeySecret,"oss_endpoint":endpoint,"oss_bucket":bucket,"oss_dir":prefix,"api_base":apiBase],options:[.sortedKeys])
    }
}
