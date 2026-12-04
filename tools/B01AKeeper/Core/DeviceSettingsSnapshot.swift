import Foundation

/// Only fields with a freshly verified original value participate in restore.
public struct DeviceSettingsSnapshot:Codable,Equatable {
    public let volume:Int?
    public let sleep:Int?
    public let lamp:Bool?
    public let name:String?
    public init(volume:Int?,sleep:Int?,lamp:Bool?,name:String?) {
        self.volume=volume;self.sleep=sleep;self.lamp=lamp;self.name=name
    }
    public var isValid:Bool {
        guard volume != nil || sleep != nil || lamp != nil || name != nil else{return false}
        if let v=volume,!(0...4).contains(v){return false}
        if let s=sleep,![180,300,600,900].contains(s){return false}
        if let n=name,(try? PanelCommand.setName(n).packet())==nil{return false}
        return true
    }
    public var restorationPlan:[(PanelCommand,PanelReply?)] {
        guard isValid else{return []}
        var steps:[(PanelCommand,PanelReply?)]=[]
        if let n=name {steps += [(.setName(n),.acknowledged(true)),(.readName,.name(n))]}
        if let v=volume {steps += [(.setVolume(v),.volume(v)),(.readVolume,.volume(v))]}
        if let s=sleep {steps += [(.setSleep(s),.sleepSeconds(s)),(.readSleep,.sleepSeconds(s))]}
        if let l=lamp {steps += [(.setLamp(l),.lamp(l)),(.readLamp,.lamp(l))]}
        return steps
    }
}
