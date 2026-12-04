/// Daily product navigation only. Internal diagnostics are not user-facing pages.
public enum KeeperPage:String,CaseIterable {
 case overview,recording,library,settings
 public var title:String {switch self{case .overview:return "概览";case .recording:return "录音";case .library:return "录音库";case .settings:return "设置"}}
 public var symbol:String {switch self{case .overview:return "square.grid.2x2";case .recording:return "mic";case .library:return "folder.badge.person.crop";case .settings:return "slider.horizontal.3"}}
 public static func initial(arguments:[String])->KeeperPage {
  guard arguments.contains("--smoke-test"),let i=arguments.firstIndex(of:"--tab"),arguments.indices.contains(i+1),let page=KeeperPage(rawValue:arguments[i+1]) else{return .recording}
  return page
 }
}
public struct ProductConnectionPresentation {
 public let title:String
 public let subtitle:String
 public init(phase:KeeperPhase) {
  switch phase {
  case .stopped:title="未连接";subtitle="唤醒设备后，点击连接即可开始。"
  case .waitingBluetooth:title="等待蓝牙";subtitle="请开启Mac蓝牙，并允许本应用使用蓝牙。"
  case .scanning:title="正在寻找设备";subtitle="请保持设备开机，并断开其他手机或电脑的连接。"
  case .connecting,.discoveringServices,.discoveringCommands,.subscribing,.writingInit,.waitingBind,.writingBind,.awaitingBinding:title="正在连接";subtitle="请保持设备在Mac附近。"
  case .ready,.awaitingHeartbeat,.panelBusy:title="已连接";subtitle="设备已就绪，录音仅保存在这台Mac。"
  case .disconnecting:title="正在断开";subtitle="正在安全结束连接，请稍候。"
  case .retryWaiting:title="正在重新连接";subtitle="请确认设备已唤醒，并保持在Mac附近。"
  case .suspended:title="连接已暂停";subtitle="Mac唤醒后会重新连接；录音不会自动开始。"
  case .failed:title="连接遇到问题";subtitle="请先唤醒设备，再尝试重新连接。"
  }
 }
}
public enum ProductSettingsFeedback {
 public static func message(isBusy:Bool,reply:String)->String {
  if isBusy{return "正在保存设置…"}
  return reply=="设置已读回确认" ? "设置已保存":"未能确认设置结果，请刷新状态后重试。"
 }
}
