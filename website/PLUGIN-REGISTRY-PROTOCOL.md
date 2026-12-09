# EdgeDeck Unified Plugin Registry Protocol v1 & Release Guide
# EdgeDeck 统一插件注册表协议 v1 与单插件独立发布指南

> **Schema**: [`docs/schemas/edgedeck-registry.v1.schema.json`](schemas/edgedeck-registry.v1.schema.json)  
> **Packer & Index CLI**: `scripts/release-plugin-pack.py`  
> **CI Workflow**: [`.github/workflows/release-plugin.yml`](../.github/workflows/release-plugin.yml)

---

## 1. Architecture Overview / 架构概览

EdgeDeck Plugin Registry Protocol **v1** decouples plugin discovery, verification, and distribution from any specific hosting provider. Official GitHub Releases + GitHub Pages (`docs/registry/index.json`), third-party HTTPS CDNs (Cloudflare R2 / S3 / OSS), and enterprise internal HTTPS servers all speak the exact same JSON contract.

EdgeDeck 插件注册表协议 **v1** 将插件发现、校验与分发彻底与托管平台解耦：官方 GitHub Pages + GitHub Releases、第三方静态 CDN 以及企业内网 HTTPS 服务均可按同一套 JSON 契约提供插件源。

```text
Tag push (ext/<id>@<ver>) / workflow_dispatch
   │
   ▼  .github/workflows/release-plugin.yml (macos-14)
1. Validate manifest.id == dir && manifest.version == tag_version
2. Conditional Rust L1 Universal build (arm64 + x86_64 -> lipo) [skipped for pure scripts]
3. Static validation (edgedeck-kit / packer) + plugin unittest
4. Deterministic .edgedeckext ZIP + sha256 + treeSha256 (release-plugin-pack.py pack)
5. Optional Ed25519 signature (secrets.EDGEDECK_REGISTRY_ED25519_KEY_PEM)
6. Publish dedicated GitHub Release (ext/<id>@<ver>, --latest=false)
   │
   ▼  Serialized job (concurrency: edgedeck-registry-index-update)
7. Incremental update-index + validate-index -> push docs/registry/index.json
   │
   ▼  EdgeDeck Host (manual user action only, zero background polling)
8. HTTPS fetch (<= 512 KB, 10s timeout) -> compatibility check -> mirror failover
   -> SHA-256 pre-extract -> ZIP Central Directory preflight -> treeSha256
   -> Ed25519 verify -> atomic same-volume swap (with rollback) -> PendingReTrust
```

### Core Security Invariants / 核心安全不变量

