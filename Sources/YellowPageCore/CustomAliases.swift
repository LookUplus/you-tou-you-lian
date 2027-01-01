import Foundation

/// Optional user-maintained local alias table (signature -> existing company name in the chosen account).
/// Lives beside journals in `~/Library/Application Support/YellowPage/aliases.json`; never bundled into the app.
public enum CustomAliases {
    public static let fileName = "aliases.json"
    public static let maximumEntries = 5000
    public static let maximumBytes = 1024 * 1024

    public static func load(from directory: URL) throws -> [String: String]? {
        let url = directory.appendingPathComponent(fileName)
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data: Data
        do { data = try Data(contentsOf: url, options: [.mappedIfSafe]) }
        catch { throw Failure("无法读取自定义别名文件 \(fileName)，请检查文件权限。") }
        guard data.count <= maximumBytes else { throw Failure("自定义别名文件过大（上限 1 MB）。") }
        let raw: [String: String]
        do { raw = try JSONDecoder().decode([String: String].self, from: data) }
        catch { throw Failure("自定义别名文件 \(fileName) 格式有误：应为 JSON 对象，例如 {\"子品牌签名\": \"目标企业名称\"}。") }

        var result: [String: String] = [:]
        var normalizedKeys: [String: String] = [:]
        for (rawKey, rawValue) in raw {
            let key = rawKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let value = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !key.isEmpty, !value.isEmpty else { continue }
            guard key.count <= 128, value.count <= 128 else {
                throw Failure("自定义别名文件中有超过 128 字的名称，请精简后重试。")
            }
            let keyNorm = SignatureMatcher.key(key)
            let valueNorm = TextRules.name(value)
            guard !keyNorm.isEmpty, !valueNorm.isEmpty else { continue }
            if let prevTarget = normalizedKeys[keyNorm], prevTarget != valueNorm {
                throw Failure("自定义别名文件中有指向不同企业的等价重复键：\(key)")
            }
            normalizedKeys[keyNorm] = valueNorm
            result[key] = value
        }
        guard result.count <= maximumEntries else { throw Failure("自定义别名条目过多（上限 \(maximumEntries) 条）。") }
        return result.isEmpty ? nil : result
    }
}
