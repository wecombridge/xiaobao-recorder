import Foundation
/// Lossless local stdout backup only after the microphone/session has stopped.
/// Callers pass the same controlled report schema as the secure file writer.
public enum AudioProbeReportFallback {
 public static func line(for data:Data)->String? {
  guard data.count<=AudioProbeOutput.maximumReportBytes,
        let object=(try? JSONSerialization.jsonObject(with:data)) as? [String:Any],
        let compact=try? JSONSerialization.data(withJSONObject:object,options:.sortedKeys),
        compact.count<=AudioProbeOutput.maximumReportBytes,
        let json=String(data:compact,encoding:.utf8) else{return nil}
  return "AUDIO_PROBE_REPORT_FALLBACK "+json
 }
}
