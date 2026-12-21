<div align="center">

<img src="assets/images/icon.png" width="128" height="128" alt="HMClash cat with a green scarf">

# HMClash

An open-source proxy client for HarmonyOS, built on [FlClash](https://github.com/concord-net/FlClash) and [Concord](https://github.com/concord-net/concord).

**English** · [简体中文](README_zh_CN.md)

[Build from source](#build-from-source) · [Compatibility](harmony/COMPATIBILITY.md) · [Upstream merges and releases](harmony/RELEASE.md) · [Device tests](harmony/VALIDATION.md) · [Porting plan](harmony/PLAN.md) · [GPL-3.0](LICENSE)

</div>

## Project status

HMClash is in development. This branch targets **ARM64 phones** and uses [FlClash v0.9.7](https://github.com/concord-net/FlClash/releases/tag/v0.9.7) as its baseline.
[HMClash v0.9.7 revision 1](https://github.com/suyar/HMClash/releases/tag/hmclash/v0.9.7+1) includes source and an **unsigned ARM64 HAP**. Sign it for your device before installing. Back up your data before upgrading from 0.9.5. The database migrates from version 26 to 27. System VPN support is experimental and requires API 22 or later.

The `com.follow.hmclash` build has passed launch and core response checks on a Huawei Mate X5 running HarmonyOS 7.0 (API 26).
See the [validation log](harmony/VALIDATION.md) for the current build’s test results and open cases.

## Using HMClash

- **Profiles** — Import a subscription link or create a local profile. HMClash does not provide proxy servers or subscriptions.
- **Routing** — Select proxy groups, test latency and use Concord rules. Tap the active profile on the dashboard to see its external resources, including subscription rule sets.
- **Diagnostics** — Inspect connections, DNS queries and logs. Remove subscription URLs, credentials and device identifiers before sharing diagnostics.

### Database sources

Open **Tools → Resources → Database source**. The app bundles GEOIP, GEOSITE, MMDB and ASN data.

| Source | Which URLs are used? |
| --- | --- |
| Follow FlClash (default) | Use the global URLs configured in the app. |
| Prefer subscription | Use each valid `geox-url` entry from the active subscription and fall back to the global URL for any missing entry. |
| Custom sources | Use three separately saved URLs. Tap a database to edit its URL. |

Changing the source keeps usable local files. Concord uses MMDB for GEOIP rules. The legacy GEOIP.dat asset is bundled for compatibility. If a GEOSITE category is missing, HMClash updates the site database once and retries rule compilation.

## Build from source

### HarmonyOS build environment

These steps build an ARM64 HAP on Windows. Run them in one PowerShell session. If a command fails, resolve the error before continuing.

| Tool | Requirements |
| --- | --- |
| Git and Python | Install Git for Windows and Python (3.10 or later recommended). Make sure `git` and `python` are on your PATH. |
| DevEco Studio | Install the HarmonyOS SDK and Native SDK (NDK). The [project configuration](ohos/build-profile.json5) declares `5.0.5(17)` as the compatible SDK and `26.0.0` as the target SDK. |
| Go | Use **1.27.3**. The HarmonyOS port depends on this version of the ARM64 runtime. |
| Rust | Use rustup to install Rust 1.100.0 and Cargo with the Windows MSVC toolchain and Visual Studio C++ Build Tools. |
| Flutter OH | The build script downloads `3.50.0+ohos-0.0.1-pre` into `.build/flutter`. No separate Flutter installation is required. |

The first build needs network access for GitHub submodules, Flutter OH on GitCode, package dependencies, SQLite sources and four Geo databases. See [release.json](harmony/release.json) for pinned versions and checksums.

### 1. Prepare the source

If your Git checkout already contains `harmony/build.py`, open the repository root and skip to step 2.

Build the development version from `ohos`. To reproduce an earlier release, check out its HMClash tag and follow the instructions at that tag. The current build needs both submodules and the upstream `v0.9.7` tag.

```powershell
git clone -c core.autocrlf=false --branch ohos https://github.com/suyar/HMClash.git HMClash
Set-Location HMClash
```

### 2. Configure the SDK and verify dependencies

Set `DEVECO_SDK_HOME` to the `sdk` directory inside DevEco Studio. If unset, enter the **DevEco Studio installation directory** when prompted. The command appends `sdk` automatically. The build script loads JBR, Node.js, ohpm and Hvigor from the same installation.

```powershell
if (-not $env:DEVECO_SDK_HOME) {
    $env:DEVECO_SDK_HOME = Join-Path (Read-Host 'DevEco Studio installation directory') 'sdk'
}
$ohos = Join-Path $env:DEVECO_SDK_HOME 'default/openharmony'
$hdc = Join-Path $ohos 'toolchains/hdc.exe'
Test-Path "$ohos/native/llvm/bin/clang.exe"
Test-Path $hdc
$env:GOTOOLCHAIN = 'go1.27.3'
go env GOVERSION
rustup toolchain install 1.100.0
rustup target add --toolchain 1.100.0 aarch64-unknown-linux-ohos
```

Both `Test-Path` calls should return `True` and Go should print `go1.27.3`. Initialize the submodules over HTTPS and verify the upstream tag, core and UI revisions.

```powershell
git -c "url.https://github.com/.insteadOf=git@github.com:" submodule update --init --recursive
python harmony/release.py verify
```

Continue when you see `Verified v0.9.7`. If the tag is missing, run `git fetch --no-tags https://github.com/concord-net/FlClash.git tag v0.9.7` and repeat verification.

### 3. Build an unsigned HAP

For the release HAP, run `python harmony/build.py --release`. It builds Flutter AOT code with VPN support and no traffic, IPC or Geo test modes. For a debug build in safe mode, run the command below.

```powershell
python harmony/build.py
```

The script compiles Concord, the VPN bridge, Rust and SQLite, then stages and packages the Flutter project in `.build/app`. The default safe mode keeps proxy listeners and the system VPN off. The script checks the bundle ID, version, icons, ARM64 libraries and databases, then prints the HAP path and SHA-256 hash.

Both builds use `.build/app/ohos/entry/build/default/outputs/default/`. The first build produces `entry-default-unsigned.hap`. Device installation requires `entry-default-signed.hap` from the next step.

### 4. Configure debug signing

1. Enable USB debugging on one ARM64 HarmonyOS phone, connect it and authorize the computer. Run `& $hdc list targets` and confirm that only this device appears.
2. Open the generated **`.build/app/ohos`** project in DevEco Studio. Under **Project Structure → Project → Signing Configs**, sign in with your HUAWEI ID and enable automatic debug signing for `com.follow.hmclash`.
3. Save the configuration and run the command below from the repository root. Keep certificates and private keys outside the repository and leave the source template `ohos/build-profile.json5` unsigned.

```powershell
python harmony/build.py --reuse-native --signed
```

For a locally signed release build, use `python harmony/build.py --release --signed`. After a successful full build, use `--reuse-native` only while native code, platform patches, SDK and dependencies are unchanged. Otherwise, omit it for a full rebuild.

### 5. Install and verify on a device

Run `python harmony/device.py --release` for a locally signed release build. For a signed debug build, run the command below.

```powershell
python harmony/device.py
```

The script checks the signed HAP, installs or updates `com.follow.hmclash`, launches the app and checks the process, navigation and four core responses after seven seconds. Run `python harmony/device.py --launch-only` to repeat the startup checks without reinstalling.

**Optional system VPN testing** requires API 22 or later. Read the [device test procedure](harmony/PLAN.md), run `python harmony/build.py --signed --vpn-test` and reinstall with `python harmony/device.py`. Manually starting the VPN can replace an active VPN and change device routing and DNS. Stop the VPN after testing and repeat steps 4 and 5 to restore safe mode.

### 6. Per-app routing on HarmonyOS

In **Tools**, open per-app routing and select the allowlist or blocklist. Open **Choose apps → Common HarmonyOS apps** to search the offline list by name, pinyin or bundle ID. The list does not check which apps are installed. Select individual apps, then tap the check mark to save. Enable access control and restart an active VPN to apply changes.

Tap **Update app catalog** to fetch a newer version from the [catalog branch](https://github.com/suyar/HMClash/tree/app-catalog) independently of app releases. The page shows the catalog version and app count. Failed downloads or validation leave the current list intact. A damaged cache falls back to the previous valid copy or the bundled list. Your routing rules and VPN stay unchanged.

Filter by **App category** or turn on **Selected only** to review your draft across categories. **Paste multiple apps** accepts names and full bundle IDs separated by commas or new lines. Submit to review the draft before saving. You can also enter a bundle ID manually, import a text file or use an [HDC catalog](harmony/PLAN.md#可选的本机应用目录).

For UID mapping, connect one unlocked phone to your development computer and run `python harmony/apps.py --sync --bundles com.huawei.hmos.browser`. Replace the example with space-separated bundle IDs. The phone confirms the incremental update. Expired or conflicting UIDs are excluded from package resolution. See [HDC sync and removal](harmony/PLAN.md#可选的本机应用目录).

Authorized builds also offer **Choose installed apps**. Select up to 50 apps per batch. Names are used for display and search. The VPN routes by bundle ID.

The default build omits the restricted permission. Huawei limits `USE_FRAUD_APP_PICKER` to anti-fraud apps. A working debug signature does not establish approval for other uses. See [restrictions and optional build steps](harmony/PLAN.md#系统应用选择器).

## Credits and license

HMClash adapts the [FlClash](https://github.com/concord-net/FlClash) interface and uses the [Concord](https://github.com/concord-net/concord) core and [MetaCubeX rule data](https://github.com/MetaCubeX/meta-rules-dat).
HMClash is distributed under the [GNU GPL v3.0](LICENSE).
