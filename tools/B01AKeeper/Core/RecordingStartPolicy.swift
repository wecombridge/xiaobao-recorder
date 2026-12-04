/// Normal recording readiness, deliberately independent of engineering test outcomes.
/// The caller must obtain explicit user consent before requesting any microphone start.
public enum RecordingStartPolicy {
    public enum Block: String {case disconnected,busy,pendingRestore,audioUnavailable,folderRequired}
    // folderSelected is retained for caller compatibility, not a readiness gate:
    // normal recording always has an automatically resolved default destination.
    public static func blockReason(connected:Bool,idle:Bool,pendingRestore:Bool,audioAvailable:Bool,folderSelected _:Bool=false)->Block? {
        guard connected else{return .disconnected}
        guard idle else{return .busy}
        guard !pendingRestore else{return .pendingRestore}
        guard audioAvailable else{return .audioUnavailable}
        return nil
    }
}
