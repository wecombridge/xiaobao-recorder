import Foundation

/// Explicit local-only maintenance mode. Parsing performs no I/O and never echoes paths.
public struct CloudConfigurationImportRequest:Sendable,CustomStringConvertible,CustomDebugStringConvertible {
    public let fileURL:URL
    public var description:String{"CloudConfigurationImportRequest(<private local file>)"}
    public var debugDescription:String{description}
    public enum Failure:Error {case invalidInvocation}
    public static func parse(_ arguments:[String])throws->Self? {
        let marker="--configure-ai-from-file",consent="--confirm-local-ai-configuration"
        guard arguments.contains(marker) || arguments.contains(consent) else{return nil}
        guard arguments.count==3,arguments[0]==marker,arguments[2]==consent,
              arguments[1].hasPrefix("/"),!arguments[1].contains("\u{0}"),
              !arguments[1].unicodeScalars.contains(where:{CharacterSet.controlCharacters.contains($0)})
        else{throw Failure.invalidInvocation}
        let file=URL(fileURLWithPath:arguments[1])
        guard file.isFileURL,file.pathExtension.lowercased()=="json",file.path != "/" else{throw Failure.invalidInvocation}
        return Self(fileURL:file)
    }
}
