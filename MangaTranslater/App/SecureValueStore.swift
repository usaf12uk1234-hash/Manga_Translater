//
//  SecureValueStore.swift
//  MangaTranslater
//
//  敏感值存储：Keychain 优先，失败时只保存在内存里。
//
//  存两类东西：翻译的自备 API Key、云服务账号的登录令牌。
//
//  수정(2026-12): 키체인에 저장하지 못하면 예전에는 UserDefaults 에 암호화 없이 남겼다.
//  이제는 앱이 켜져 있는 동안만 메모리에 두고, 설정 화면에 그 사실을 알린다.
//  예전에 남은 값은 처음 읽을 때 키체인(안 되면 메모리)으로 옮기고 지운다.
//

import Foundation
import Security
import AppCore

enum SecureValueStore {

    /// 本 App 在 Keychain 里的服务名。
    ///
    /// 与 Bundle ID 对齐：Bundle ID 定死不改（《开发手册》2.3），
    /// 因此服务名也跟着稳定，免得升级后读不到旧令牌而要用户重新登录。
    private static let service = "com.mangatranslater.ios"

    /// 集中登记用到的键，避免各处拼字符串拼出错别字（读不到时会静默变成「未配置」）。
    enum Key {
        /// 自备翻译服务（OpenAI 兼容）的 API Key。
        static let translationAPIKey = "translation_api_key"
        /// 云服务的登录会话（令牌 + 到期时刻 + 账号快照的 JSON）。
        static let cloudSession = "cloud_session"
    }

    private static let lock = NSLock()
    /// 키체인에 저장하지 못한 값. 앱을 끄면 사라진다. 빈 글은 "지웠지만 키체인에서 못 지운 값"이라는 표시다.
    private static var memory: [String: String] = [:]

    /// 이 값이 메모리에만 있는지(앱을 다시 켜면 다시 입력해야 하는지).
    static func isMemoryOnly(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return memory[key]?.isEmpty == false
    }

    // MARK: 读写

    static func string(forKey key: String) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if memory[key] == nil, UserDefaults.standard.bool(forKey: deletedKey(key)) {
            // 지난번에 지우지 못한 값이다. 다시 지워 보고, 이번에도 안 되면 없는 것으로 다룬다.
            if keychainDelete(key) { UserDefaults.standard.removeObject(forKey: deletedKey(key)) }
            return nil
        }
        let legacy = UserDefaults.standard.string(forKey: legacyKey(key))
        // 메모리 값이 있으면 키체인 저장에 실패한 가장 최근 값이다.
        if let value = memory[key] ?? keychainGet(key) {
            if legacy != nil { UserDefaults.standard.removeObject(forKey: legacyKey(key)) }
            return value.isEmpty ? nil : value
        }
        guard let legacy else { return nil }
        guard !legacy.isEmpty else {
            UserDefaults.standard.removeObject(forKey: legacyKey(key))
            return nil
        }
        store(legacy, key: key)
        return legacy
    }

    static func set(_ value: String, forKey key: String) {
        if value.isEmpty {
            remove(key)
            return
        }
        lock.lock()
        defer { lock.unlock() }
        store(value, key: key)
    }

    static func remove(_ key: String) {
        lock.lock()
        defer { lock.unlock() }
        if deleteOrMark(key) {
            memory[key] = nil
        } else {
            // 지우지 못한 옛 값이 다시 읽히지 않게 한다.
            memory[key] = ""
            diag("安全存储: Keychain 删除失败（key=\(key)）")
        }
        UserDefaults.standard.removeObject(forKey: legacyKey(key))
    }

    // MARK: 内部

    /// 잠근 상태에서 부른다.
    private static func store(_ value: String, key: String) {
        if keychainSet(value, key: key) {
            memory[key] = nil
            UserDefaults.standard.removeObject(forKey: deletedKey(key))
        } else {
            memory[key] = value
            // 다음에 켰을 때 옛 값이 되살아나지 않게 한다.
            _ = deleteOrMark(key)
            diag("安全存储: Keychain 写入失败，仅保存在内存（key=\(key)）")
        }
        UserDefaults.standard.removeObject(forKey: legacyKey(key))
    }

    /// 지우지 못하면 표시를 남겨, 앱을 다시 켜도 옛 값이 되살아나지 않게 한다.
    private static func deleteOrMark(_ key: String) -> Bool {
        let isDeleted = keychainDelete(key)
        if isDeleted {
            UserDefaults.standard.removeObject(forKey: deletedKey(key))
        } else {
            UserDefaults.standard.set(true, forKey: deletedKey(key))
        }
        return isDeleted
    }

    /// "지웠어야 하는 값" 표시. 비밀 값은 들어가지 않는다.
    static func deletedKey(_ key: String) -> String {
        "secure_deleted_\(key)"
    }

    /// 예전 버전이 암호화 없이 저장하던 자리. 이제 옮기고 지우기만 한다.
    static func legacyKey(_ key: String) -> String {
        "secure_fallback_\(key)"
    }

    private static func baseQuery(_ key: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: key,
        ]
    }

    private static func keychainSet(_ value: String, key: String) -> Bool {
        let attributes: [String: Any] = [
            kSecValueData as String: Data(value.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock,
        ]
        let query = baseQuery(key)
        if SecItemUpdate(query as CFDictionary, attributes as CFDictionary) == errSecSuccess { return true }
        SecItemDelete(query as CFDictionary)
        return SecItemAdd(query.merging(attributes) { $1 } as CFDictionary, nil) == errSecSuccess
    }

    private static func keychainGet(_ key: String) -> String? {
        var query = baseQuery(key)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let string = String(data: data, encoding: .utf8) else { return nil }
        return string
    }

    private static func keychainDelete(_ key: String) -> Bool {
        let status = SecItemDelete(baseQuery(key) as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }
}
