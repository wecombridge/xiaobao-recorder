public struct ReadOnlyBluetoothProbeRequest:Equatable,Sendable {
    public let seconds:Int
    public enum Failure:Error {case malformedRequest}
    /// Arguments exclude argv[0]. No related flag means ordinary launch, never BLE.
    public static func parse(_ arguments:[String]) throws ->ReadOnlyBluetoothProbeRequest? {
        guard arguments.contains(where:{$0.hasPrefix("--readonly-bluetooth") || $0.hasPrefix("--bluetooth-probe")}) else{return nil}
        var explicit=false,value:String?,index=0
        while index<arguments.count {
            switch arguments[index] {
            case "--readonly-bluetooth-probe":
                guard !explicit else{throw Failure.malformedRequest}
                explicit=true
            case "--bluetooth-probe-seconds":
                guard value==nil,index+1<arguments.count else{throw Failure.malformedRequest}
                index+=1;value=arguments[index]
            default:throw Failure.malformedRequest
            }
            index+=1
        }
        guard explicit else{throw Failure.malformedRequest}
        let seconds:Int
        if let value=value {
            guard let number=Int(value),String(number)==value,(5...20).contains(number) else{throw Failure.malformedRequest}
            seconds=number
        }else{seconds=12}
        return ReadOnlyBluetoothProbeRequest(seconds:seconds)
    }
}
