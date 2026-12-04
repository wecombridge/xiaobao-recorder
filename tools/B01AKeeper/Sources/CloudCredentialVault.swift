import Foundation
import Security
import LocalAuthentication
import Darwin
import KeeperCore

/// Queried for metadata only until the user explicitly saves/imports or starts a cloud job.
struct CloudCredentialVault {
    private let service=ApplicationIdentity.credentialService
    private let account="dashscope-oss-v1"
    enum Failure:Error,LocalizedError {
        case unavailable,invalidPrivateFile
        var errorDescription:String? {switch self{case .unavailable:return "无法访问本机钥匙串，请解锁后重试。";case .invalidPrivateFile:return "请选择仅本人可读写的本机JSON配置文件。"}}
    }
    private var query:[String:Any] {[kSecClass as String:kSecClassGenericPassword,kSecAttrService as String:service,kSecAttrAccount as String:account]}
    func hasSavedCredentials()->Bool {
        var q=query;q[kSecReturnAttributes as String]=true;q[kSecMatchLimit as String]=kSecMatchLimitOne
        let context=LAContext();context.interactionNotAllowed=true
        q[kSecUseAuthenticationContext as String]=context
        let code=SecItemCopyMatching(q as CFDictionary,nil)
        return code==errSecSuccess || code==errSecInteractionNotAllowed
    }
    func load()throws->CloudConfigurationFields {
        var q=query;q[kSecReturnData as String]=true;q[kSecMatchLimit as String]=kSecMatchLimitOne
        var result:CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary,&result)==errSecSuccess,let data=result as? Data else{throw Failure.unavailable}
        return try CloudConfigurationFields.importDocument(data)
    }
    func save(_ fields:CloudConfigurationFields)throws {
        let bytes=try fields.keychainData()
        let changes=[kSecValueData as String:bytes]
        let result=SecItemUpdate(query as CFDictionary,changes as CFDictionary)
        if result==errSecItemNotFound {
            var item=query;item[kSecValueData as String]=bytes
            item[kSecAttrAccessible as String]=kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            guard SecItemAdd(item as CFDictionary,nil)==errSecSuccess else{throw Failure.unavailable}
        }else if result != errSecSuccess{throw Failure.unavailable}
        // Explicit nonsecret allowlist; never persist apiKey / AK / SK to defaults.
        UserDefaults.standard.set(fields.publicPreferences,forKey:"cloud.publicPreferences.v1")
    }
    func importPrivateFile(_ url:URL)throws->CloudConfigurationFields {
        try CloudConfigurationFields.importPrivateFile(url)
    }
}
