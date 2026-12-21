<div align="center">

<img src="assets/images/icon.png" width="128" height="128" alt="HMClash 绿围巾猫咪图标">

# HMClash

面向鸿蒙 HarmonyOS 的开源代理客户端，基于 [FlClash](https://github.com/concord-net/FlClash) 和 [Concord](https://github.com/concord-net/concord) 开发。

[English](README.md) · **简体中文**

[从源码构建](#从源码构建) · [适配与限制](harmony/COMPATIBILITY.md) · [上游合并与发布](harmony/RELEASE.md) · [真机验证](harmony/VALIDATION.md) · [移植计划](harmony/PLAN.md) · [GPL-3.0](LICENSE)

</div>

## 项目进展

HMClash 目前处于开发阶段，面向 **ARM64 鸿蒙手机**，上游基线为 [FlClash v0.9.7](https://github.com/concord-net/FlClash/releases/tag/v0.9.7)。
[HMClash v0.9.7 修订版 1 发布页](https://github.com/suyar/HMClash/releases/tag/hmclash/v0.9.7+1)提供源码和 **ARM64 未签名 HAP**。安装前需为设备签名。从 0.9.5 升级时，数据库将从 26 迁移到 27，请先备份。系统 VPN 为实验性功能，要求 API 22 或更高版本。

`com.follow.hmclash` 已在华为 Mate X5（HarmonyOS 7.0，API 26）上通过启动和核心响应检查。
当前版本的测试结果与待验证项见[真机验证记录](harmony/VALIDATION.md)。

## 使用说明

- **配置管理**　可导入订阅链接或创建本地配置。HMClash 不提供代理服务器或订阅服务。
- **规则分流**　可切换代理组、测试延迟，使用 Concord 规则分流。点按首页的当前配置卡片，在「外部资源」中查看订阅自带的规则集。
- **运行诊断**　可查看连接、DNS 查询和日志。分享诊断信息前，请移除订阅链接、凭据和设备标识。

### 数据库来源

在 **工具 → 资源 → 数据库来源** 中选择下载策略。应用内置 GEOIP、GEOSITE、MMDB 和 ASN 四个数据库。

| 来源 | 地址选择方式 |
| --- | --- |
| 跟随 FlClash（默认） | 使用应用内设置的全局地址。 |
| 优先使用订阅 | 逐项采用当前订阅 `geox-url` 中的有效地址，缺项沿用全局地址。 |
| 自定义来源 | 单独保存三个地址，点按对应的数据库即可修改。 |

切换来源时会继续使用可用的本地文件。Concord 通过 MMDB 处理 GEOIP 规则，随包保留的 GEOIP.dat 仅用于兼容旧版。缺少 GEOSITE 分类时，HMClash 会尝试更新一次域名数据库，再重新编译规则。

## 从源码构建

### 鸿蒙构建环境

以下流程在 Windows PowerShell 中构建 ARM64 HAP。请在同一个终端中依次执行，遇到错误先停止并检查输出。

| 工具 | 要求 |
| --- | --- |
| Git、Python | 安装 Git for Windows，建议使用 Python 3.10 或更高版本，确保终端可运行 `git` 和 `python`。 |
| DevEco Studio | 安装 HarmonyOS SDK 和 Native SDK（NDK）。[工程配置](ohos/build-profile.json5)声明兼容版本 `5.0.5(17)`，目标版本 `26.0.0`。 |
| Go | 使用 **1.27.3**。鸿蒙适配依赖这个版本的 ARM64 运行时代码。 |
| Rust | 通过 rustup 安装 Rust 1.100.0 和 Cargo，使用 Windows MSVC 工具链及 Visual Studio C++ 生成工具。 |
| Flutter OH | 构建脚本自动下载 `3.50.0+ohos-0.0.1-pre` 至 `.build/flutter`，无需单独安装 Flutter。 |

首次构建需要联网获取 GitHub 子模块、GitCode 上的 Flutter OH、各语言依赖、SQLite 源码和四个地理数据库。版本与校验值见 [release.json](harmony/release.json)。

### 1. 准备源码

已有包含 `harmony/build.py` 的 Git 工作区时，进入仓库根目录，直接执行第 2 步。

鸿蒙开发和发版使用默认分支 `ohos`，`main` 跟踪上游主分支。以下命令构建开发版。复现旧版本时克隆对应的 HMClash 标签，按该标签的文档构建。当前需要上游 `v0.9.7` 标签和两个子模块。

```powershell
git clone -c core.autocrlf=false --branch ohos https://github.com/suyar/HMClash.git HMClash
Set-Location HMClash
```

### 2. 配置 SDK 并校验依赖

`DEVECO_SDK_HOME` 应指向 DevEco Studio 安装目录下的 `sdk`。若未设置，按提示输入 **DevEco Studio 安装目录**，命令会自动追加 `sdk`。构建脚本会从同一安装目录加载 JBR、Node.js、ohpm 和 Hvigor。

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

两次 `Test-Path` 均应返回 `True`，Go 应输出 `go1.27.3`。随后通过 HTTPS 初始化子模块，校验上游标签、内核和 UI 组件的提交版本。

```powershell
git -c "url.https://github.com/.insteadOf=git@github.com:" submodule update --init --recursive
python harmony/release.py verify
```

看到 `Verified v0.9.7` 后继续。若本地缺少标签，先执行 `git fetch --no-tags https://github.com/concord-net/FlClash.git tag v0.9.7` 再重新校验。

### 3. 构建未签名 HAP

构建发布版请执行 `python harmony/build.py --release`。该模式使用 Flutter AOT 编译，包含 VPN 功能，关闭流量、IPC 和 Geo 专项测试。构建安全模式调试版请执行下面的命令。

```powershell
python harmony/build.py
```

脚本编译 Concord、VPN 桥接库、Rust 和 SQLite，在 `.build/app` 生成 Flutter 工程并打包。默认安全模式关闭代理监听和系统 VPN。构建结束时会校验包名、版本、图标、ARM64 动态库和数据库，并输出 HAP 路径与 SHA-256。

产物目录为 `.build/app/ohos/entry/build/default/outputs/default/`。首次构建生成 `entry-default-unsigned.hap`，真机安装需要下一步生成的 `entry-default-signed.hap`。

### 4. 配置调试签名

1. 在一台 ARM64 鸿蒙手机上开启 USB 调试，连接电脑并授权。运行 `& $hdc list targets`，确认只列出这一台设备。
2. 在 DevEco Studio 打开生成的 **`.build/app/ohos`** 工程，进入「项目结构 → 项目 → 签名配置」，登录华为账号，为 `com.follow.hmclash` 自动生成调试签名。
3. 保存配置后回到仓库根目录运行以下命令。证书和私钥保存在仓库外，源码中的 `ohos/build-profile.json5` 保持无签名状态。

```powershell
python harmony/build.py --reuse-native --signed
```

构建本地签名的发布版请执行 `python harmony/build.py --release --signed`。首次完整构建成功后，若原生代码、适配补丁、SDK 和依赖均未变化，可使用 `--reuse-native` 复用原生库。否则请去掉该参数完整重编。

### 5. 安装与真机验证

本地签名的发布版请执行 `python harmony/device.py --release`。签名调试版请执行下面的命令。

```powershell
python harmony/device.py
```

脚本会校验签名包，安装或更新 `com.follow.hmclash`，启动应用并在 7 秒后检查进程、页面导航和四次核心响应。只复查已安装版本的启动状态时，执行 `python harmony/device.py --launch-only`。

**可选的系统 VPN 测试**需要 API 22 或更高版本。先阅读[真机测试步骤](harmony/PLAN.md)，再执行 `python harmony/build.py --signed --vpn-test` 并用 `python harmony/device.py` 重新安装。手动启动 VPN 可能替换当前 VPN，改变整机路由和 DNS。测试结束后关闭 VPN，按第 4、5 步恢复安全模式。

### 6. 鸿蒙分应用代理

进入「工具 → 分应用代理」，选定黑名单或白名单，再打开「选择应用 → 鸿蒙常用应用」。可按名称、拼音或包名搜索。目录不检查手机是否已安装这些应用。逐项勾选后点右上角的对勾保存，再开启访问控制。运行中修改名单后需重启 VPN。

点「更新应用目录」可单独从[本仓库的目录分支](https://github.com/suyar/HMClash/tree/app-catalog)下载新版。页面显示当前目录版本和应用数。下载或校验失败时保留原目录，缓存损坏时回退至上一份可用目录或内置版。更新不会修改代理名单，无需重启 VPN。详见[更新和维护说明](harmony/PLAN.md#应用目录独立更新)。

在「应用分类」中缩小范围，打开「仅看已选」核对整份草稿。也可在「批量粘贴」中输入应用名称或完整包名，用逗号或换行分隔，提交后核对并保存。找不到应用时，可手动输入鸿蒙包名、导入文本文件或使用 [HDC 本机目录](harmony/PLAN.md#可选的本机应用目录)。

需要 UID 映射时，在已连接一台解锁手机的开发电脑上运行 `python harmony/apps.py --sync --bundles com.huawei.hmos.browser` 即可增量同步浏览器。用实际包名替换示例，多个包名用空格分隔。脚本会等待手机回执。过期或有冲突的 UID 不参与包名推断。详见 [HDC 同步、移除与失效处理](harmony/PLAN.md#可选的本机应用目录)。

具备授权的可选构建会增加「从系统选择应用」。每次最多选择 50 个，可分批添加。系统只返回你确认的应用信息。名称用于显示和搜索，VPN 按包名分流。

默认包不声明受限权限。华为将 `USE_FRAUD_APP_PICKER` 限定于反诈类应用，调试签名成功不能证明其他用途已获许可。请先阅读[使用限制与可选构建步骤](harmony/PLAN.md#系统应用选择器)。

## 致谢与许可

HMClash 移植自 [FlClash](https://github.com/concord-net/FlClash)，使用 [Concord](https://github.com/concord-net/concord) 核心和 [MetaCubeX 规则数据](https://github.com/MetaCubeX/meta-rules-dat)。
项目采用 [GNU GPL v3.0 许可证](LICENSE)。
