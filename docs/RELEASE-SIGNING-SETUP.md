# EdgeDeck 正式发版签名、Apple 公证与 Sparkle 2 自动更新配置指南

本指南帮助仓库维护者完成一次性的签名与公证凭证配置。配置完成后，每次推送 `v*` 标签（例如 `v0.8.0`），GitHub Actions 会自动完成：

1. 编译 Rust L1 核心与 Swift 6 Release 二进制并嵌入 `Sparkle.framework`
2. 严格按「由内到外」顺序执行 Apple Developer ID + Hardened Runtime 签名
3. 提交 Apple Notary Service 公证并装订（Staple）公证票据（确保用户更新后完整保留 macOS 辅助功能 / 录屏等 TCC 权限）
4. 生成带 EdDSA（Ed25519）签名的 `appcast.xml`、`EdgeDeck-<version>.zip`、`EdgeDeck-<version>.dmg` 与 `SHA256SUMS.txt` 并发布到 GitHub Release

---

## 第一步：生成 Sparkle 2 EdDSA 密钥对

Sparkle 2 使用 Ed25519 非对称签名校验每个更新包的完整性（私钥仅保存在 GitHub Secrets 中，公钥写入 `Info.plist` 的 `SUPublicEDKey`）。

1. 在仓库根目录解析 Sparkle 依赖以获取官方工具：

```bash
swift package resolve
```

2. 生成密钥对（公钥会直接打印到终端，私钥存入本机登录钥匙串）：

```bash
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account edgedeck-release
```

终端会输出类似内容，记下 `<string>...</string>` 中的 Base64 公钥作为 **`SPARKLE_EDDSA_PUBLIC_KEY`**：

```xml
<key>SUPublicEDKey</key>
<string>BASE64_PUBLIC_KEY_HERE</string>
```

3. 导出私钥到临时文件，复制其单行 Base64 内容作为 **`SPARKLE_EDDSA_PRIVATE_KEY`**，然后立即删除临时文件：

```bash
.build/artifacts/sparkle/Sparkle/bin/generate_keys --account edgedeck-release -x /tmp/sparkle-ed-private.key
cat /tmp/sparkle-ed-private.key
rm -f /tmp/sparkle-ed-private.key
```

> **注意**：请妥善备份该私钥（例如存入密码管理器）。一旦更换密钥对，旧版本客户端将无法通过签名校验自动升级到新版本。

---

## 第二步：导出 Apple Developer ID Application 证书（`.p12`）

需要有效的 Apple Developer Program 会员账号（个人或组织均可）。

1. 前往 Apple Developer 控制台 → **Certificates, Identifiers & Profiles** → **Certificates** → 点击 **+**。
2. 选择 **Developer ID Application**（用于 Mac App Store 之外的分发与公证），按提示上传 CSR 并下载生成的 `.cer` 文件。
3. 双击 `.cer` 导入 macOS **钥匙串访问（Keychain Access）** → **登录（login）** → **我的证书（My Certificates）**。
4. 确认证书包含可展开的私钥，右键该 `Developer ID Application: <Your Name> (<TEAM_ID>)` 证书 → **导出…** → 选择 **个人信息交换（.p12）**，设置一个强导出密码（记作 **`APPLE_DEVELOPER_CERT_PASSWORD`**）。
5. 将 `.p12` 编码为单行 Base64（记作 **`APPLE_DEVELOPER_CERT_P12_BASE64`**），随后清理临时文件：

```bash
base64 -i /path/to/DeveloperIDApplication.p12 | tr -d '\n' | pbcopy
```

---

## 第三步：准备 Apple 公证凭证（二选一，推荐方案 A）

### 方案 A（推荐）：App Store Connect API Key（`.p8`）

免 Apple ID 二次验证与 App 专用密码，适合长期自动化 CI：

1. 前往 App Store Connect → **用户和访问（Users and Access）** → **集成（Integrations）** → **App Store Connect API**。
2. 生成或复用一个具有 `Developer` / `Admin` 权限的 API 密钥（`.p8`），记录页面顶部的 **Issuer ID**（UUID，记作 **`APPLE_ASC_ISSUER_ID`**）与密钥 **Key ID**（记作 **`APPLE_ASC_KEY_ID`**）。
3. 将 `.p8` 文件编码为单行 Base64（记作 **`APPLE_ASC_KEY_P8_BASE64`**）：

