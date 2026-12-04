import Foundation

/// Plain-language recording state. Technical evidence stays in diagnostics.
public struct RecordingPresentation {
    public enum Phase {case idle,preparing,waitingForAudio,recording,saving,interrupted,saved,incomplete,failedToStart}
    private let phase: Phase
    public var menuBarIsRecording: Bool { phase == .waitingForAudio || phase == .recording }
    public var menuBarSymbol: String {
        switch phase {
        case .waitingForAudio, .recording: return "record.circle.fill"
        case .preparing: return "ellipsis.circle"
        case .saving: return "arrow.down.circle"
        case .interrupted, .incomplete, .failedToStart: return "exclamationmark.triangle"
        case .idle, .saved: return "mic"
        }
    }
    public let status:String
    public let warning:String
    public init(phase:Phase,remoteStopUnconfirmed:Bool=false,modeExitUnconfirmed:Bool=false,deviceEnded:Bool=false,sessionFailed:Bool=false,missingAudioFrames:Int64=0) {
        self.phase = phase
        let gaps=max(0,missingAudioFrames)
        let gapText="\(gaps)帧（\(String(format:"%.2f",Double(gaps)*0.02))秒）音频缺口"
        if gaps>0,!sessionFailed,(phase == .saved || phase == .incomplete) {status="已保存（含音频缺口）"}
        else if phase == .saved && sessionFailed {status="已保存，完整性未确认"}
        else {switch phase {
        case .idle:status="准备就绪"
        case .preparing:status="正在准备…"
        case .waitingForAudio:status="等待设备音频…"
        case .recording:status="正在录音"
        case .saving:status="正在保存…"
        case .interrupted:status="录音已中断"
        case .saved:status="已保存"
        case .incomplete:status="录音未完整"
        case .failedToStart:status="未能开始录音"
        }}
        if remoteStopUnconfirmed {warning="无法确认翻译棒已停录，请检查设备指示灯。已收到的内容会尽量保留。"}
        else if modeExitUnconfirmed {warning="录音已停止，但设备退出录音模式尚未确认，请检查设备。"}
        else if phase == .saved && sessionFailed {warning="文件已保存，但本次校验出现异常，不能视为完整录音。详情见诊断。"}
        else if deviceEnded && gaps>0 {warning="设备已自行结束录音，未自动重开；已标记\(gapText)。"}
        else if gaps>0,!sessionFailed,phase == .recording {warning="已标记\(gapText)，仍在继续录音；原始数据已保留。"}
        else if gaps>0,!sessionFailed,(phase == .saving || phase == .incomplete || phase == .saved) {warning="已保留有效音频，标记\(gapText)；没有补零或将缺口当作完整音频。"}
        else if phase == .incomplete || phase == .interrupted {warning="已保留可用内容；本次录音不完整。详细原因可在诊断中查看。"}
        else if phase == .failedToStart {warning="请检查设备连接与保存位置；详细原因可在诊断中查看。"}
        else if deviceEnded {warning="设备已自行结束录音，未自动重开。"}
        else {warning=""}
    }
}