- **HTTPS-Only & Manual Fetch**: All feed URLs, `downloadURL`, `mirrors`, `artifacts[].url`, `homepage`, and `repository` MUST use `https://`. Feeds are capped at **512 KB (524,288 bytes)** with a 10 s timeout and are fetched **only on explicit user action** (zero background polling).
- **Archive & Tree Integrity**: Every `.edgedeckext` ZIP is verified against `sha256` **before extraction**, strictly preflighted via its Central Directory (no `..`, no leading `/` or `\`, no symlinks `S_IFLNK`, no FIFO/device/socket, `<= 10 MB` uncompressed, `<= 128` files), and verified against `treeSha256` **after extraction**.
- **Atomic Upgrade & Config Preservation**: Upgrades stage on the same volume and swap atomically with automatic rollback on failure. User configuration (`ExtensionConfigs/<id>.json`) is never overwritten.
- **Zero-Implicit-Trust**: Newly installed or upgraded extensions always revoke prior trust and enter `Untrusted` / `PendingReTrust` until explicitly approved by the user.

---

## 2. Schema Field Summary & Backward Compatibility / 协议字段与向后兼容

Full specification: [`docs/schemas/edgedeck-registry.v1.schema.json`](schemas/edgedeck-registry.v1.schema.json).

### Top-Level Feed Object / 顶层索引对象

| Field | Required | Type | Description / 说明 |
|---|---|---|---|
| `protocolVersion` | Yes | `integer` (`1`) | Protocol version; host rejects unsupported versions `> 1`. |
| `registryId` | Yes | `safeIdentifier` | Unique ASCII registry ID (e.g. `io.edgedeck.official`). |
| `name` | Yes | `string` (1..80) | Human-readable display name (e.g. `EdgeDeck Official`). |
| `generatedAt` | Yes | `RFC3339` UTC | Timestamp when the index was last generated. |
| `publicKey` | No | `ed25519:<b64>` | Optional Ed25519 raw 32-byte public key for signature verification. |
| `items` | Yes | `array` (<= 512) | Unique by `item.id`, deterministically sorted ascending by `item.id`. |

### `registryItem` Key Fields / 插件条目核心字段

| Field | Required | Description / 说明 |
|---|---|---|
| `id`, `name`, `version`, `author`, `category` | Yes | Identity & SemVer 2.0.0 (`id` and `version` must match `manifest.json`). |
| `subtitle` *(or alias `description`)* | One of | One-line marketplace summary (1..240 chars). |
| `downloadURL` / `artifacts` | One of* | Shorthand HTTPS URL and/or platform-keyed `artifacts` map (`any`, `darwin-universal`, `darwin-arm64`, `darwin-x86_64`). Host resolution order: `[currentPlatform, "darwin-universal", "any"]`. |
| `mirrors` | No | Up to 5 ordered HTTPS failover mirror URLs. |
| `sha256`, `treeSha256`, `sizeBytes` | Recommended | Pre-extract archive digest, post-extract deterministic tree digest, compressed size (`<= 10 MB`). |
| `signature` | No | Optional `ed25519:<base64-64B>` signature over the canonical signing payload. |
| `minHostVersion` | No | Minimum EdgeDeck host SemVer required (e.g. `0.3.0`). Incompatible upgrades are blocked in UI. |
| `channel` | No | `stable` (default), `beta`, or `canary`. |
| `releaseNotes` *(or alias `changelog`)* | No | Concise release notes (<= 1000 chars). |
| `isOfficial`, `isRecommendedDefault`, `showcase`, `tags`, `icon`, `homepage`, `repository`, `license`, `updatedAt` | No | Marketplace presentation and provenance metadata. |

*\*`bundledTemplateName` is strictly for offline bundled snapshots inside `EdgeDeck.app` and MUST NOT be the sole install source in remote HTTPS feeds.*

### Backward Compatibility with Legacy Feeds / 旧版索引兼容

The EdgeDeck host transparently decodes both **Registry Protocol v1** (`protocolVersion: 1`) and legacy `market-index.json` feeds:
- Legacy feeds without `protocolVersion` or `artifacts` continue to work via shorthand `downloadURL`, `sha256`, `description` (mapped to `subtitle`), and `changelog` (mapped to `releaseNotes`).
- Existing `.github/workflows/publish-market.yml` rolling releases remain untouched and compatible.

---

## 3. Single-Plugin Release Quickstart / 单插件独立发布速查

Each plugin in `extensions-examples/<plugin-id>/` can be released independently without releasing the EdgeDeck host app.

### Method A: Git Tag Push (Recommended) / 方式 A：推送标签（推荐）

Both `ext/<plugin-id>@<semver>` and `ext/<plugin-id>/v<semver>` tag formats are supported. First ensure `extensions-examples/<plugin-id>/manifest.json` has the matching `"version"`:

```bash
# 1. Bump version in extensions-examples/system-controls/manifest.json (e.g. "1.1.0")
# 2. Commit and push to main
git add extensions-examples/system-controls/manifest.json
git commit -m "feat(system-controls): bump version to 1.1.0"
git push origin main

# 3. Tag and push to trigger .github/workflows/release-plugin.yml
git tag ext/system-controls@1.1.0
git push origin ext/system-controls@1.1.0
```

> **Fail-Fast Contract**: If the tag version does not exactly equal `manifest.json`'s `"version"`, the workflow aborts immediately before building or publishing.
>
> **Zero-Rust Fast Path**: Pure Python/Shell plugins (no `bin/` and not in `scripts/build-rust-core.sh`) automatically select `platform=any` and skip Rust compilation entirely. Plugins using `rust-core` automatically build `aarch64-apple-darwin` + `x86_64-apple-darwin` and merge them via `lipo` into a `darwin-universal` Mach-O binary.

### Method B: Manual `workflow_dispatch` / 方式 B：手动触发

In GitHub **Actions → Release Single Plugin (Registry v1) → Run workflow**:
- `plugin_id`: Directory name under `extensions-examples/` (e.g. `context-press`)
- `platform`: `auto` (default), `any`, `darwin-universal`, `darwin-arm64`, or `darwin-x86_64`
- `channel`: `stable` (default), `beta`, or `canary`
- `min_host_version`: Minimum host SemVer (default `0.3.0`)
- `release_notes`: Optional changelog summary
- `mirror_base_url`: Optional HTTPS CDN mirror prefix (e.g. `https://cdn.example.com/edgedeck/ext`)

---

## 4. Ed25519 Key Generation & GitHub Secret Setup / Ed25519 签名密钥配置

Ed25519 signing is **optional** in CI: if `EDGEDECK_REGISTRY_ED25519_KEY_PEM` is not configured, the workflow gracefully skips signing and publishes unsigned SHA-256 + `treeSha256` artifacts. When configured, EdgeDeck verifies signatures against the feed's `publicKey` and displays the verified badge (`官方已验签`).

### Generate a Key Pair (OpenSSL 3) / 生成密钥对

> **macOS note**: macOS `/usr/bin/openssl` is LibreSSL and lacks Ed25519 `-rawin`. Use Homebrew OpenSSL 3 (`brew install openssl@3`, path `/opt/homebrew/opt/openssl@3/bin/openssl`) or Linux OpenSSL 3.

```bash
OPENSSL_BIN="/opt/homebrew/opt/openssl@3/bin/openssl" # or `openssl` on Linux

# 1. Generate Ed25519 private key (PKCS#8 PEM)
"$OPENSSL_BIN" genpkey -algorithm ED25519 -out edgedeck-registry-ed25519.pem
chmod 600 edgedeck-registry-ed25519.pem

# 2. Inspect the corresponding Registry v1 publicKey value (ed25519:<base64-32B>)
PUB_B64=$("$OPENSSL_BIN" pkey -in edgedeck-registry-ed25519.pem -pubout -outform DER | tail -c 32 | openssl base64 -A)
echo "ed25519:${PUB_B64}"
```

### Configure GitHub Actions Secret / 配置仓库 Secret

1. Open **Settings → Secrets and variables → Actions → New repository secret**.
2. Name: `EDGEDECK_REGISTRY_ED25519_KEY_PEM`
3. Value: Paste the full PKCS#8 PEM contents of `edgedeck-registry-ed25519.pem` (including the PEM header and footer lines).
4. Back up the private key in a password manager and delete the local file (`rm -f edgedeck-registry-ed25519.pem`).

---

## 5. `treeSha256` & Canonical Signing Payload Spec / 目录树哈希与规范签名载荷

### Deterministic `treeSha256` Formula / 确定性目录树哈希算法

Identical across Rust (`rust-core/src/tree_hash.rs`), Swift (`EdgeDeckCore`), and Python (`scripts/release-plugin-pack.py`):

1. Walk all regular files under `<plugin-root>/` recursively (symlinks, FIFOs, sockets, and device nodes are forbidden).
2. Normalize each relative path to POSIX `/` separators and sort lexicographically by raw UTF-8 bytes.
3. Skip **only** `.DS_Store` and AppleDouble `._*` files. Strictly **include** `.pyc`, `.pyo`, `__pycache__`, `.dylib`, and native binaries so no hidden payload can bypass verification.
4. Feed into a single SHA-256 hasher for each file:
   ```text
   SHA256_Update( UTF8(relPath) || 0x00 || fileBytes || 0x00 )
   ```
5. Output lowercase 64-char hexadecimal digest.

### Canonical Ed25519 Signing Payload / 规范 Ed25519 签名载荷

Exact UTF-8 byte sequence with **5 lines separated by `\n` and NO trailing newline**:

```text
edgedeck-ext-v1\n<id>\n<version>\n<archive_sha256_lower>\n<tree_sha256_lower_or_empty>
```

Example generation and signing with `scripts/release-plugin-pack.py`:

```bash
python3 -B scripts/release-plugin-pack.py signing-message \
  --id "system-controls" \
  --version "1.1.0" \
  --sha256 "<64-hex-archive-sha256>" \
  --tree-sha256 "<64-hex-tree-sha256>" > payload.bin

"$OPENSSL_BIN" pkeyutl -sign -inkey edgedeck-registry-ed25519.pem -rawin -in payload.bin \
  | openssl base64 -A \
  | awk '{print "ed25519:" $0}'
```

- **Public Key format**: `ed25519:<base64(raw-32-byte-pubkey)>`
- **Signature format**: `ed25519:<base64(raw-64-byte-signature)>`

---

## 6. Third-Party & Enterprise Private Feed Guide / 第三方与企业私有源指南

Any team or developer can host a self-contained EdgeDeck Registry v1 feed on Cloudflare R2, AWS S3, GitHub Pages, or an internal HTTPS server:

```bash
# 1. Pack a deterministic .edgedeckext archive and metadata file
python3 -B scripts/release-plugin-pack.py pack \
  --plugin-dir ./my-internal-plugin \
  --output ./dist/my-internal-plugin-1.0.0.edgedeckext \
  --platform any \
  --meta-out ./dist/meta.json

# 2. Upload ./dist/my-internal-plugin-1.0.0.edgedeckext to your HTTPS host / CDN

# 3. Incrementally update your registry index.json (with optional mirror & signature)
python3 -B scripts/release-plugin-pack.py update-index \
  --index ./dist/index.json \
  --meta ./dist/meta.json \
  --download-url "https://plugins.example.com/releases/my-internal-plugin-1.0.0.edgedeckext" \
  --mirror "https://cdn-backup.example.com/releases/my-internal-plugin-1.0.0.edgedeckext" \
  --channel stable \
  --min-host-version "0.3.0" \
  --release-notes "Initial internal release" \
  --registry-id "com.example.internal" \
  --registry-name "Example Corp Plugins"

# 4. Validate index.json against all Registry v1 schema & security invariants
python3 -B scripts/release-plugin-pack.py validate-index ./dist/index.json
```

Publish `./dist/index.json` over HTTPS (must be `<= 512 KB`, `Content-Type: application/json`), then add the feed URL in **EdgeDeck → Plugin Marketplace → Registry Sources**.
