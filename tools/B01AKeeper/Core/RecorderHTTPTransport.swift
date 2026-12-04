import Foundation
import CryptoKit
import Darwin

/// Foreground transport: upload directly from a local file, never spool signed headers/body.
/// Each request owns an ephemeral session and a serial delegate with a bounded response buffer.
public struct RecorderHTTPTransport:RecorderCloudTransport {
    private let configurationFactory:@Sendable ()->URLSessionConfiguration
    public init(configurationFactory:@escaping @Sendable ()->URLSessionConfiguration = { .ephemeral }) {
        self.configurationFactory=configurationFactory
    }
    public func send(_ request:RecorderCloudRequest) async throws -> RecorderCloudResponse {
        guard let u=URLComponents(url:request.url,resolvingAgainstBaseURL:false),u.scheme=="https",
              let host=u.host,host.hasSuffix(".aliyuncs.com"),u.user==nil,u.password==nil,u.port==nil,u.fragment==nil,
              host.range(of:"^[a-z0-9.-]+$",options:.regularExpression) != nil,
              ["GET","HEAD","PUT","POST"].contains(request.method),request.maxResponseBytes>0,request.maxResponseBytes<=16*1024*1024,
              !(request.body != nil && request.uploadFile != nil)
        else{throw RecorderCloudError.invalidInput}
        for (key,value) in request.headers {
            guard !key.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)}),
                  !value.unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)}) else{throw RecorderCloudError.invalidInput}
            if key.lowercased()=="authorization",value.hasPrefix("Bearer "),host != "dashscope.aliyuncs.com",host.range(of:"^llm-[a-z0-9-]+\\.cn-beijing\\.maas\\.aliyuncs\\.com$",options:.regularExpression)==nil{throw RecorderCloudError.invalidInput}
        }
        let upload:RecorderHTTPUpload?
        if let file=request.uploadFile {
            guard request.method=="PUT",let hash=request.headers["x-oss-meta-sha256"] else{throw RecorderCloudError.invalidInput}
            upload=try RecorderHTTPUpload(url:file)
            try upload?.authorize(sha256:hash)
            if let length=request.headers["Content-Length"],Int64(length) != upload?.byteCount{throw RecorderCloudError.invalidInput}
        }else{upload=nil}
        var network=URLRequest(url:request.url,cachePolicy:.reloadIgnoringLocalAndRemoteCacheData,timeoutInterval:120)
        network.httpMethod=request.method;network.allHTTPHeaderFields=request.headers;network.httpBody=request.body
        let config=configurationFactory();config.urlCache=nil;config.httpCookieStorage=nil;config.urlCredentialStorage=nil;config.httpAdditionalHeaders=nil;config.httpShouldSetCookies=false
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest=120;config.timeoutIntervalForResource=1200
        let operation=RecorderHTTPRequestOperation(limit:request.maxResponseBytes)
        return try await withTaskCancellationHandler(operation:{
            try await withCheckedThrowingContinuation{operation.start(request:network,upload:upload,configuration:config,continuation:$0)}
        },onCancel:{operation.cancel()})
    }
}
private final class RecorderHTTPRequestOperation:NSObject,URLSessionDataDelegate,@unchecked Sendable {
    private let lock=NSLock()
    private let limit:Int
    private var bytes=Data()
    private var response:HTTPURLResponse?
    private var continuation:CheckedContinuation<RecorderCloudResponse,Error>?
    private var session:URLSession?
    private var task:URLSessionTask?
    private var upload:RecorderHTTPUpload?
    private var finished=false
    init(limit:Int){self.limit=limit}
    func start(request:URLRequest,upload:RecorderHTTPUpload?,configuration:URLSessionConfiguration,continuation:CheckedContinuation<RecorderCloudResponse,Error>){
        lock.lock()
        if finished{lock.unlock();continuation.resume(throwing:RecorderCloudError.transport);return}
        self.continuation=continuation;self.upload=upload
        let queue=OperationQueue();queue.maxConcurrentOperationCount=1
        let session=URLSession(configuration:configuration,delegate:self,delegateQueue:queue);self.session=session
        let task:URLSessionTask
        if upload != nil{task=session.uploadTask(withStreamedRequest:request)}else{task=session.dataTask(with:request)}
        self.task=task;lock.unlock();task.resume()
    }
    func cancel(){finish(.failure(RecorderCloudError.transport))}
    private func finish(_ result:Result<RecorderCloudResponse,Error>){
        lock.lock();guard !finished else{lock.unlock();return};finished=true
        let continuation=self.continuation,session=self.session;self.continuation=nil;self.session=nil;self.task=nil
        lock.unlock();session?.invalidateAndCancel();continuation?.resume(with:result)
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,needNewBodyStream completionHandler:@escaping (InputStream?)->Void){
        lock.lock();let upload=self.upload;let done=finished;lock.unlock()
        guard !done,let upload else{completionHandler(nil);return}
        do{completionHandler(try upload.stream())}catch{completionHandler(nil);finish(.failure(RecorderCloudError.invalidInput))}
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,willPerformHTTPRedirection response:HTTPURLResponse,newRequest request:URLRequest,completionHandler:@escaping (URLRequest?)->Void){
        completionHandler(nil);finish(.failure(RecorderCloudError.protocolViolation))
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive response:URLResponse,completionHandler:@escaping (URLSession.ResponseDisposition)->Void){
        guard let http=response as? HTTPURLResponse else{completionHandler(.cancel);finish(.failure(RecorderCloudError.protocolViolation));return}
        guard !(300..<400).contains(http.statusCode) else{completionHandler(.cancel);finish(.failure(RecorderCloudError.protocolViolation));return}
        guard dataTask.originalRequest?.httpMethod=="HEAD" || response.expectedContentLength<=Int64(limit) else{completionHandler(.cancel);finish(.failure(RecorderCloudError.oversizedResponse));return}
        lock.lock();self.response=http;let finished=self.finished;lock.unlock();completionHandler(finished ? .cancel:.allow)
    }
    func urlSession(_ session:URLSession,dataTask:URLSessionDataTask,didReceive data:Data){
        lock.lock();guard !finished else{lock.unlock();return}
        guard data.count<=limit-bytes.count else{lock.unlock();finish(.failure(RecorderCloudError.oversizedResponse));return}
        bytes.append(data);lock.unlock()
    }
    func urlSession(_ session:URLSession,task:URLSessionTask,didCompleteWithError error:Error?){
        lock.lock();let response=self.response,data=bytes,done=finished;lock.unlock();guard !done else{return}
        guard error==nil,let response else{finish(.failure(RecorderCloudError.transport));return}
        do{try upload?.verify()}catch{finish(.failure(RecorderCloudError.invalidInput));return}
        var headers=[String:String]()
        for (key,value) in response.allHeaderFields{if let key=key as? String{headers[key]=String(describing:value)}}
        finish(.success(.init(status:response.statusCode,headers:headers,body:data)))
    }
}