```bash
base64 -i /path/to/AuthKey_XXXXXXXXXX.p8 | tr -d '\n' | pbcopy
```

### 方案 B（备选）：Apple ID + App 专用密码

1. 登录 Apple Account 管理页（`https://account.apple.com`）→ **登录与安全性** → **App 专用密码（App-Specific Passwords）**。
2. 新建一个标签如 `EdgeDeck GitHub Notarize` 的专用密码，复制生成的 `xxxx-xxxx-xxxx-xxxx` 密码作为 **`APPLE_APP_SPECIFIC_PASSWORD`**。
3. 在 Apple Developer 控制台的 **Membership details** 中确认你的 10 位 Team ID（记作 **`APPLE_TEAM_ID`**），以及对应 Apple ID 邮箱（记作 **`APPLE_ID`**）。

---

## 第四步：在 GitHub 仓库配置 Actions Secrets

打开仓库的 **Settings → Secrets and variables → Actions → New repository secret**，依次添加：

### 基础签名与 Sparkle 密钥（必选，4 项）

| # | Secret 名称 | 说明 |
|---|---|---|
| 1 | `APPLE_DEVELOPER_CERT_P12_BASE64` | Developer ID Application `.p12` 文件的 Base64 编码 |
| 2 | `APPLE_DEVELOPER_CERT_PASSWORD` | 导出 `.p12` 时设置的保护密码 |
| 3 | `SPARKLE_EDDSA_PUBLIC_KEY` | Sparkle `generate_keys` 输出的 32 字节 Base64 公钥（写入 `SUPublicEDKey`） |
| 4 | `SPARKLE_EDDSA_PRIVATE_KEY` | Sparkle `generate_keys -x` 导出的私钥（用于签名 `appcast.xml`） |

### Apple 公证凭证（方案 A 与方案 B 二选一，各 3 项）

**方案 A（推荐 · API Key）**：
| # | Secret 名称 | 说明 |
|---|---|---|
| 5A | `APPLE_ASC_KEY_P8_BASE64` | App Store Connect API `.p8` 文件的单行 Base64 |
| 6A | `APPLE_ASC_KEY_ID` | App Store Connect API Key ID |
| 7A | `APPLE_ASC_ISSUER_ID` | App Store Connect API Issuer ID（UUID） |

**方案 B（备选 · App 专用密码）**：
| # | Secret 名称 | 说明 |
|---|---|---|
| 5B | `APPLE_ID` | Apple Developer 账号邮箱（用于 `notarytool` 公证） |
| 6B | `APPLE_TEAM_ID` | 10 位 Apple Developer Team ID（例如 `A1B2C3D4E5`） |
| 7B | `APPLE_APP_SPECIFIC_PASSWORD` | Apple Account 生成的 App 专用密码 |

> 可选：若 `.p12` 中包含多个证书，可在 **Settings → Secrets and variables → Actions → Variables** 中设置 `APPLE_SIGN_IDENTITY` 显式指定证书全称；留空时工作流会自动识别唯一的 `Developer ID Application:` 身份。

---

## 第五步：发布首个支持一键自动更新的版本

1. 确认 `packaging/release-version.json` 中的 `version` 与目标版本一致、`build` 已递增，主干工作区干净且通过本地自检。

```bash
swift test -Xswiftc -warnings-as-errors
python3 -B -m unittest discover -s scripts/tests -p 'test_publish_release*.py'
./scripts/verify-oss-gate.sh
```

2. 推送新版本标签（例如 `v0.8.0`）：

```bash
git tag -a v0.8.0 -m "EdgeDeck v0.8.0"
git push origin v0.8.0
```

