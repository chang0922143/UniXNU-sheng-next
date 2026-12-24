import Foundation

struct BootArgsDraft: Equatable, Sendable {
    let text: String
    let isPartial: Bool
    let overrideKeys: [String]
    let byteCount: Int
    let tokenCount: Int
}

enum BootArgsEditorError: LocalizedError, Equatable {
    case tooLong(Int)
    case invalidKey(String)
    case invalidValue(key: String, value: String)
    case emptyChange

    var errorDescription: String? {
        switch self {
        case .tooLong(let bytes):
            return "合并后的启动参数为 \(bytes) 字节，超过 1000 字节上限，请减少修改项。"
        case .invalidKey(let key):
            return "参数名“\(key)”包含不支持的字符。"
        case .invalidValue(let key, let value):
            return "参数“\(key)”的值“\(value)”包含不支持的字符。"
        case .emptyChange:
            return "尚未修改任何参数。"
        }
    }
}

/// 纯函数：把用户改动的参数合并到当前 boot-args（若可读），或生成只包含改动项的追加片段。
enum BootArgsEditor {
    static let maxBytes = 1000
    private static let keyPattern = #"^[A-Za-z0-9_.-]+$"#
    private static let valuePattern = #"^[A-Za-z0-9_.,-]+$"#

    static func parseTokens(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == " " || $0 == "\t" || $0 == "\n" || $0 == "\r" }).map(String.init)
    }

    static func tokenKey(_ token: String) -> String {
        if let eq = token.firstIndex(of: "=") {
            return String(token[..<eq])
        }
        return token
    }

    static func merge(base: String?, overrides: [String: String]) throws -> BootArgsDraft {
        let cleanedBase = (base ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let sortedKeys = overrides.keys.sorted()
        var overrideTokens: [String] = []
        var effectiveKeys: [String] = []
        for key in sortedKeys {
            guard key.range(of: keyPattern, options: .regularExpression) != nil else {
                throw BootArgsEditorError.invalidKey(key)
            }
            let value = (overrides[key] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty else { continue }
            guard value.range(of: valuePattern, options: .regularExpression) != nil else {
                throw BootArgsEditorError.invalidValue(key: key, value: value)
            }
            overrideTokens.append("\(key)=\(value)")
            effectiveKeys.append(key)
        }

        let overrideKeySet = Set(effectiveKeys)
        let resultTokens: [String]
        let isPartial: Bool
        if cleanedBase.isEmpty {
            resultTokens = overrideTokens
            isPartial = true
        } else {
            var kept = parseTokens(cleanedBase).filter { !overrideKeySet.contains(tokenKey($0)) }
            kept.append(contentsOf: overrideTokens)
            resultTokens = kept
            isPartial = false
        }

        let text = resultTokens.joined(separator: " ")
        let bytes = text.utf8.count
        if bytes > maxBytes {
            throw BootArgsEditorError.tooLong(bytes)
        }
        return BootArgsDraft(
            text: text,
            isPartial: isPartial,
            overrideKeys: effectiveKeys,
            byteCount: bytes,
            tokenCount: resultTokens.count
        )
    }
}