/// Holds the same inode through hashing/streaming. No second open of a user-controlled path.
final class RecorderHTTPUpload:@unchecked Sendable {
    let fd:Int32
    let parent:RecordingFolders.DirectoryHandle
    let name:String
    let initial:stat
    private var authorized=false
    var byteCount:Int64{Int64(initial.st_size)}
    init(url:URL)throws {
        guard url.isFileURL else{throw RecorderCloudError.invalidInput}
        parent=try RecordingFolders.openDirectory(url.deletingLastPathComponent());name=url.lastPathComponent
        let handle=openat(parent.fd,name,O_RDONLY|O_NOFOLLOW|O_CLOEXEC)
        guard handle>=0 else{throw RecorderCloudError.invalidInput}
        var info=stat()
        guard fstat(handle,&info)==0,info.st_mode&S_IFMT==S_IFREG,info.st_uid==geteuid(),info.st_nlink==1,info.st_size>0,info.st_size<=2_147_483_648 else{Darwin.close(handle);throw RecorderCloudError.invalidInput}
        fd=handle;initial=info
    }
    deinit{Darwin.close(fd)}
    func verify()throws {
        try parent.verify();var current=stat(),path=stat()
        guard fstat(fd,&current)==0,fstatat(parent.fd,name,&path,AT_SYMLINK_NOFOLLOW)==0,
              path.st_mode&S_IFMT==S_IFREG,path.st_nlink==1,path.st_dev==initial.st_dev,path.st_ino==initial.st_ino,
              current.st_dev==initial.st_dev,current.st_ino==initial.st_ino,current.st_size==initial.st_size,
              current.st_mtimespec.tv_sec==initial.st_mtimespec.tv_sec,current.st_mtimespec.tv_nsec==initial.st_mtimespec.tv_nsec,
              current.st_ctimespec.tv_sec==initial.st_ctimespec.tv_sec,current.st_ctimespec.tv_nsec==initial.st_ctimespec.tv_nsec
        else{throw RecorderCloudError.invalidInput}
    }
    func authorize(sha256:String)throws {
        guard sha256.range(of:"^[a-f0-9]{64}$",options:.regularExpression) != nil else{throw RecorderCloudError.invalidInput}
        try verify();var hasher=SHA256(),offset:Int64=0;var buffer=[UInt8](repeating:0,count:65536)
        while offset<byteCount {
            let size=min(buffer.count,Int(byteCount-offset))
            let count=Darwin.pread(fd,&buffer,size,off_t(offset))
            if count<0 && errno==EINTR{continue}
            guard count>0 else{throw RecorderCloudError.invalidInput}
            hasher.update(data:Data(buffer.prefix(count)));offset+=Int64(count)
        }
        try verify()
        guard hasher.finalize().map({String(format:"%02x",$0)}).joined()==sha256 else{throw RecorderCloudError.invalidInput}
        authorized=true
    }
    func stream()throws->InputStream {
        try verify();guard authorized,lseek(fd,0,SEEK_SET)==0,let stream=InputStream(fileAtPath:"/dev/fd/\(fd)") else{throw RecorderCloudError.invalidInput}
        return stream
    }
}
