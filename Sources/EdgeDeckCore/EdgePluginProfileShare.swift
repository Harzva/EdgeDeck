import Foundation

public struct EdgePluginProfileEntry: Sendable {
    fileprivate let descriptor: EdgeExtensionDescriptor
    fileprivate let isEnabled: Bool
    fileprivate let values: [String: EdgeConfigValue]

    public init(descriptor: EdgeExtensionDescriptor, isEnabled: Bool, values: [String: EdgeConfigValue]) {
        self.descriptor = descriptor
        self.isEnabled = isEnabled
        self.values = values
    }
}

/// Builds a text profile from installed extensions and their declarative configuration.
public enum EdgePluginProfileShare {
    public static func markdown(entries: [EdgePluginProfileEntry]) -> String {
        guard !entries.isEmpty else { return "# 我的 EdgeDeck Profile\n\n暂无已安装插件。\n" }
        let sorted = entries.sorted {
            if $0.isEnabled != $1.isEnabled { return $0.isEnabled }
            return $0.descriptor.id < $1.descriptor.id
        }
        let enabledCount = entries.filter(\.isEnabled).count
        var lines = ["# 我的 EdgeDeck Profile", "", "已安装 \(entries.count) 个插件，已启用 \(enabledCount) 个。"]
        var omittedSettings = false

        for entry in sorted {
            let manifest = entry.descriptor.manifest
            let id = safeIdentifier(manifest.id)
            let name = safeLabel(manifest.name) ?? id.map(escapeMarkdown) ?? "插件"
            var metadata: [String] = []
            if let id { metadata.append("标识 `\(id)`") }
            if let version = safeVersion(manifest.version) { metadata.append("版本 `\(version)`") }
            metadata.append(entry.isEnabled ? "已启用" : "未启用")
            lines += ["", "## \(name)", "", metadata.joined(separator: " · ")]

            let settings = manifest.configSchema.compactMap { field in
                settingLine(field, value: entry.values[field.key])
            }
            omittedSettings = omittedSettings || settings.count < manifest.configSchema.count
            if settings.isEmpty {
                lines += ["", "无可分享配置。"]
            } else {
                lines.append("")
                lines += settings
            }
        }

        if omittedSettings {
            lines += ["", "其他配置请在接收设备上按需填写。"]
        }
        return lines.joined(separator: "\n") + "\n"
    }

    private static func settingLine(_ field: EdgeExtensionConfigField, value: EdgeConfigValue?) -> String? {
        guard field.type != .string, !isSensitive(field.key), !isSensitive(field.title),
              let label = safeLabel(field.title) ?? safeIdentifier(field.key).map(escapeMarkdown) else {
            return nil
        }
        let effectiveValue = field.sanitizeValue(value)
        guard let rendered = format(effectiveValue, for: field) else { return nil }
        let defaultValue = field.sanitizeValue(nil)
        let suffix = effectiveValue == defaultValue ? "（默认）" : ""
        return "- \(label) · \(rendered)\(suffix)"
    }

    private static func format(_ value: EdgeConfigValue, for field: EdgeExtensionConfigField) -> String? {
        switch (field.type, value) {
        case (.boolean, .bool(let enabled)):
            return enabled ? "开启" : "关闭"
        case (.number, .number(let number)):
            guard let minimum = field.min, let maximum = field.max,
                  minimum.isFinite, maximum.isFinite, number.isFinite,
                  number >= minimum, number <= maximum else { return nil }
            return Int(exactly: number).map(String.init) ?? String(number)
        case (.enumOption, .string(let selected)):
            return formatOption(selected, in: field.options)
        case (.multiSelect, .stringArray(let selected)):
            guard !field.options.isEmpty else { return nil }
            let options = selected.compactMap { formatOption($0, in: field.options) }
            guard options.count == selected.count else { return nil }
            return options.isEmpty ? "未选择" : options.joined(separator: "、")
        default:
            // Free-form strings are not portable between devices.
            return nil
        }
    }

    private static func formatOption(_ value: String, in options: [EdgeConfigOption]) -> String? {
        guard let option = options.first(where: { $0.value == value }),
              let id = safeIdentifier(option.value) else { return nil }
        let literal = "`\(id)`"
        guard option.label != option.value, let label = safeLabel(option.label) else { return literal }
        return "\(label)（\(literal)）"
    }

    private static func safeIdentifier(_ value: String) -> String? {
        guard EdgeExtensionManifest.isSafeIdentifier(value), !containsPrivateLocator(value) else { return nil }
        return value
    }

    private static func safeVersion(_ value: String) -> String? {
        let pattern = #"^[0-9]+(?:\.[0-9]+){0,2}(?:[-+][0-9A-Za-z.-]+)*$"#
        guard value.count <= 40, value.range(of: pattern, options: .regularExpression) != nil,
              !containsPrivateLocator(value) else { return nil }
        return value
    }

    private static func safeLabel(_ raw: String) -> String? {
        let visible = raw.unicodeScalars.map { scalar in
            CharacterSet.controlCharacters.contains(scalar) || scalar.properties.generalCategory == .format
                ? " "
                : String(scalar)
        }.joined()
        let text = visible.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !text.isEmpty, text.count <= 120, !containsPrivateLocator(text) else { return nil }
        return escapeMarkdown(text)
    }

    private static func isSensitive(_ label: String) -> Bool {
        let key = String(label.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) })
        let markers = [
            "password", "passwd", "passphrase", "passcode", "pincode", "token", "apikey",
            "privatekey", "accesskey", "secret", "credential", "cookie", "bearer", "authorization",
            "authcode", "recoverycode", "verificationcode", "sessionid",
            "accountid", "accountnumber", "userid", "username", "emailaddress", "phonenumber",
            "密码", "口令", "密钥", "令牌", "凭据", "验证码", "账号编号", "手机号", "电子邮箱",
        ]
        return key == "pin" || key == "otp" || key == "totp" || markers.contains(where: key.contains)
    }

    private static func containsPrivateLocator(_ value: String) -> Bool {
        // Also filter metadata copied from local manifests, including enum labels.
        let patterns = [
            #"(?i)://|\bfile:|(?:^|[^\p{L}\p{N}])(?:~?/|[a-z]:\\|\\\\)\S|@\S"#,
            #"(?i)\blocalhost\b|\b(?:[0-9]{1,3}\.){3}[0-9]{1,3}\b|(?:[a-f0-9]{0,4}:){2,}[a-f0-9]{0,4}"#,
            #"(?i)\b[\w.-]+\.(?:local|internal|lan)\b|\b[\w.-]+:[0-9]{2,5}\b"#,
            #"(?i)\b(?:sk|ghp|github_pat|xox[baprs])[-_][a-z0-9_.-]+|-----BEGIN"#,
            #"(?i)(?:password|api[-_ ]?key|token|secret|密码|密钥|令牌)\s*[:：=]\s*\S"#,
        ]
        return patterns.contains { value.range(of: $0, options: .regularExpression) != nil }
    }

    private static func escapeMarkdown(_ value: String) -> String {
        let syntax = Set("\\`*_{}[]()<>#!|")
        return value.map { syntax.contains($0) ? "\\\($0)" : String($0) }.joined()
    }
}