3. 前往 GitHub 仓库的 **Actions** 页查看 `Release EdgeDeck (Signed + Notarized + Sparkle 2)` 工作流进度。完成后，GitHub Release 会自动包含：
   - `EdgeDeck-0.8.0.zip`（供 Sparkle 2 自动更新拉取并校验 EdDSA 签名）
   - `EdgeDeck-0.8.0.dmg`（供新用户拖入 `/Applications` 安装）
   - `appcast.xml`（同时可通过 `https://github.com/Harzva/EdgeDeck/releases/latest/download/appcast.xml` 稳定访问）
   - `SHA256SUMS.txt`

4. 也可以在 GitHub Actions 页面通过 **Run workflow (`workflow_dispatch`)** 手动输入版本号触发构建。

## 发布失败后如何恢复

macOS 构建任务在签名、公证和装订成功后校验 Sparkle 更新信息，生成校验和，并将上面四个文件保存为同一次运行的构建产物，保留 30 天。独立的 **Publish GitHub Release** 任务按产物 ID 下载，核对构建时记录的清单摘要、文件内容与目标提交，无需 Apple 或 Sparkle 私钥。

遇到 HTTP 500 等服务端错误、408、限流或连接中断，发布脚本会退避并加入随机延迟，含首次请求最多尝试 5 轮。若 GitHub 要求等待超过 120 秒，任务会停止，待限流解除后再重跑。

每轮先查询远端状态。新版本先创建草稿，跳过大小和 SHA-256 一致的文件，补传缺失文件，最后上传 `appcast.xml`。四个文件全部核验后才公开草稿。若上次请求已成功但响应丢失，重试可直接确认结果。

| 情况 | 处理方式 |
|---|---|
| 构建任务成功，只有发布任务因临时故障失败 | 在 **Actions** 打开原运行，选择 **Re-run failed jobs**。也可在仓库中执行 `gh run rerun RUN_ID --failed`，将 `RUN_ID` 换成原运行编号。选择 **Re-run all jobs** 会重新签名和公证。 |
| 标签指向其他提交、预发布状态不符、同名附件摘要不符或无法核验 | 先核对标签、草稿和附件来源。脚本会停止并保留已有文件。仅允许清理上传中断留下的同名零字节 `starter` 占位。已发布版本需要更改内容时，请使用新版本号。 |
| 旧工作流未保存产物、归档失败、产物已删除或过期 | 无法通过重跑发布任务取回原安装包。确认远端无冲突后，在包含新流程和目标版本清单的提交上重新发起完整构建。 |

---

## 本地调试打包说明

在同一路径安装 EdgeDeck 的后续构建时，应持续使用相同的签名身份，让 macOS 可以识别先前的录屏授权。以下命令在钥匙串里只有一个有效的 Developer ID Application 身份时自动选用它，并生成 `dist/EdgeDeck.app`。应用内嵌 `Sparkle.framework` 和完整 `Info.plist`。未设置 `SUPublicEDKey` 时，更新器使用只读版本检查。

```bash
./scripts/package-app.sh
```

有多个可用身份时，请通过 `--sign-identity` 或 `APPLE_SIGN_IDENTITY` 指定固定身份。找不到唯一身份且未指定时，脚本沿用 ad-hoc 签名。也可传入 `--sign-identity -` 显式生成 ad-hoc 包。这类包的签名身份随可执行文件改变，更新后可能需要重新授权。从旧 ad-hoc 包首次切换至 Developer ID 签名时，macOS 也可能要求重新授权。

如需本地验证带 Developer ID 签名与公证的完整流程（以方案 A 为例）：

```bash
APPLE_ASC_KEY_PATH="/path/to/AuthKey_XXXXXXXXXX.p8" \
APPLE_ASC_KEY_ID="YOUR_KEY_ID" \
APPLE_ASC_ISSUER_ID="YOUR_ISSUER_UUID" \
SPARKLE_EDDSA_PRIVATE_KEY="<BASE64_PRIVATE_KEY>" \
./scripts/package-app.sh \
  --version 0.8.0 \
  --build 42 \
  --sign-identity "Developer ID Application: Your Name (YOURTEAMID)" \
  --su-public-ed-key "<BASE64_PUBLIC_KEY>" \
  --notarize \
  --create-zip \
  --create-dmg \
  --generate-appcast
```
