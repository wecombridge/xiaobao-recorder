import Foundation
public struct AudioProbeRequest:Equatable,Sendable {
    public let folderPath:String
    public let reportPath:String
    public let seconds:Int
    public let segmentSeconds:Int
    public enum Failure:Error {case malformedRequest}
    /// Pass arguments without argv[0]. No filesystem access and no implicit consent.
    public static func parse(_ arguments:[String]) throws ->AudioProbeRequest? {
        let related=arguments.contains{$0.hasPrefix("--audio-test") || $0.hasPrefix("--authorized-audio-test")}
        guard related else{return nil}
        let valueFlags:Set<String>=["--audio-test-folder","--audio-test-report","--audio-test-seconds","--audio-test-segment-seconds"]
        var values:[String:String]=[:],authorized=false,consent=false,fifteenMinuteConsent=false,index=0
        while index<arguments.count {
            let item=arguments[index]
            if item=="--authorized-audio-test" {
                guard !authorized else{throw Failure.malformedRequest};authorized=true
            }else if item=="--audio-test-consent=record-current-window" || item=="--audio-test-consent=record-15-minutes" {
                guard !consent else{throw Failure.malformedRequest};consent=true
                fifteenMinuteConsent=item=="--audio-test-consent=record-15-minutes"
            }else if valueFlags.contains(item) {
                guard values[item]==nil,index+1<arguments.count,!arguments[index+1].hasPrefix("--") else{throw Failure.malformedRequest}
                index+=1;values[item]=arguments[index]
            }else{throw Failure.malformedRequest}
            index+=1
        }
        guard authorized,consent,let folder=values["--audio-test-folder"],let report=values["--audio-test-report"],
              validPath(folder),validPath(report),report.hasSuffix(".json"),!report.hasSuffix("/.json") else{throw Failure.malformedRequest}
        func number(_ name:String,_ fallback:Int) throws ->Int {
            guard let value=values[name] else{return fallback}
            guard let parsed=Int(value),String(parsed)==value else{throw Failure.malformedRequest}
            return parsed
        }
        let seconds=try number("--audio-test-seconds",30),segment=try number("--audio-test-segment-seconds",60)
        // A one-off, explicitly authorized fifteen-minute watchdog verification.
        // The existing consent token retains its original 180-second ceiling.
        guard (fifteenMinuteConsent ? seconds==900 : (30...180).contains(seconds)),
              [60,300,600].contains(segment) else{throw Failure.malformedRequest}
        return AudioProbeRequest(folderPath:folder,reportPath:report,seconds:seconds,segmentSeconds:segment)
    }
    private static func validPath(_ value:String)->Bool {
        guard value.utf8.count<=4096,value.hasPrefix("/"),!value.hasPrefix("//"),
              !value.unicodeScalars.contains(where:{$0.value<32 || $0.value==127}) else{return false}
        return !value.split(separator:"/",omittingEmptySubsequences:false).contains(where:{$0==".." || $0=="."})
    }
}
