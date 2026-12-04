import Foundation
import AppKit
import Combine
import CoreBluetooth
import Darwin
import KeeperCore

struct FeatureCheck: Identifiable {
    let id: String
    var title: String
    var status: String
    var detail: String
}
typealias SettingsSnapshot=DeviceSettingsSnapshot
enum WriteOwner { case keeper, panel(UUID), audio(UUID), battery(UUID) }
final class PanelJob {
    let id = UUID()
    let command: PanelCommand?
    let priority: PanelWritePriority
    var transaction: CommandTransaction?
    var started = false
    let completion: (Result<PanelReply,PanelFailure>) -> Void
    init(_ command: PanelCommand?, priority: PanelWritePriority = .normal, completion: @escaping (Result<PanelReply,PanelFailure>) -> Void) {
        self.command=command; self.priority=priority; self.completion=completion
        transaction=command.map { CommandTransaction(command:$0) }
    }
    var label: String { command?.label ?? "读取电量" }
}

/// CBCentralManager, timers, callbacks and all published state use the main queue.
/// Private SN and captured audio never enter event messages or diagnostic exports.
final class KeeperModel: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    @Published var selectedPage = KeeperPage.initial(arguments: CommandLine.arguments)
    @Published var statusText = "尚未连接"
    @Published var detailText = "点击开始后才会扫描；请先让 iPhone App 断开翻译棒。"
    @Published var isRunning = false
    @Published var isConnected = false
    @Published var heartbeatCount = 0
    @Published var lastHeartbeatText = "尚无回复"
    @Published var events: [String] = []
    @Published var isBusy = false
    @Published var busyText = ""
    @Published var panelMessage = "查询与设置按顺序执行；首次录音必须由你明确点击。"
    @Published var batteryText = "未知"
    @Published var batteryUpdatedText = "尚未读取"
    @Published var chargingText = "未知"
    @Published var firmwareText = "未知"
    @Published var resourceText = "未知"
    @Published var serialText = "未读取"
    @Published var deviceNameText = "未知"
    @Published var volumeValue: Int?
    @Published var sleepSeconds: Int?
    @Published var lampOn: Bool?
    @Published var packetSize: Int?
    @Published var packetLimit = 20
    @Published var deviceInfoText = "尚未查询；可能包含私有设备信息，仅本机显示。"
    @Published var languageMD5Text = "未验证（语言配置，不是固件）"
    @Published var recordingState = "未录音 · 实验功能"
    @Published var recordingBytes = 0
    @Published var isRecording = false
    @Published var canExportRecording = false
    @Published var selfTestRunning = false
    @Published var hasPendingRestore = false
    @Published var continuousFolderText = ""
    @Published var continuousLaunchError = ""
    @Published var continuousActive = false
    @Published var continuousSaving = false
    @Published var continuousElapsedText = "00:00"
    @Published var continuousSavedSeconds:Double = 0
    @Published var continuousSegmentCount = 0
    @Published var continuousMissingFrames:Int64 = 0
    @Published var continuousLiveText = "未验证实时上行"
    @Published var liveTransportVerified = false
    @Published var continuousSourceConfirmed = false
    @Published var continuousSegmentSeconds = 600
    @Published var featureChecks: [FeatureCheck] = [
        .init(id:"binding",title:"初始化与绑定",status:"待实测",detail:"仅固定设备与SDK默认非录音绑定"),
        .init(id:"heartbeat",title:"保活",status:"待实测",detail:"需ATT确认与SN回复均成功"),
        .init(id:"firmware",title:"固件版本",status:"待实测",detail:"只读，不升级"),
        .init(id:"resource",title:"资源版本",status:"待实测",detail:"只读"),
        .init(id:"sn",title:"序列号",status:"待实测",detail:"默认遮罩，仅内存保存"),
        .init(id:"battery",title:"电量",status:"待实测",detail:"标准2A19读取"),
        .init(id:"charging",title:"充电状态",status:"待实测",detail:"0x25"),
        .init(id:"name",title:"设备名称",status:"待实测",detail:"0x21读取；0x15写入后再读回"),
        .init(id:"volume",title:"音量",status:"待实测",detail:"0…4；读取与回报opcode不同"),
        .init(id:"sleep",title:"休眠",status:"待实测",detail:"四档；300秒映射需实机验证"),
        .init(id:"lamp",title:"呼吸灯",status:"待实测",detail:"0=开、1=关"),
        .init(id:"packet",title:"20/40/80字节档位",status:"待实测",detail:"以设备应答为准，不等于codec帧"),
        .init(id:"info",title:"设备信息",status:"待实测",detail:"有界分页，不是Flash备份"),
        .init(id:"md5",title:"语言配置MD5",status:"待实测",detail:"其它设备版本可能不支持"),
        .init(id:"record",title:"录音接收（短测/持续）",status:"待用户触发",detail:"仅本地；异常时自动停止并保留已收到内容"),
        .init(id:"stopData",title:"中止上行数据",status:"待用户触发",detail:"不是重启或恢复出厂"),
        .init(id:"restore",title:"设置自测与恢复",status:"待用户触发",detail:"先读原值；异常保留恢复提示")
    ]

    var engine = KeeperEngine()
    var quarantine=CommandQuarantine()
    var central: CBCentralManager?
    var target: CBPeripheral?
    var writer: CBCharacteristic?
    var notifier: CBCharacteristic?
    var audioNotifier: CBCharacteristic?
    var batteryCharacteristic: CBCharacteristic?
    var candidate: CBPeripheral?
    var timers: [KeeperTimer: DispatchWorkItem] = [:]
    var timerTokens: [KeeperTimer: UUID] = [:]
    var lifecycle = UUID()
    var effectBatch = UUID()
    var restartGate = KeeperRestartGate()
    @Published var recordingFailure=RecordingFailureState()
    var recordingPacketDiagnostics=AudioPacketDiagnosticRing()
    var recordingACKSubmissionID=0
    var controlDiagnostics=[ControlDiagnostic]() // Last 64 typed, payload-free protocol events.
    var requestedDisconnectAt:Double?
    var requestedDisconnectTarget:ObjectIdentifier?
    var sleeping = false
    var observers: [NSObjectProtocol] = []
    var writeOwner: WriteOwner?
    var jobs: [PanelJob] = []
    var activeJob: PanelJob?
    var operationTimer: DispatchWorkItem?
    var operationToken = UUID()
    var cachedSN: String?
    var pendingRestore: SettingsSnapshot?
    var workflowToken = UUID()
    var deviceStatusTimer:DispatchSourceTimer?
    var deviceStatusRefresh=DeviceStatusRefresh()
    var deviceStatusToken=UUID()
    var deviceStatusInFlight=false
    var hardwareReadyAction: (() -> Void)?
    var testCompletion: (() -> Void)?
    var selfTestOutcome=SelfTestOutcome()
    var selfTestFields:[String]=[]
    var audioReceiver: AudioReceiver?
    var audioACKs: [[UInt8]] = []
    var audioToken: UUID?
    var audioSawSession = false
    var audioExpectedBytes: Int?
    var audioRawPackets: [[UInt8]] = []
    var audioCompressed: [UInt8]?
    var audioStopping = false
    var audioAccepting = false
    var audioTimers: [DispatchWorkItem] = []
    var lastPartialACK: [UInt8]?
    var lastACKSent: TimeInterval = 0
    var audioStartAfterSubscription = false
    var decoderProcess: Process?
    var decodeToken: UUID?
    var recordingDeadline=RecordingDeadline()
    var audioStopConfirmed=false
    var stopInProgress=false
    var stoppingAudioWasActive=false
    var continuousSession:ContinuousSession?
    var continuousFolder:URL?
    var continuousLastDirectory:URL?
    var continuousEvidence:[String:Any]=[:]
    var continuousOnFinished:(()->Void)?
    var recordingDidArchive:((URL,URL)->Void)?

    var canControl: Bool { isConnected && engine.phase == .ready && !isBusy && !isRecording && !selfTestRunning && !stopInProgress && decodeToken==nil && continuousSession==nil && !continuousActive && !continuousSaving }

    override init() {
        super.init()
        if !CommandLine.arguments.contains("--smoke-test"),let profile=Bundle.main.url(forResource:"DeviceProfile",withExtension:"json") {
            engine=KeeperEngine(targetID:(try? KeeperDeviceConfiguration.loadPrivateFile(profile))?.targetID)
        }
        if engine.targetID==nil {detailText="尚未配置设备白名单；请使用本人确认的私有设备配置构建。不会扫描或自动匹配同名设备。"}
        let documents=FileManager.default.urls(for:.documentDirectory,in:.userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents",isDirectory:true)
        let root=RecordingFolders.defaultRoot(documents:documents)
        continuousFolder=root
        continuousFolderText=RecordingFolders.dayURL(root:root,date:Date(),calendar:.current).path
        for name in UserDefaults.standard.stringArray(forKey:"B01AKeeper.approvedNames") ?? [] { engine.approveName(name) }
        if let data=UserDefaults.standard.data(forKey:"B01AKeeper.pendingRestore.v1"),data.count<=4096,
           let saved=try? JSONDecoder().decode(SettingsSnapshot.self,from:data),saved.isValid {
            pendingRestore=saved; hasPendingRestore=true
            if let name=saved.name {engine.approveName(name)}
            engine.approveName("小豹测试");engine.approveName("小豹验证")
        }
        let center=NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName:NSWorkspace.willSleepNotification,object:nil,queue:.main) { [weak self] _ in
            self?.sleeping=true
            if self?.continuousSession != nil {self?.requestContinuousStop()}
            self?.send(.sleep)
        })
        observers.append(center.addObserver(forName:NSWorkspace.didWakeNotification,object:nil,queue:.main) { [weak self] _ in
            self?.sleeping=false; self?.send(.wake)
        })
    }
    deinit {
        for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        for item in timers.values { item.cancel() }
        operationTimer?.cancel(); audioTimers.forEach { $0.cancel() };deviceStatusTimer?.cancel()
    }
    func start() {
        guard !engine.isRunning else { return }
        if let old=target,old.state != .disconnected {
            restartGate.request(); panelMessage="等待旧连接释放后重新开始。"
            central?.cancelPeripheralConnection(old); return
        }
        clearSession(); heartbeatCount=0;lastHeartbeatText="尚无回复"
        send(.start)
    }
    func stop() {
        guard !stopInProgress else{return}
        if let session=continuousSession {
            restartGate.cancel();stopInProgress=true;session.disconnectWhenDone=true
            requestContinuousStop();return
        }
        restartGate.cancel();workflowToken=UUID();selfTestRunning=false;hardwareReadyAction=nil
        decodeToken=nil;decoderProcess?.terminate();decoderProcess=nil
        if isRecording {
            stopInProgress=true;stoppingAudioWasActive=true
            statusText="正在安全停止；必要时强制断开"
            requestAudioStop(manual:true)
            DispatchQueue.main.asyncAfter(deadline:.now()+1.5){[weak self] in self?.forceStop()}
        }else{forceStop()}
    }
    func forceStop() {
        if continuousSession != nil {cancelContinuousLocally(message:"正在强制断开；已落盘片段保留，设备停录若未确认请检查设备")}
        let unconfirmed=(isRecording || stoppingAudioWasActive) && !audioStopConfirmed
        restartGate.cancel();workflowToken=UUID();selfTestRunning=false;hardwareReadyAction=nil
        decodeToken=nil;decoderProcess?.terminate();decoderProcess=nil
        send(.stop);stopInProgress=false;stoppingAudioWasActive=false
        if unconfirmed {recordingState="已停止接收并断开；设备停录未获确认，请检查设备指示"}
    }
    func clearSession() {
        stopDeviceStatusRefresh()
        batteryText="未知";batteryUpdatedText="尚未读取";chargingText="未知"
        liveTransportVerified=false;continuousSourceConfirmed=false
        target?.delegate=nil
        target=nil;candidate=nil;writer=nil;notifier=nil;audioNotifier=nil;batteryCharacteristic=nil
        writeOwner=nil;packetSize=nil;quarantine.clear()
    }
    func record(_ text:String) {
        let timestamp=DateFormatter.localizedString(from:Date(),dateStyle:.none,timeStyle:.medium)
        events.insert("\(timestamp)  \(text)",at:0)
        if events.count>100 { events.removeLast(events.count-100) }
        detailText=text
    }
    func mark(_ id:String,_ status:String,_ detail:String) {
        if let i=featureChecks.firstIndex(where:{$0.id==id}) { featureChecks[i].status=status;featureChecks[i].detail=detail }
    }
    func send(_ event:KeeperEvent) {
        let wasConnected=engine.isConnected
        let effects=engine.handle(event)
        isRunning=engine.isRunning;isConnected=engine.isConnected
        if wasConnected && !isConnected {
            stopDeviceStatusRefresh();batteryText="未知";batteryUpdatedText="未连接";chargingText="未知"
            cancelPanelOperations()
        }
        switch engine.phase {
        case .stopped:statusText="已停止"
        case .failed:statusText="已停止 · 需要检查"
        case .waitingBluetooth:statusText="等待蓝牙 / 授权"
        case .scanning:statusText="正在寻找翻译棒"
        case .connecting:statusText="正在连接"
        case .discoveringServices,.discoveringCommands,.subscribing:statusText="正在检查连接"
        case .writingInit,.waitingBind,.writingBind,.awaitingBinding:statusText="正在验证绑定"
        case .ready:statusText="已连接 · 保持中"
        case .awaitingHeartbeat:statusText="已连接 · 等待保活回复"
        case .panelBusy:statusText=isRecording ? "已连接 · 录音测试中" : "已连接 · 面板操作中"
        case .disconnecting:statusText="正在断开旧连接"
        case .retryWaiting:statusText="等待自动重连"
        case .suspended:statusText="Mac休眠 · 已暂停"
        }
        let batch=UUID();effectBatch=batch
        for effect in effects { guard effectBatch==batch else { break };apply(effect) }
        if engine.phase == .ready {
            mark("binding","已验证","当前会话收到业务接受回复与ATT确认")
            DispatchQueue.main.async { [weak self] in
                guard let self=self,self.engine.phase == .ready else { return }
                self.pumpPanel()
                if self.activeJob==nil,self.jobs.isEmpty,let action=self.hardwareReadyAction {
                    self.hardwareReadyAction=nil;action()
                }
                self.ensureDeviceStatusRefresh()
            }
        }
    }
    func apply(_ effect:KeeperEffect) {
        switch effect {
        case .requestBluetooth:
            if central==nil { central=CBCentralManager(delegate:self,queue:.main,options:[CBCentralManagerOptionShowPowerAlertKey:true]) }
            else { DispatchQueue.main.async { [weak self] in guard let s=self,let c=s.central else{return};s.centralManagerDidUpdateState(c) } }
        case .scan:
            guard let central=central,central.state == .poweredOn,!sleeping else{return}
            if let p=target,p.state != .disconnected {send(.cleanupBeforeResume);return}
            clearSession();central.scanForPeripherals(withServices:nil,options:[CBCentralManagerScanOptionAllowDuplicatesKey:true])
        case .stopScan:central?.stopScan()
        case .connect:
            guard let p=candidate,p.identifier.uuidString.uppercased()==engine.targetID else{send(.stop);return}
            requestedDisconnectAt=nil;requestedDisconnectTarget=nil
            target=p;candidate=nil;p.delegate=self;central?.connect(p,options:nil)
        case .discoverServices:target?.discoverServices(nil)
        case .discoverCommands:
            guard let p=target,let service=p.services?.first(where:{$0.uuid==CBUUID(string:"FF00")}) else{send(.notificationFailed);return}
            p.discoverCharacteristics([CBUUID(string:"FF01"),CBUUID(string:"FF02")],for:service)
            if let s=p.services?.first(where:{$0.uuid==CBUUID(string:"FF10")}) {p.discoverCharacteristics([CBUUID(string:"FF12")],for:s)}
            if let s=p.services?.first(where:{$0.uuid==CBUUID(string:"180F")}) {p.discoverCharacteristics([CBUUID(string:"2A19")],for:s)}
        case .subscribe:
            guard let p=target,let c=notifier else{send(.notificationFailed);return};p.setNotifyValue(true,for:c)
        case let .write(packet):
            guard engine.authorizes(packet),writeOwner==nil,let p=target,p.state == .connected,let c=writer,c.properties.contains(.write) else{send(.writeFailed);return}
            writeOwner = .keeper
            if packet == [0x16]{traceControl("submit",opcode:0x16)}
            p.writeValue(Data(packet),for:c,type:.withResponse)
        case .disconnect:
            if let p=target,p.state != .disconnected {
                requestedDisconnectAt=ProcessInfo.processInfo.systemUptime;requestedDisconnectTarget=ObjectIdentifier(p)
                traceControl("disconnect_requested");central?.cancelPeripheralConnection(p)
            }
            else {DispatchQueue.main.async{[weak self] in self?.send(.disconnected)}}
        case .cancelAll:
            lifecycle=UUID();timers.values.forEach{$0.cancel()};timers.removeAll();timerTokens.removeAll()
        case let .cancel(kind):timers.removeValue(forKey:kind)?.cancel();timerTokens.removeValue(forKey:kind)
        case let .arm(kind,delay):
            timers.removeValue(forKey:kind)?.cancel();let token=UUID(),generation=lifecycle;timerTokens[kind]=token
            let work=DispatchWorkItem{[weak self] in
                guard let s=self,s.lifecycle==generation,s.timerTokens[kind]==token else{return}
                s.timerTokens.removeValue(forKey:kind);s.timers.removeValue(forKey:kind)
                s.send(.timer(kind,now:ProcessInfo.processInfo.systemUptime))
            };timers[kind]=work;DispatchQueue.main.asyncAfter(deadline:.now()+delay,execute:work)
        case let .log(text):record(text)
        case .heartbeatConfirmed:
            traceControl("engine_keepalive_complete",opcode:0x16,success:true)
            heartbeatCount+=1;lastHeartbeatText=DateFormatter.localizedString(from:Date(),dateStyle:.none,timeStyle:.medium)
            mark("heartbeat","已验证","本会话确认次数：\(heartbeatCount)");record("SDK续期查询0x16已回复（未修改设备设置）")
        }
    }
    func centralManagerDidUpdateState(_ central:CBCentralManager) {
        guard !sleeping else{return}
        if central.state == .poweredOn {send(.bluetoothReady)}
        else if [.poweredOff,.unauthorized,.unsupported,.resetting].contains(central.state) {
            send(.bluetoothUnavailable)
            if central.state == .unauthorized {record("请在系统设置 → 隐私与安全性 → 蓝牙中允许本工具")}
        }
    }
    func centralManager(_ central:CBCentralManager,didDiscover p:CBPeripheral,advertisementData:[String:Any],rssi RSSI:NSNumber) {
        guard engine.phase == .scanning,p.identifier.uuidString.uppercased()==engine.targetID else{return}
        let services=Set((advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID] ?? []).map{$0.uuidString})
        let name=(advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name ?? ""
        candidate=p;send(.candidate(id:p.identifier.uuidString,name:name,services:services))
        if engine.phase == .scanning {candidate=nil}
    }
    func centralManager(_ central:CBCentralManager,didConnect p:CBPeripheral) {
        guard p === target,engine.phase == .connecting,!sleeping else{central.cancelPeripheralConnection(p);return}
        packetLimit=min(512,p.maximumWriteValueLength(for:.withoutResponse));send(.connected)
    }
    func centralManager(_ central:CBCentralManager,didFailToConnect p:CBPeripheral,error:Error?) {
        guard p === target else{return};traceConnectionEnded(event:"connect_failed",error:error);connectionEnded(.failedToConnect)
    }
    func centralManager(_ central:CBCentralManager,didDisconnectPeripheral p:CBPeripheral,error:Error?) {
        guard p === target else{return}
        traceConnectionEnded(event:"disconnected",error:error)
        if requestedDisconnectTarget != ObjectIdentifier(p){continuousSession?.incompleteReason = .connectionLost}
        connectionEnded(.disconnected)
    }
    func connectionEnded(_ event:KeeperEvent) {
        cancelPanelOperations();clearSession();send(event)
        if restartGate.consume(){start()}
    }
    func peripheral(_ p:CBPeripheral,didDiscoverServices error:Error?) {
        guard p === target,engine.phase == .discoveringServices else{return}
        send(.services(error==nil ? Set((p.services ?? []).map{$0.uuid.uuidString}) : []))
    }
    func peripheral(_ p:CBPeripheral,didDiscoverCharacteristicsFor service:CBService,error:Error?) {
        guard p === target,engine.isRunning else{return}
        let chars=error==nil ? service.characteristics ?? [] : []
        switch service.uuid {
        case CBUUID(string:"FF00"):
            guard engine.phase == .discoveringCommands else{return}
            writer=chars.first{$0.uuid==CBUUID(string:"FF01") && $0.properties.contains(.write)}
            notifier=chars.first{$0.uuid==CBUUID(string:"FF02") && $0.properties.contains(.notify)}
            send(.characteristics(writer:writer != nil,notifier:notifier != nil))
        case CBUUID(string:"FF10"):audioNotifier=chars.first{$0.uuid==CBUUID(string:"FF12") && $0.properties.contains(.notify)}
        case CBUUID(string:"180F"):batteryCharacteristic=chars.first{$0.uuid==CBUUID(string:"2A19") && $0.properties.contains(.read)}
        default:break
        }
    }
    func peripheral(_ p:CBPeripheral,didUpdateNotificationStateFor c:CBCharacteristic,error:Error?) {
        guard p === target,engine.isRunning else{return}
        if c === audioNotifier {
            if error != nil || !c.isNotifying {if isRecording && !audioStopping {captureRecordingFailure(.audioSubscription,error:error);abortAudio("音频通知未能启用")}}
            else if audioStartAfterSubscription {audioStartAfterSubscription=false;prepareAudioCommands()}
            return
        }
        guard c === notifier else{return}
        if error != nil || !c.isNotifying {send(.notificationFailed)} else{send(.subscribed)}
    }
    func peripheral(_ p:CBPeripheral,didWriteValueFor c:CBCharacteristic,error:Error?) {
        guard p === target,c === writer,engine.isRunning,let owner=writeOwner else{return}
        if case .battery = owner {return} // A late FF01 callback cannot release a standard-read barrier.
        writeOwner=nil
        switch owner {
        case .keeper:send(error==nil ? .writeSucceeded : .writeFailed)
        case .panel(let id):
            guard let op=activeJob,op.id==id else{pumpWrites();return}
            let outcome=op.transaction?.acknowledge(success:error==nil) ?? .failure(.transport)
            consume(outcome,for:op)
        case .audio(let token):
            if token==audioToken,error != nil {captureRecordingFailure(.audioACKWrite,error:error);abortAudio("音频确认写入失败")}
        case .battery:return
        }
        pumpWrites()
    }
    func peripheral(_ p:CBPeripheral,didUpdateValueFor c:CBCharacteristic,error:Error?) {
        guard p === target,engine.isRunning else{return}
        if c === batteryCharacteristic {
            guard let owner=writeOwner,case let .battery(id)=owner else{return}
            writeOwner=nil
            defer{pumpWrites()}
            guard let op=activeJob,op.id==id,op.command==nil else{return}
            if error==nil,let data=c.value,data.count==1,let n=data.first,n<=100 {
                mark("battery","已验证","标准特征读取成功")
                finishJob(op,.success(.battery(Int(n))))
            } else {finishJob(op,.failure(.transport))}
            return
        }
        if c === audioNotifier {if let value=c.value,error==nil {receiveAudio(Array(value))} else if isRecording{captureRecordingFailure(.audioNotification,error:error);abortAudio("接收音频失败")};return}
        guard c === notifier else{return}
        guard error==nil,let value=c.value,value.count<=512 else{send(.notificationFailed);return}
        let packet=Array(value)
        if CommandLine.arguments.contains("--control-shapes"),let command=activeJob?.command,let opcode=packet.first {
            print(String(format:"CONTROL_SHAPE expected=%02X received=%02X length=%d",command.expectedOpcode,opcode,packet.count));fflush(stdout)
            if opcode==2,packet.count==5 {
                let n=(0..<4).reduce(0){$0 | (Int(packet[$1+1])<<(8*$1))}
                if [180,300,600,900].contains(n){print("CONTROL_SLEEP_KNOWN_PRESET \(n)");fflush(stdout)}
            }
        }
        if let opcode=packet.first,[UInt8(9),11,20,36].contains(opcode) {
            let length:Int? = opcode==11 && packet.count==5 ? (0..<4).reduce(0){$0 | (Int(packet[$1+1])<<(8*$1))}:nil
            let action:Int? = opcode==20 && packet.count==2 ? Int(packet[1]):nil
            traceControl("receive",opcode:opcode,recordAction:action,declaredBytes:length)
        }
        if packet == [0x24,1],continuousSession==nil{traceControl("sleep_warning",opcode:0x24,urgent:true)}
        if isRecording {receiveAudioControl(packet)}
        if let op=activeJob,op.transaction != nil {
            let outcome=op.transaction!.receive(packet);consume(outcome,for:op)
        }
        send(.notification(packet,now:ProcessInfo.processInfo.systemUptime))
    }
}
