import EdgeDeckCore
import Foundation
import XCTest

final class EdgePluginProfileShareTests: XCTestCase {
    func testIncludesEnabledStateAndEffectiveConfigurationInStableOrder() {
        let fields = [
            EdgeExtensionConfigField(key: "refresh", type: .boolean, title: "自动刷新", defaultValue: .bool(true)),
            EdgeExtensionConfigField(
                key: "interval", type: .number, title: "刷新间隔（秒）", defaultValue: .number(10), min: 5, max: 60
            ),
            EdgeExtensionConfigField(
                key: "mode", type: .enumOption, title: "展示模式", defaultValue: .string("compact"),
                options: [EdgeConfigOption(value: "compact", label: "紧凑"), EdgeConfigOption(value: "full", label: "完整")]
            ),
            EdgeExtensionConfigField(
                key: "sources", type: .multiSelect, title: "来源", defaultValue: .stringArray(["codex"]),
                options: [EdgeConfigOption(value: "codex", label: "Codex"), EdgeConfigOption(value: "claude", label: "Claude")]
            ),
        ]
        let enabled = entry(
            id: "z-radar", name: "窗口雷达", version: "1.4.2", isEnabled: true, fields: fields,
            values: [
                "interval": .number(72), "mode": .string("full"),
                "sources": .stringArray(["codex", "unknown-source", "claude", "codex"]),
            ]
        )
        let disabled = entry(id: "a-preview", name: "试验插件", isEnabled: false)

        let text = EdgePluginProfileShare.markdown(entries: [disabled, enabled])
        XCTAssertEqual(text, EdgePluginProfileShare.markdown(entries: [enabled, disabled]))
        XCTAssertEqual(text, """
        # 我的 EdgeDeck Profile

        已安装 2 个插件，已启用 1 个。

        ## 窗口雷达

        标识 `z-radar` · 版本 `1.4.2` · 已启用

        - 自动刷新 · 开启（默认）
        - 刷新间隔（秒） · 60
        - 展示模式 · 完整（`full`）
        - 来源 · Codex（`codex`）、Claude（`claude`）

        ## 试验插件

        标识 `a-preview` · 版本 `1.0.0` · 未启用

        无可分享配置。

        """)
    }

    func testOmitsPrivateAndUndeclaredValues() {
        let fields = [
            EdgeExtensionConfigField(
                key: "notes", type: .string, title: "备注", defaultValue: .string("Private free text")
            ),
            EdgeExtensionConfigField(
                key: "authCode", type: .number, title: "验证码", defaultValue: .number(1), min: 1, max: 999_999
            ),
            EdgeExtensionConfigField(
                key: "accountId", type: .number, title: "识别号码", defaultValue: .number(1), min: 1, max: 999_999
            ),
            EdgeExtensionConfigField(
                key: "apiToken", type: .enumOption, title: "模式", defaultValue: .string("blueSecret"),
                options: [EdgeConfigOption(value: "blueSecret", label: "Blue secret")]
            ),
            EdgeExtensionConfigField(
                key: "endpoint", type: .enumOption, title: "节点", defaultValue: .string("192.168.25.16"),
                options: [EdgeConfigOption(value: "192.168.25.16", label: "Office")]
            ),
            EdgeExtensionConfigField(
                key: "freeChoice", type: .enumOption, title: "任意选项", defaultValue: .string("unset")
            ),
            EdgeExtensionConfigField(
                key: "freeSources", type: .multiSelect, title: "任意列表", defaultValue: .stringArray([])
            ),
            EdgeExtensionConfigField(
                key: "profileNumber", type: .number, title: "个人数字", defaultValue: .number(0)
            ),
            EdgeExtensionConfigField(
                key: "portable", type: .enumOption, title: "普通配置", defaultValue: .string("default"),
                options: [EdgeConfigOption(value: "default", label: "端口 localhost:9917")]
            ),
            EdgeExtensionConfigField(
                key: "ipv6", type: .enumOption, title: "其他节点", defaultValue: .string("edge"),
                options: [EdgeConfigOption(value: "edge", label: "当前节点 fd00::53")]
            ),
            EdgeExtensionConfigField(
                key: "localMode", type: .enumOption, title: "文件夹布局", defaultValue: .string("grid"),
                options: [EdgeConfigOption(value: "grid", label: "路径：/Users/Example/Protected Fixture")]
            ),
        ]
        let plugin = entry(
            id: "portable-plugin", name: "/Users/Example/Private Directory", version: "https://internal.test/hidden",
            isEnabled: true, fields: fields,
            values: [
                "notes": .string("https://user:password@local.test/other"),
                "authCode": .number(735_864), "accountId": .number(986_254),
                "freeChoice": .string("opaquePrivateEnum"),
                "freeSources": .stringArray(["opaquePrivateList"]),
                "profileNumber": .number(657_368_726),
                "unregistered": .string("rawHiddenConfig"),
            ]
        )
        let text = EdgePluginProfileShare.markdown(entries: [plugin])

        XCTAssertTrue(text.contains("## portable-plugin"))
        XCTAssertTrue(text.contains("普通配置 · `default`"))
        XCTAssertTrue(text.contains("其他配置请在接收设备上按需填写"))
        for sentinel in [
            "Private free text", "user:password", "735864", "986254", "blueSecret", "Blue secret",
            "192.168.25.16", "Office", "opaquePrivateEnum", "opaquePrivateList", "657368726",
            "rawHiddenConfig", "Private Directory", "internal.test", "localhost:9917", "internalPluginDirectory",
            "fd00::53", "Protected Fixture",
        ] {
            XCTAssertFalse(text.contains(sentinel), "Profile contains \(sentinel)")
        }
    }

    func testNeutralizesMarkdownInsideManifestLabels() {
        let field = EdgeExtensionConfigField(
            key: "active", type: .boolean, title: "[状态](伪链接)", defaultValue: .bool(false)
        )
        let plugin = entry(id: "literal", name: "正常\n# [伪标题] <tag>", isEnabled: true, fields: [field])
        let text = EdgePluginProfileShare.markdown(entries: [plugin])
        XCTAssertTrue(text.contains(##"## 正常 \# \[伪标题\] \<tag\>"##))
        XCTAssertTrue(text.contains(#"\[状态\]\(伪链接\)"#))
        XCTAssertFalse(text.contains("\n# [伪标题]"))
    }

    private func entry(
        id: String,
        name: String,
        version: String = "1.0.0",
        isEnabled: Bool,
        fields: [EdgeExtensionConfigField] = [],
        values: [String: EdgeConfigValue] = [:]
    ) -> EdgePluginProfileEntry {
        let descriptor = EdgeExtensionDescriptor(
            rootURL: URL(fileURLWithPath: "/Users/Example/internalPluginDirectory", isDirectory: true),
            manifest: EdgeExtensionManifest(id: id, name: name, version: version, configSchema: fields)
        )
        return EdgePluginProfileEntry(descriptor: descriptor, isEnabled: isEnabled, values: values)
    }
}
