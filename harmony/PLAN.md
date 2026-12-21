# HMClash 鸿蒙移植与回归计划

目标是保留 [FlClash v0.9.7](https://github.com/concord-net/FlClash/releases/tag/v0.9.7) 的 Flutter 页面、prism_ui 组件、状态管理、数据迁移、Rust 编辑器和 Concord 协议。鸿蒙实现的依据限于上游源码、[华为 Flutter 方案](https://developer.huawei.com/consumer/cn/doc/guidebook/solution-0000002784651007/)、DevEco SDK 声明和真机观测。每次升级重新执行以下清单。开发包专用标识为 `com.follow.hmclash`，禁止替换其他包或自动卸载。

单核心架构的试验记录和迁移条件见[鸿蒙单核心托管可行性](CORE_HOST.md)。涉及扩展生命周期的变更需分别核验核心就绪、代理监听、VPN 隧道和 UI 会话。

## 验收顺序

| 阶段 | 交付与检查 | 放行标准 |
| --- | --- | --- |
| 0 版本和阅读 | 锁定 release、两个子模块和工具链，索引所有源文件。按文件登记手工复核结论，逐项关联入口、触发动作、状态变化、外部副作用、失败和恢复路径 | 核对所有新增、修改、删除项。未读文件和遗漏入口计入待办 |
| 1 启动 | NDK 交叉编译、Flutter 资源、签名、沙箱目录、版本、数据库、偏好和异常页 | 真机冷启动、热启动、二次启动、重启后配置保留，日志无初始化异常 |
| 2 核心 | Concord JSON-RPC 调用、异步事件、请求关联、超时、溢出文件、日志、DNS、监听和重启 | 真机使用离线样例校验配置、规则和分组，验证大响应和重复启停。安全模式不启动代理 |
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

### 移动端布局和连续切页

1. 保留现有仪表盘卡片顺序。在常规签名 Release 打开手机竖屏仪表盘，记录 VPN、语言、主题和文字缩放。仅在已获准的情况下临时切换应用内偏好，结束时恢复。
2. 保持应用在前台，运行 `python harmony/navigation.py --rounds 3`。按界面语言定位底部按钮，逐次核对选中状态，检查应用和 VPN 进程是否变化，记录每轮结束时界面进程的 PSS。脚本不控制 VPN，操作期间不要同时触摸设备。未显示代理入口时按实际可见入口检查。
3. 从工具进入请求页，搜索框唤起键盘后，第一次系统返回应收起键盘，第二次应回到工具页。从工具打开资源、分应用代理和选择应用，核对无数据状态及逐级返回。
4. 检查自动、深色、浅色，英文和中文，跟随系统与 140% 字号。窄屏检查状态卡标题和标记，核对缩放后分应用列表搜索与选择。使用 `python harmony/test_host.py test/views/dashboard test/views/harmony_test.dart test/models/config_test.dart test/lint` 补测宽高变化和大目录。模拟窗口结果与物理折叠屏、横屏结果分别登记。

## 本机重建

使用 Windows PowerShell，在仓库根目录执行。需要 Git、Python 3、gh、Go 1.27.3、Rust 1.100.0 和 DevEco Studio。将 `DEVECO_SDK_HOME` 指向 DevEco Studio 的 sdk 目录。若无 SSH，子模块可以用上游同一地址的 HTTPS 形式在本地设置。构建脚本将 Flutter OH SDK 置于 .build/flutter，使用固定的 3.50.0 预览版，仅改写 .build 内的依赖副本。切换上游版本前重新生成隔离输入，保留本地签名。

```powershell
git submodule update --init --recursive
rustup toolchain install 1.100.0
rustup target add --toolchain 1.100.0 aarch64-unknown-linux-ohos
python harmony/release.py verify
python harmony/release.py index
python harmony/release.py compare
python harmony/test_release.py
python harmony/test_process.py
python harmony/build.py
python harmony/test_host.py
```

通过 DevEco 打开 `.build/app/ohos`，在项目结构中给隔离包配置调试签名。签名材料不得写入源码目录。原生代码、SDK、依赖与覆盖层都未改变时可复用已构建的 Go、N-API、Rust 和 SQLite 库。完整索引在 `.build/inventory.json`，平台和交互候选行在 `.build/candidates.csv`，重新索引会覆盖两份文件。人工结论单独登记。

```powershell
python harmony/build.py --signed --reuse-native --ipc-test
python harmony/device.py --require-ipc
```

默认 DEVELOPER 跳过代理监听与网络接管，应用仍会执行上游网络探测和更新检查。调试启动检查四条并发 Core 响应。`--ipc-test` 额外在应用沙箱启动单进程 Unix 套接字，检查八条独立请求。首次启动需用户自行阅读并处理声明。锁屏时先由机主解锁，再执行 `python harmony/device.py --launch-only`。重启验收需确认 PID 已切换，热启动不重复计算冷启动结果。

## 真机专项构建

以下构建均使用隔离包，只在专用真机执行。切换时先关闭上个版本的代理。回环与 VPN 两种参数互斥。完成后关闭 VPN、自动运行和诊断探针，保留不带流量探针的调试包。未授权联网测试时使用默认安全包。

1. 本地回环。先在默认包创建 `HM-Offline-Test` 自定义配置。添加 `HM-Offline` 策略组，放入 DIRECT 和 REJECT 并选择 DIRECT。保持本地端口 7890、局域网代理和外部控制器关闭、无认证、自动运行关闭、VPN 偏好关闭。使用 `python harmony/build.py --signed --loopback-test` 再运行 `python harmony/device.py`。手动启停两轮，核对进程日志 `HTTP loopback passed, SOCKS5 negotiated` 和 `hdc shell "netstat -lnt | grep 7890 | grep LISTEN"`。该构建会在每次启动时验证 HTTP 回环回应与 SOCKS5 无认证握手，不能用于带认证的生产配置。
2. 整机 VPN。使用 `python harmony/build.py --signed --vpn-test`。当前实验实现需要 API 22 及以上的进程保护能力，仅在允许短暂改变整机网络的设备上启用。先做授权拒绝和端口回滚，再由设备使用者完成系统授权。确认扩展进程号独立、路由和 DNS 生效、关闭 UI 不断流、重开能重连、用户撤销后恢复原网络。启停前后分别跑直连和拒绝规则，对照连接详情与网络实测。覆盖 IPv4、IPv6、分应用策略、网络切换和后台。不能由回环测试结论推断 VPN 成功。
3. 失败定位。用当前调试包的进程过滤 `hilog`，避免导出完整系统日志。保留异常类型、相对源文件和偏移。签名配置、设备标识、真实订阅、地址与流量数据不得进入仓库。
4. 后台与锁屏。运行 `python harmony/test_host.py test/plugins/harmony_test.dart test/plugins/service_test.dart test/core/lib_test.dart test/providers/action_test.dart`。在真机启动 VPN，确认扩展、控制连接和混合端口可用，记录仪表盘运行时长。返回桌面后熄屏至少两分钟，解锁并打开应用。核对原扩展仍在、控制连接可用、计时包含锁屏时段、流量统计恢复。手动停止后隧道和代理监听应消失，切回前台不应重启。扩展仍可提供核心服务。区分自然锁屏与仅断开控制连接的故障注入，测试后安装无探针版本并恢复原 VPN 开关。

当前版本的真机证据与未通过项见 [验证记录](VALIDATION.md)。

### 通知与桌面快捷操作

1. 运行 `python harmony/test_release.py` 和 `python harmony/test_host.py test/plugins/harmony_controls_test.dart test/manager/tile_manager_test.dart test/views/general_config_test.dart test/l10n`。核对上游 QuickActionActivity、通知停止按钮设置、当前包名和三个桌面操作的图标、文案及指令。
2. 首次启动不得主动弹出通知授权。通过“工具 → 常规 → 通知栏显示实时网速”申请系统授权。分别验证拒绝、允许、从系统设置撤销和重新开启。切换“通知栏显示停止按钮”，核对运行通知、上下行速度、按钮可见性。回桌面至少一分钟再下拉通知。点击通知展开并停止，核对系统接口、扩展、应用计时和通知均已清理。后台冻结、异常退出后通知可能过期，需与实际 VPN 状态分开观察。
3. 从桌面长按应用图标，覆盖冷启动、热启动、重复启动、停止和双向切换。对比 [系统启动原因](https://developer.huawei.com/consumer/en/doc/harmonyos-references/js-apis-app-ability-abilityconstant/) 与 [Want 中系统填充的调用方](https://developer.huawei.com/consumer/en/doc/harmonyos-references/js-apis-app-ability-want/)。普通外部启动附带同名参数不得触发启停。版本升级时单独核对控制中心是否开放第三方开关接口，不用桌面操作代替该项验收。

### 后台、故障恢复与按需连接

使用 [Ability Kit 故障恢复](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/apprecovery-guidelines/) 和 VPN 扩展各自的生命周期。回到桌面、锁屏、从最近任务划掉应用、系统回收和崩溃要分开测。仅在系统确认上次运行期故障或资源回收、原 VPN 活跃且配置一致时，才在下次启动尝试恢复一次。启动阶段的异常走 BootGuard，不能用运行期间的崩溃替代。手动停止、升级、无有效时间戳的退出不得触发故障恢复。测试前记录“自动运行”，以免将用户主动开启的自动运行当作故障恢复成功。

真机先记录原有排除列表和 Wi-Fi、VPN 状态。在“工具 → 常规 → 按需运行”选择“排除当前 Wi-Fi”，确认挂起、接口消失和代理停止。回到桌面后短时关闭并重新打开 Wi-Fi，检查接口重建、再次释放。挂起时手动停止，再移除测试项，确认不会启动。还原原始状态，全程不在验证记录中保存网络名称。

### 系统代理、证书、IPv6 和 DNS

配置启用 `dns.listen` 时，先记录 TCP 和 UDP 套接字。首次从本地迁移时，主进程应释放两者再由扩展接管。按[托管流程](CORE_HOST.md)连续启停两轮，同一扩展、同一配置下两个 DNS 套接字应保持不变，仪表盘没有地址占用故障。分别用 TCP 和 UDP 向配置的监听端口查询测试域名，验证事务 ID、问题和应答。不要把隧道 DNS 劫持测试作为监听端口测试的替代。

从「工具 → 高级配置 → 网络」进入。系统代理行通过 [Network Kit](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/js-apis-net-connection/) 查询默认 HTTP 代理，界面仅显示是否配置和 HMClash 自己的混合端口。使用 [WLAN 设置](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-settings/) 进入网络管理。普通应用无权写入企业全局代理，应用级代理不能代替全局代理。不要给 HMClash 自身设置回指混合端口的 HTTP 代理。手动配置 WLAN 时先确认本地监听可用，停用 HMClash 前移除手动配置。

CA 证书管理调用 [Device Certificate Kit](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-references/js-apis-certmanagerdialog/) 的系统 CA 页面。只验证系统页面打开与返回，不采集证书列表或改变信任。Concord 的 MITM 需要独立验证证书信任和流量处理。

真机先记录 IPv6、DNS 劫持、VPN 和 WLAN 开关。按 IPv4、双栈、双栈并开启 DNS 劫持的顺序重启，逐次核对旧接口释放、新接口建立和实际请求。带 ID 的多 VPN 接口限 IPv4，双栈须使用不带 ID 的连接。IPv6 直连路由网关地址保持空字符串，见[华为开发者说明](https://developer.huawei.com/consumer/cn/forum/topic/0201192388844827553)。分流时补回被排除的虚拟 DNS 主机路由，核对 API 22 的 1024 条和 API 23 起的 10000 条上限。

分别向 IPv4、IPv6 隧道 DNS 和文档保留地址的 UDP 53 端口发起同一域名查询。检查事务 ID、问题、应答标志、返回码和回答数量，虚拟 DNS 在两种开关状态下均应答，对照地址仅在开启劫持时应答。再用绑定虚拟 IPv6 源地址的套接字重复两个 IPv6 用例。不能只用调试命令的 ping 结果判定普通应用已走隧道。测试结束恢复原选项及运行状态。只记录响应类型，不记录物理 DNS、订阅、解析地址或证书内容。

### 分应用代理和 VPN 重启

从工具及网络设置进入分应用代理。系统白名单和黑名单按包名传给 VPN 扩展，两种模式分别保存。API 22 每份名单最多 64 项，API 23 起最多 256 项。候选列表可导入 UTF-8 文本，每行一个包名，文件上限 512 KB。勾选并保存后再开启访问控制。运行中修改名单需要重启 VPN。

API 23 起使用 Network Kit 查询连接所属 UID，优先采用 Bundle Manager 返回的包名。普通应用无法通过运行时弹窗申请完整应用清单或特权包名查询。系统只提供 UID 时，可使用本机目录补全新连接的 `PROCESS-NAME` 匹配。若目录中一个 UID 对应多个包名，内核保留 UID，不推测包名。部分目录看不到未收录的共享 UID 应用，卸载或重装后也可能发生 UID 复用。请及时删除或更新目录。

#### 系统应用选择器

默认 HAP 不请求受限权限。系统入口使用华为 [Device Security Kit 的 selectFraudApp](https://developer.huawei.com/consumer/cn/doc/harmonyOS-references/devicesecurity-antifraudpicker-api/)，要求 API 19 及以上、设备支持 `SystemCapability.Security.Antifraud`，且应用实际获授 `ohos.permission.USE_FRAUD_APP_PICKER`。系统 VPN 仍要求 API 22 及以上。

华为[受限权限清单](https://developer.huawei.com/consumer/cn/doc/HarmonyOS-Guides/restricted-permissions/)将这一能力限定于反诈类应用。调试 Profile 在个别设备上可用，不能据此推断已获准用于 VPN 分流或分发。该权限由系统授予，无法通过应用内弹窗补齐。不要声明 `GET_INSTALLED_BUNDLE_LIST`，普通调试签名未获得它，测试包安装报错 `9568289`。

仅在具备相应授权时使用下列可选构建流程。

1. 按 README 完成首次构建，再运行 `python harmony/stage.py --app-picker`。只有生成工程的清单会加入受限权限。
2. 用 DevEco Studio 打开 `.build/app/ohos`，为当前包名配置包含该 ACL 的 Profile。旧 Profile 可能未包含新增权限。保留原有签名材料，不要提交签名文件。
3. 执行 `python harmony/build.py --signed --app-picker` 构建安全模式调试包。需测试 VPN 时加 `--vpn-test`。安装命令为 `python harmony/device.py --app-picker`。如果选择本地 AOT 模式，在构建和安装命令中同时加 `--release`，省略 `--vpn-test`。AOT 模式不改变权限要求。安装会更新同包名的应用，可能中断运行中的 VPN。
4. 构建脚本核对 HAP 清单，并用 SDK 签名工具检查带此权限的签名包。若提示缺少 ACL，请勿安装该产物。省略 `--app-picker` 重新构建和安装即可使用普通包，HDC、文本导入和手填包名仍可用。

在「工具 → 分应用代理」选定模式，进入「选择应用 → 从系统选择应用」。每次可选 1 至 50 个，确认后追加到本页草稿并按包名去重。可多次选择，超过当前模式上限时整批不加入。系统取消会保留已有草稿。点右上角对勾保存，直接返回放弃本页名单变更。然后开启访问控制，按提示重启已运行的 VPN。

系统入口不会自动枚举安装列表。选择结果仅取包名和显示名称，名称保存在应用私有目录，用于列表显示和搜索。编辑保存时清理已从两份名单移除的名称。系统选择不提供 UID 或原始图标，不建立 `PROCESS-NAME` 映射。导入 HDC 目录后优先显示目录名称和自定义图标，删除目录不会清空已保存的分流名单。无系统入口或打开失败时，可直接使用下方的导入方式。

#### 鸿蒙常用应用

普通包和授权包都可在「选择应用 → 鸿蒙常用应用」按中英文名称、拼音、常用缩写或包名搜索。目录默认收起，展开时仅显示常用候选，逐项勾选，不提供全选。再次点击标题可回到原列表。系统选择、本机目录和常用候选共用一份草稿，按大小写精确匹配包名去重。点对勾保存，直接返回放弃变更。

「应用分类」可在 9 个分类和全部应用之间切换。「仅看已选」跨分类显示草稿并保留搜索条件。取消勾选后该项立即移出筛选结果，关闭筛选可回到之前的分类。若要核对整份名单，请清空搜索框。

收起常用目录后点「批量粘贴」，在输入框中粘贴应用名称、别名或完整包名。条目可用换行、制表符、逗号、顿号或分号分隔。名称须唯一匹配内置目录、HDC 目录或已有系统选择记录。完整包名区分大小写，可用于添加目录外的应用。若名称无法匹配、存在重名或去重后超出当前名单上限，整批暂不加入。修正后重新提交，再核对草稿并保存。应用不会在打开页面时主动读取剪贴板。

系统选择和 HDC 目录仅反映选择或采集时的安装情况。历史记录、连接记录、内置目录、文件、粘贴与手动保存的包名均不保证应用当前仍在手机上。重新安装应用后，请重新选择或刷新 HDC 目录。

[内置目录](../assets/data/harmony_apps.json) 的包名依据华为[三方应用](https://developer.huawei.com/consumer/cn/doc/content/icons_designguide_scope_thirdicons-0000002771946006)和[系统应用](https://developer.huawei.com/consumer/cn/doc/content/icons_designguide_scope_sysicons-0000002801345791/)对照表维护。更新时核对鸿蒙包名并保留原始大小写。常用名称用于搜索和显示，优先采用 HDC 目录和系统选择返回的名称。目录不枚举本机应用、不验证安装状态，也不提供 UID 映射。

#### 应用目录独立更新

打开页面只读取本地数据。点击「更新应用目录」后才通过 HTTPS 获取 [app-catalog 分支的 catalog.json](https://github.com/suyar/HMClash/blob/app-catalog/catalog.json)。先访问 GitHub 原始文件服务，连接失败时尝试 GitHub API。请求不携带本机目录、代理名单或订阅。更新只替换常用候选，保留搜索、分类和勾选草稿，无需更新 HAP 或重启 VPN。

目录版本与应用版本分别维护。内置 v1 包含 70 个候选。客户端检查格式版本、递增版本号、SHA-256、包名、分类、字段和重复项。相同版本与校验值不重复写入，拒绝降级和同版本内容变更。只在所有检查通过后原子写入较旧的缓存槽。重开页面时读取两份缓存中版本最高的有效副本，均不可用时使用内置目录。SHA-256 用于检测内容损坏，来源信任依赖 HTTPS 和仓库写权限。

维护者从目录分支取最新文件，在本地编辑副本的 `apps` 数组，使用 `python harmony/app_catalog.py .build/edited.json .build/catalog.json --version 3` 生成下一版。示例适用于从 v2 升级。版本号必须大于已发布版本，回滚内容也需使用新的版本号。来源字段限于 `bundle`、`zh`、`en`、`aliases` 和 `category`，上限 1000 项、384 KiB。校验值覆盖按原字段顺序紧凑编码的 UTF-8 JSON 数组 `[schema,version,apps]`。复核差异，仅向 `app-catalog` 分支提交生成的 `catalog.json`，不要合并到 `ohos`。不要从手机导出的目录生成公开数据。

真机回归可使用 `python harmony/build.py --signed --catalog-test` 和 `python harmony/device.py --catalog-test`，保留选择器授权时两条命令均加 `--app-picker`。测试包在临时目录模拟损坏和降级，结束后重新构建并安装无探针 Release，在实际页面核对线上版本和离线重开。

#### 可选的本机应用目录

使用已配置 `DEVECO_SDK_HOME` 的开发电脑，通过 HDC 连接一台已解锁且已授权调试的手机。运行命令前确认目标设备正确。`--sync` 会打开 HMClash 并直接更新本机目录，无需在手机上再次确认。仅允许受信任的电脑调试。脚本在手机上使用 `bm` 读取应用信息，通过 `aa` 投递，回执只包含本次任务标识、状态及条数。目录和图标保存在应用私有空间，不写入公开目录或配置备份。

| 目的 | 命令 | 行为 |
| --- | --- | --- |
| 增量同步 | `python harmony/apps.py --sync --bundles com.example.one com.example.two` | 替换示例包名。仅新增或刷新指定项，保留其他记录及其核验时间。 |
| 移除记录 | `python harmony/apps.py --sync --remove com.example.one` | 删除指定映射和图标，不卸载应用，不改 VPN 代理名单。 |
| 全量同步 | `python harmony/apps.py --sync --all` | 明确需要完整目录时使用。读取当前用户的应用列表，以完整快照替换旧目录，移除未收录项。 |
| 手动确认 | `python harmony/apps.py --bundles com.example.one` | 保留旧流程。三分钟内进入「工具 → 分应用代理 → 选择应用 → 通过文件导入」确认替换。 |

单次传输上限为 94,500 字节，超过时分批使用增量同步。收不到回执时先查看手机上的目录状态，避免误判为同步成功。若指定包名查不到，核对是否卸载或拼写有误，再决定是否用 `--remove`。手动导入时若弹出文件选择器，说明没有待接收的 HDC 目录。普通 UTF-8 文件只添加包名候选。

每条 UID 从采集时起有效 7 天，旧版手动导入的记录从确认时起计算。没有核验时间、时间异常、到期或 UID 冲突时，内核停止使用该映射。删除某个冲突项后仍需重新同步保留项。系统直接返回的包名优先。局部同步无法发现范围外的 UID 复用，应用卸载或重新安装后应及时移除或重新同步。脚本会刷新 UID 和安装时间，重装或 UID 变化时丢弃原自定义图标。

可按名称、包名或有效 UID 搜索，轻点第三方应用的首字图标设置或重置本地图标。图片最多 512 KB，长宽均不超过 4096 像素。目录和缩略图共用 2 MiB。同步后尝试让正在运行的 VPN 为新连接重新加载映射，若提示重启则手动重启。验证进程规则时只用授权应用发起新连接，完成后还原设置。不要把设备 UID、应用清单或访问目标写进测试记录。

运行 `python harmony/test_process.py` 验证应用目录、UID 映射、物理网络 DNS 过滤与合成路由日志解析。真机另用测试应用核验系统可见性、名单和连接归属。

使用同一测试应用，在默认模式、黑名单和恢复后的默认模式分别触发新请求。对照 VPN 进程的连接归属和实际请求结果。停止后确认旧接口已释放，重复启停时核对扩展、网卡、计时和网络恢复。恢复原名单、模式、进程查找偏好和连接状态。

## 发布构建

保留上游标签 `v<版本>`，使用 `hmclash/v<版本>` 标记包含鸿蒙改动的提交。应用版本与上游一致。用 `python harmony/build.py --release` 生成 ARM64 AOT 产物。Flutter 可能将工程路径写入程序，公开构建使用不含个人信息的独立工作目录。检查包名、构建号、动态库、四库哈希、调试标志和本地路径。使用 `python harmony/build.py --release --signed` 和 `python harmony/device.py --release` 验证本地签名版本。仅分发经过核对的未签名 HAP 和校验值，勿上传含设备标识的本地调试签名。

### 数据库来源与分类校验

在工具的资源页切换数据库来源。跟随 FlClash 使用全局地址，优先使用订阅只覆盖 URL 订阅明确提供的 HTTP 或 HTTPS 项，自定义来源单独保存四项地址。订阅地址不写入全局偏好。切换策略只改变下载来源，本地分类可用时不会强制下载。手动更新、定时更新和配置应用时的自动修复都应使用当前策略。导入时的 YAML 语法检查不会下载数据库。

运行 `python harmony/test_host.py test/plugins/harmony_geo_policy_test.dart test/plugins/harmony_geo_test.dart test/views/resources_view_test.dart`。旧库迁移测试从本地 `v0.9.5` 标签提取原装数据库。Concord 会填充缺省地址，订阅来源必须单独从原文件提取。检查 MMDB、GEOSITE 与 ASN 的有效地址，确认配置编译缺失 GEOSITE 分类时仅刷新一次并重新校验。

记录 VPN 初始状态，关闭代理后运行 `python harmony/build.py --signed --geo-test` 和 `python harmony/device.py --geo-test`。专项入口使用独立临时目录、合成 DAT 和本机回环服务器，按顺序检查以下行为。

1. 解析扫码结果中的 `clash://install-config` 链接，检查首次导入、订阅流量信息、gzip 更新，以及校验失败时保留原文件并删除临时文件。
2. 订阅缺项回退、GEOSITE 缺分类更新、缓存命中和重试上限。
3. 把 SQLite 快照打包成 ZIP，经本机回环 WebDAV 上传和下载，检查不完整的 HTTP 206 响应不会覆盖已有备份。恢复配置与规则，检查导入副本清理，拒绝截断的归档和更高版本的数据库。升级上游后另用上一版生成的合成备份验证正向迁移。

验证鸿蒙系统选择器时，两条命令都用 `--document-test` 代替 `--geo-test`。第一次取消保存，第二次将自动命名的 `HMClash-check-xxxxxxxx.zip` 保存到本机下载目录。第一次取消打开，第二次只选择刚才的 ZIP。确认原始字节一致、恢复成功且临时副本已清理后，删除本次生成的下载文件。不要选择个人备份或云盘。

无论结果如何，重新构建并安装常规签名 Release，核实普通入口、原设置和四库哈希，按测试前约定恢复 VPN 状态。不要把专项测试入口当作交付包。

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

检查本轮日志时间。脚本要求不同进程、网卡完整启停、两个方向一致的策略记录和两条匹配的 HTTPS 结果。比对启动前的接口和监听基线，确认网卡和混合端口已释放，恢复 DIRECT 选择并关闭 VPN 偏好。最终构建移除 `--traffic-test` 和 `--ipc-test`。

## 版本滚动

鸿蒙包名为 `com.follow.hmclash`，应用名称为 HMClash。保留 AppScope 的双层猫咪图标，构建时将原图同步到 Flutter 关于页。核对应用、桌面入口、启动图、各语言标签、链接通道和签名描述文件。鸿蒙文案在构建目录内替换应用名，保留“跟随 FlClash”、订阅兼容标识与既有证书名。

应用资源页和核心使用下列默认更新地址。切换订阅不会替换全局资源地址。

| 资源 | 沙箱文件 | 默认更新地址 |
| --- | --- | --- |
| GEOIP | GEOIP.dat | https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.dat |
| GEOSITE | GEOSITE.dat | https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geosite.dat |
| MMDB | GEOIP.metadb | https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/geoip.metadb |
| ASN | ASN.mmdb | https://github.com/MetaCubeX/meta-rules-dat/releases/download/latest/GeoLite2-ASN.mmdb |

更新内置文件时，核对 MetaCubeX 的 latest 发布文件 SHA-256 和 release 分支同名文件的 Git 对象，更新 `harmony/release.json` 中的 geo 提交和四个哈希。构建缓存与 HAP 内容均须通过校验。升级只替换与原装库大小和哈希完全一致的数据库。GEOIP.dat 仅作旧版兼容，Concord 使用 MMDB 查询 GEOIP。若上游更新原装文件，复核旧库识别条件并将迁移样本与新库分开测试。运行 `python harmony/test_host.py test/plugins/harmony_geo_test.dart test/models/config_test.dart`。同时核对真机运行配置与四个沙箱文件，验证当前配置引用的分类存在。

## 合并上游正式版

按[上游合并与发布流程](RELEASE.md)核对基线、合并正式标签并回归。以[鸿蒙适配与限制](COMPATIBILITY.md)确定本次受影响的能力，逐项在[验证记录](VALIDATION.md)中标明结果。
