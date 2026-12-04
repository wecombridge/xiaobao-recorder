import Foundation
import Darwin
import KeeperCore

/// Runs inside this signed app before App/NSApplication/Bluetooth/workflow construction.
/// Never prints imported values, filenames, keys, raw errors, responses or signed URLs.
@MainActor
enum CloudConfigurationImport {
    static func run(_ request:CloudConfigurationImportRequest)->Int32 {
        do {
            let fields=try CloudConfigurationFields.importPrivateFile(request.fileURL)
            let vault=CloudCredentialVault()
            try vault.save(fields)
            let saved=try vault.load()
            guard saved.apiKey==fields.apiKey,saved.accessKeyID==fields.accessKeyID,
                  saved.accessKeySecret==fields.accessKeySecret,saved.publicPreferences==fields.publicPreferences,
                  vault.hasSavedCredentials() else{
                print("AI_CONFIGURATION_IMPORT_FAILED verification=false");return 3
            }
            guard UserDefaults.standard.synchronize() else{print("AI_CONFIGURATION_IMPORT_FAILED preferences=false");return 3}
            print("AI_CONFIGURATION_SAVED verified=true credentialsInKeychain=true networkCalled=false recordingStarted=false")
            fflush(stdout);return 0
        }catch{
            print("AI_CONFIGURATION_IMPORT_FAILED savedAndVerified=false")
            fflush(stdout);return 3
        }
    }
}
