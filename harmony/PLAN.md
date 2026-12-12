# HMClash 鸿蒙移植与回归计划

目标是保留 [FlClash v0.9.5](https://github.com/concord-net/FlClash/releases/tag/v0.9.5) 的 Flutter 页面、prism_ui 组件、状态管理、数据迁移、Rust 编辑器和 Go 协议。鸿蒙实现的依据限于上游源码、[华为 Flutter 方案](https://developer.huawei.com/consumer/cn/doc/guidebook/solution-0000002784651007/)、DevEco SDK 声明和真机观测。每次升级重新执行以下清单。开发包专用标识为 `com.follow.hmclash`，禁止替换其他包或自动卸载。

## 验收顺序

| 阶段 | 交付与检查 | 放行标准 |
| --- | --- | --- |
| 0 版本和阅读 | 锁定 release、两个子模块和工具链，索引所有源文件。按文件登记手工复核结论，逐项关联入口、触发动作、状态变化、外部副作用、失败和恢复路径 | 核对所有新增、修改、删除项。未读文件和遗漏入口计入待办 |
| 1 启动 | NDK 交叉编译、Flutter 资源、签名、沙箱目录、版本、数据库、偏好和异常页 | 真机冷启动、热启动、二次启动、重启后配置保留，日志无初始化异常 |
| 2 核心 | Go 调用、异步事件、请求关联、超时、溢出文件、日志、DNS、监听和重启 | 真机使用离线样例校验配置、规则和分组，验证大响应和重复启停。安全模式不启动代理 |
| 3 VPN | 依据 [Network Kit VPN 指南](https://developer.huawei.com/consumer/en/doc/harmonyos-guides/net-vpnextension/) 和 [API](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-net-vpnextension/) 实现独立扩展进程、保护、路由、DNS、应用白名单和黑名单、通知、撤销、网络切换、进程回收 | 验证拒绝、取消、授权、失败回滚、快速切换、锁屏、断网恢复、UI 关闭后的流量和停止后的网络恢复。禁止仅凭开关显示判定成功 |
| 4 平台服务 | 文件选择和导出、扫码与相册、剪贴板、外部浏览器、深链、应用图标、SSID、动态色、字体、后台任务与更新 | 对每项验证允许、拒绝、取消、无数据、超时、恢复。权限在使用时申请。平台限制逐项登记 |
| 5 页面 | 逐项完成下表，补齐弹窗、长按、拖拽排序、搜索、手势、返回栈、键盘、空数据和失败提示 | 同一份测试数据对比上游页面。浅色、深色、横竖屏、折叠内外屏、大字号、中文与英文均有真机记录 |
| 6 发布回归 | 生产模式、升级旧库、导入导出往返、长时间运行、耗电和内存、崩溃恢复、性能、依赖与许可证 | 全量自动化和真机回归通过，已知差异逐项说明，产物、构建号、哈希和证据对应。发布独立授权 |

## 上游入口与专项用例

以 `lib/views/navigation.dart` 的 7 个入口为起点。每行都要覆盖首次使用、有数据、写入后重开、取消和失败路径。每个操作按真机实际观察打勾，源码已编译不能作为交互通过的证据。

- [ ] 仪表盘。启停、重启、接管方式、流量曲线、代理组、当前出口、内网地址、连接、内存、运行时间、服务测试、卡片增删和排序。
- [ ] 代理。分组和列表、筛选、节点详情、切换、延迟批测、取消、排序、折叠、配置切换时的选择状态。
- [ ] 请求。连接与历史、搜索、规则链、流量和详情、逐条关闭和全部关闭、请求过滤、DNS 事件、长列表与后台暂停。
- [ ] 配置。URL、二维码、文件、剪贴板、分享链接、订阅更新、预览、覆写、脚本、编辑器、校验、删除、回滚、备份与恢复。
- [ ] 资源。规则与代理提供者、地理数据库、更新进度、离线导入、校验失败、并发和过期数据。
- [ ] 日志。级别、过滤、暂停、清空、复制、导出、批量事件、超大消息与隐私保护。
- [ ] 工具。常规、主题和字体、网络与 TUN、应用访问控制、按需连接、DNS、NTP、嗅探、规则、覆写、脚本、图标、User-Agent、开发者和关于。保留上游编译开关，单独记录桌面托盘、热键和系统服务在手机上的对应能力。

## 本机重建

使用 Windows PowerShell，在仓库根目录执行。需要 Git、Python 3、gh、Go 1.27、Rust 和 DevEco Studio。将 `DEVECO_SDK_HOME` 指向 DevEco Studio 的 sdk 目录。若无 SSH，子模块可以用上游同一地址的 HTTPS 形式在本地设置。构建脚本将 Flutter OH SDK 置于 .build/flutter，使用固定的 3.50.0 预览版，仅改写 .build 内的依赖副本。切换上游版本前重新生成隔离输入，保留本地签名。

```powershell
git submodule update --init --recursive
rustup target add aarch64-unknown-linux-ohos
python harmony/release.py verify
python harmony/release.py index
python harmony/release.py compare
python harmony/test_release.py
python harmony/build.py
python harmony/test_host.py
```

通过 DevEco 打开 `.build/app/ohos`，在项目结构中给隔离包配置调试签名。签名材料不得写入源码目录。原生代码、SDK、依赖与覆盖层都未改变时可复用已构建的 Go、N-API、Rust 和 SQLite 库。完整索引在 `.build/inventory.json`，平台和交互候选行在 `.build/candidates.csv`，重新索引会覆盖两份文件。人工结论单独登记。

```powershell
python harmony/build.py --signed --reuse-native --ipc-test
python harmony/device.py --require-ipc
```

默认 SAFE_MODE 跳过代理监听与网络接管，应用仍会执行上游网络探测和更新检查。调试启动检查四条并发 Core 响应。`--ipc-test` 额外在应用沙箱启动单进程 Unix 套接字，检查八条独立请求。首次启动需用户自行阅读并处理声明。锁屏时先由机主解锁，再执行 `python harmony/device.py --launch-only`。重启验收需确认 PID 已切换，热启动不重复计算冷启动结果。

## 真机专项构建

以下构建均使用隔离包，只在专用真机执行。切换时先关闭上个版本的代理。回环与 VPN 两种参数互斥。完成后关闭 VPN、自动运行和诊断探针，保留不带流量探针的调试包。未授权联网测试时使用默认安全包。

1. 本地回环。先在默认包创建 `HM-Offline-Test` 自定义配置。添加 `HM-Offline` 策略组，放入 DIRECT 和 REJECT 并选择 DIRECT。保持本地端口 7890、局域网代理和外部控制器关闭、无认证、自动运行关闭、VPN 偏好关闭。使用 `python harmony/build.py --signed --loopback-test` 再运行 `python harmony/device.py`。手动启停两轮，核对进程日志 `HTTP loopback passed, SOCKS5 negotiated` 和 `hdc shell "netstat -lnt | grep 7890 | grep LISTEN"`。该构建会在每次启动时验证 HTTP 回环回应与 SOCKS5 无认证握手，不能用于带认证的生产配置。
2. 整机 VPN。使用 `python harmony/build.py --signed --vpn-test`。当前实验实现需要 API 22 及以上的进程保护能力，仅在允许短暂改变整机网络的设备上启用。先做授权拒绝和端口回滚，再由设备使用者完成系统授权。确认扩展进程号独立、路由和 DNS 生效、关闭 UI 不断流、重开能重连、用户撤销后恢复原网络。启停前后分别跑直连和拒绝规则，对照连接详情与网络实测。覆盖 IPv4、IPv6、分应用策略、网络切换和后台。不能由回环测试结论推断 VPN 成功。
3. 失败定位。用当前调试包的进程过滤 `hilog`，避免导出完整系统日志。保留异常类型、相对源文件和偏移。签名配置、设备标识、真实订阅、地址与流量数据不得进入仓库。
4. 后台与锁屏。运行 `python harmony/test_host.py test/plugins/harmony_test.dart test/plugins/service_test.dart test/core/lib_test.dart test/providers/action_test.dart`。在真机启动 VPN，确认扩展、控制连接和混合端口可用，记录仪表盘运行时长。返回桌面后熄屏至少两分钟，解锁并打开应用。核对原扩展仍在、控制连接可用、计时包含锁屏时段、流量统计恢复。验证手动停止后扩展和监听均消失，切回前台不会重启。区分自然锁屏与仅断开控制连接的故障注入，测试后安装无探针版本并恢复原 VPN 开关。

当前版本的真机证据与未通过项见 [验证记录](VALIDATION.md)。

## 发布构建

保留上游标签 `v<版本>`，使用 `hmclash/v<版本>` 标记包含鸿蒙改动的提交。应用版本与上游一致。用 `python harmony/build.py --release` 生成 ARM64 AOT 产物。Flutter 可能将工程路径写入程序，公开构建使用不含个人信息的独立工作目录。检查包名、构建号、动态库、四库哈希、调试标志和本地路径。使用 `python harmony/build.py --release --signed` 和 `python harmony/device.py --release` 验证本地签名版本。仅分发经过核对的未签名 HAP 和校验值，勿上传含设备标识的本地调试签名。

### 数据库来源与分类校验

在工具的资源页切换数据库来源。跟随 FlClash 使用全局地址，优先使用订阅只覆盖 URL 订阅明确提供的 HTTP 或 HTTPS 项，自定义来源单独保存四项地址。订阅地址不写入全局偏好。切换策略只改变下载来源，本地分类可用时不会强制下载。手动更新、定时更新和配置应用时的自动修复都应使用当前策略。导入时的 YAML 语法检查不会下载数据库。

升级时复查两个数据加载器的缺分类报错、配置解析时临时生效的 URL、热更新和配置合并。运行 `python harmony/test_host.py test/plugins/harmony_geo_policy_test.dart test/plugins/harmony_geo_test.dart test/views/resources_view_test.dart`。在 core 目录运行 `go test -count=1 -run TestHarmonyGeo .`。下载失败、缺少目标分类或完整配置复验失败时，保留旧库并报告错误。每次应用每种 DAT 最多下载一次。

关闭隔离包代理后，运行 `python harmony/build.py --signed --geo-test` 和 `python harmony/device.py --geo-test`。专用入口只使用沙箱临时目录、合成 DAT 与本机回环服务器，检查订阅缺项回退、两库连续更新、缓存命中和重试上限。无论结果如何，重新构建并安装常规调试包，核实普通入口、原设置和四库哈希。不要把专项测试入口当作交付包。

### 真实路由回归

仅用于获准测试的隔离设备。使用 `python harmony/build.py --signed --vpn-test --ipc-test --traffic-test` 和 `python harmony/device.py --require-ipc`。此构建每次手动启动监听都会分别通过系统和本地代理请求华为开发者网站。先确认规则模式，长按测试配置进入编辑，在规则的快速编辑中写入 `DOMAIN,developer.huawei.com,HM-Offline`。其他流量保持直连。分两轮选 DIRECT 和 REJECT，每轮检查隧道有双向报文再停止。下列命令在每轮停止后立即执行，将第二轮的 DIRECT 改为 REJECT。

```powershell
$policy = 'DIRECT'
$log = ".build/https-$policy.log"
hdc shell 'hilog -x | grep HMClash: | grep -E "HTTPS probe|VPN extension|Probe route |VPN Core ready|Socket bind failed"' | Set-Content -Encoding utf8 $log
python harmony/traffic.py $policy $log
hdc shell 'pidof com.follow.hmclash:vpn'
hdc shell 'ifconfig | grep -E "^multitun|^vpn"'
hdc shell 'netstat -lnt | grep 7890 | grep LISTEN'
hdc shell 'ping -c 1 -W 1 developer.huawei.com'
```

检查本轮日志时间。脚本要求不同进程、扩展完整启停、两个方向一致的策略记录和两条匹配的 HTTPS 结果。比对启动前的接口和监听基线，确认进程消失、接口和端口已释放，恢复 DIRECT 选择并关闭 VPN 偏好。最终构建移除 `--traffic-test` 和 `--ipc-test`。

## 版本滚动

鸿蒙包名为 `com.follow.hmclash`，应用名称为 HMClash。保留 AppScope 的双层猫咪图标，构建时将原图同步到 Flutter 关于页。核对应用、桌面入口、启动图、各语言标签、链接通道和签名描述文件。鸿蒙文案在构建目录内替换应用名，保留“跟随 FlClash”、订阅兼容标识与既有证书名。

应用资源页和核心使用下列默认更新地址。切换订阅不会替换全局资源地址。

| 资源 | 沙箱文件 | 默认更新地址 |
| --- | --- | --- |
| GEOIP | GEOIP.dat | https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.dat |
| GEOSITE | GEOSITE.dat | https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geosite.dat |
| MMDB | GEOIP.metadb | https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.metadb |
| ASN | ASN.mmdb | https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/GeoLite2-ASN.mmdb |

更新内置文件时，核对 MetaCubeX 的 latest 发布文件 SHA-256 和 release 分支同名文件的 Git 对象，更新 `harmony/release.json` 中的 geo 提交和四个哈希。构建缓存与 HAP 内容均须通过校验。升级只替换与原装库大小和哈希完全一致的数据库。曾安装精简版测试包并沿用该版默认源的设备会一次性迁回完整 GEOIP。其他设备保留自选地址。若上游更新原装文件，复核旧库识别条件并将迁移样本与新库分开测试。运行 `python harmony/test_host.py test/plugins/harmony_geo_test.dart test/models/config_test.dart`。同时核对真机运行配置与四个沙箱文件，验证当前配置引用的分类存在。

## 合并上游正式版

`ohos` 是默认分支，长期维护鸿蒙适配。此后的鸿蒙版本都从 `ohos` 发版。`main` 仅跟踪 FlClash 上游主分支。

1. 确认工作区干净，切换到 `ohos` 并执行 `git pull --ff-only origin ohos`。运行 `python harmony/release.py compare`。它只抓取正式版到独立引用，输出 .build/upstream.diffstat。若原标签指向变化，停止自动升级并核对来源。
2. 从 FlClash 官方仓库获取正式标签 `v<版本>`，核对其提交与比较结果一致。在 `ohos` 执行 `git merge --no-ff v<版本>`，解决冲突并保留鸿蒙适配。核对 Flutter 约束、Go 协议和子模块、Rust ABI、数据库迁移、语言资源、平台分支与入口变化。按新版本重建覆盖清单。
3. 用新版本更新 release.json、应用版本与构建号。运行所有阶段，保留新旧版本对比、设备环境和失败记录。工作流技能为 `$harmony-release`。
4. 每次执行 index 都会从 `harmony/reviews.json` 和上游文件哈希重建 `.build/review.csv`。只在读完源文件后登记哈希、行为和待测边界。pending 是未登记文件，含二进制资源。changed 和 removed 分别表示内容改变和原路径消失。reviewed 仅表示源文件复核，单独执行交互验证。
5. 发布前执行 `python harmony/release.py verify` 和 `git merge-base --is-ancestor v<版本> ohos`。从通过验证的同一个 `ohos` 提交构建并打标签。首版用 `hmclash/v<版本>`，同版本修订用 `hmclash/v<版本>+<修订号>`，保留已有标签。
