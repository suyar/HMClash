# 鸿蒙 Concord 核心托管

## 要对齐的安卓行为

上游 FlClash `v0.9.7` 的 [ServiceController](../android/app/src/main/kotlin/com/follow/clash/ServiceController.kt) 根据模式绑定 VPN 或普通代理服务。[Core](../android/core/src/main/java/com/follow/clash/core/Core.kt) 持有客户端，[VpnService](../android/service/src/main/java/com/follow/clash/service/VpnService.kt) 将虚拟网卡交给它。配置生效、代理监听和隧道启停是不同操作。Concord 的 `dns.listen` 随配置生效，在同一核心内执行 `engine.stop` 仍可保留 DNS。

已授权设备优先由 [VPN 扩展](../ohos/entry/src/main/ets/vpn/HarmonyVpn.ets) 托管 Concord。主进程通过 [HarmonyLibrary](../lib/plugins/harmony_library.dart) 转发 RPC。扩展在 [启动时](native/concord.go) 初始化控制会话，UI 连接只开客户端会话。普通代理调用 `engine.start`，系统 VPN 额外挂载 TUN。停止 VPN 时先停 TUN、销毁网卡并关闭通知，再按用户意图停止代理。停代理后，已应用配置中的 DNS 监听可以继续存在。

| 设备状态 | 核心和连接 |
| --- | --- |
| 初次安装、尚未信任 | 本地 FFI 可浏览和验证配置、使用普通代理。第一次手动启动 VPN 时先停止本地引擎、释放 DNS 和所有权，再请求系统启动扩展。 |
| 已有扩展 | 通过同 UID 的抽象 Unix 套接字连接。握手携带核心代次和实际建隧道时间，时间为零表示没有隧道。代理运行状态由 Concord 查询。 |
| 已有成功记录、扩展已退出 | 尝试启动无网卡扩展。缓存只用于决定是否尝试，系统仍控制授权。清理缓存可能使首次启动回到本地模式。 |
| 拒绝或未就绪 | 约 18 秒等待 IPC，再限时 2 秒请求清理。回到本地会话，可以重试。不能从超时区分拒绝、没有及时选择和系统启动缓慢。 |
| IPC 断开 | 后台等待回前台。重连期间的新请求单独返回通信错误，不重放，也不提前结束核心会话。扩展仍持有核心使用权时继续重连，握手成功后按实际隧道状态恢复订阅。 |
| 有隧道的扩展退出 | 取得核心使用权后检查沙箱内的连接 ID。有残留时仅请求一次无隧道扩展，由扩展按 ID 释放旧网卡。未保存 ID 或扩展无法启动时可回到本地核心。系统显式停止扩展后需手动重新开启 VPN。 |

只有鸿蒙 VPN 扩展能使用自己的上下文销毁旧连接。IPv4 多 VPN 模式保存连接 ID，双栈模式没有可用于跨进程清理的 ID。扩展销毁回调可能在异步清理完成前结束。若系统拒绝启动扩展或释放旧网卡，应用恢复核心通信仍不能证明系统路由已恢复。排查时分别核对网卡、双向流量和实际请求。

[原生层](native/vpn.go) 使用按 UID 区分的抽象 Unix 地址互斥，进程退出时由系统释放。单独的 IPC 通道在两端校验同 UID。挂载和卸载的实际结果由扩展返回，UI 只在挂载成功后记录 VPN 运行标志。首次授予信任时不依赖系统透传自定义 Want 参数。扩展声明为非导出，实际网卡配置仅通过已校验的 IPC 提交。

## 平台分工

鸿蒙挂载 [HarmonyManager](../lib/manager/harmony_manager.dart)，负责目录同步、前后台切换和扩展退出后的恢复。[平台选择](../lib/plugins/mobile_platform.dart) 在鸿蒙复用 [HarmonyService](../lib/plugins/harmony_service.dart)，在 Android 使用原生服务。共享核心通过 [MobileService、ProfileSession 和 UsageService](../lib/platform/contracts/mobile_service.dart) 访问帧通道、已应用配置和统计队列。只有 [Android 会话适配器](../lib/platform/android/session.dart) 在连接后同步共享配置。

| 修改位置 | 约束 |
| --- | --- |
| [鸿蒙 Provider](../lib/platform/harmony/providers.dart) | 仅在鸿蒙创建应用容器时注册。沿用上游路由计算、分应用名单和 VPN 设置，忽略系统代理、旁路和自定义接口地址。应用名称随目录更新，应用图标由鸿蒙组件解析。 |
| [Wi-Fi](../lib/platform/harmony/network/wifi_ssid.dart) | 共享管理器选择平台实现。鸿蒙通过自己的通道读取 SSID 与授权状态。 |
| [原生通道](../lib/platform/harmony/bridge/harmony_bridge.dart) | 保持单一通道。启动探测和网络事件由上层调用核心，通道本身不得导入服务或控制器。 |
| [启停调度](../lib/providers/actions/setup_run.dart) | 鸿蒙与桌面共用串行调度和过期请求检查。[鸿蒙策略](../lib/providers/actions/harmony_run.dart) 独立处理恢复、挂载、暂停和重启。Android 的命令序号和回执只在 Android 策略中处理。 |
| [运行快照](../lib/platform/harmony/run_snapshot.dart) | 请求状态跟随应用运行时钟，实际运行取自已确认的隧道或普通代理。重连期间保留已确认状态，未取得快照时允许界面回退到运行时钟。 |
| [统计策略](../lib/platform/contracts/usage_policy.dart) | 本地核心由应用采样，托管后由扩展采样。重连时暂停采样指令，恢复会话时重建订阅。 |
| [平台能力](../lib/platform/contracts/capabilities.dart) | 设置项与有效配置共用开关和 MTU 上限。签名、授权和接口可用性仍须在设备上判断。 |

合并上游后运行 `python harmony/release.py verify`。检查覆盖平台接口和通道的本地依赖、循环引用、共享核心直连具体服务以及鸿蒙策略继承其他平台的情况。新增接口时同步补充 [边界测试](test_release.py)，并核对 [升级风险分类](upgrade.py)。

上游调整应用状态、用量标签或 VPN 参数时，即使 Git 未报告冲突，也要对照 [鸿蒙 Provider 测试](../test/providers/harmony_providers_test.dart) 复核注册和参数差异。新增的通用参数应同步传入，平台特有参数需明确支持范围。用代码生成工具更新生成文件，保留上游共享 Provider 的实现。

仪表盘和代理页在鸿蒙使用实际运行时长、暂停状态和核心回报，不订阅 Android 服务。流量统计优先显示本机目录名称，其次使用系统选择器保存的名称，缺少名称时显示包名。Android 的系统代理、允许绕过 VPN 和代理绕过域名不会进入鸿蒙隧道设置。保留 Android 工程便于后续合并及核对上游行为。

## 状态同步和历史流量

[HarmonyServiceState](../lib/plugins/harmony_service_state.dart) 区分本地、重连和已连接。握手和前台查询均返回核心代次、状态版本、进行中的操作、实际启动时间、失败阶段和挂载时的有效选项。相同代次只接受不低于已知版本的快照。普通代理只在本进程确认引擎启动后记录，无系统隧道时间。

UI 的启停请求与扩展的网卡操作分别编号。重启提示同时匹配会话、运行时间和选项，停止和按需暂停使旧启动失效。原生操作超时后保留操作占用，迟到的首次挂载需要先回滚。若回滚失败，保留扩展报告的实际挂载状态。系统已销毁扩展或没有回调时，不保证自动回收网卡。

扩展使用 Network Kit 的 `getDefaultNet()` 选择物理网络。公开 SDK 指明该接口排除 VPN，断网时网络 ID 为 0。扩展去重解析地址，并按网络 ID 判断是否需要重置连接。托管期间 Flutter 只更新网络感知和按需策略，避免二次覆盖 DNS。回到前台会重新获取网络，排除列表为空时不读取 SSID。

[流量暂存](native/usage.go) 使用同一 Concord 的独立 RPC 会话。开启时立即执行 `usage.take`，随后每分钟取一次。文件先写入临时名称，重命名后再确认批次。待处理队列最多 512 个文件，达到上限后保留核心待确认批次，等界面消费后再重试。Flutter 按顺序入库，事务成功后删除文件。进程被强制终止时，尚未写入文件的数据可能丢失。没有托管核心时沿用本地采样。

## 官方接口和限制

- [华为 VPN 开发指南](https://developer.huawei.com/consumer/cn/doc/harmonyos-guides/net-vpnextension/) 和 [Network Kit 接口](https://developer.huawei.com/consumer/cn/doc/harmonyos-references/js-apis-net-vpnextension/) 分开定义了启动扩展、创建连接对象、创建网卡、销毁网卡和停止扩展。启动扩展涉及系统信任授权。首次使用、用户拒绝或撤销信任时，不能让浏览配置和离线编辑依赖授权成功。
- 本地 SDK 的 `@ohos.app.ability.VpnExtensionAbility.d.ts` 提供 `onCreate`、`onDestroy`。API 26 实验包在系统库回收 `VpnObserver` 时发生原生崩溃。当前实现不创建此观察器，通过 IPC 确认服务就绪。
- 官方指南说明调用启动接口的应用进程退出、VPN 服务进程销毁时，系统会主动停止 VPN 连接。返回桌面和进程退出需分开验证。文档没有承诺无隧道扩展可作为通用常驻服务，不能据此承诺后台时长或首次启动静默授权。

## 真机实验

2026-12-16 使用 ARM64、API 26 和已经信任 HMClash 的设备。以本地同签名临时 Release 替换应用，保留沙箱。测试入口不加载用户配置，不调用 `createVpnConnection`、`protectProcessNet`、`create` 或 `tun.start`。只验证单独启动扩展能否承载真实核心。

| 场景 | 观测结果 |
| --- | --- |
| 无网卡启动 | 主进程请求扩展启动。扩展单独启动 Concord，UI 经同 UID 的 Unix 套接字完成握手、初始化、配置应用、引擎启动、统计与状态查询。未出现系统 VPN 接口。 |
| 普通代理 | 回环混合端口返回有效的 SOCKS5 无认证握手。仅使用拒绝规则，未发起代理出站连接。 |
| 后台 | UI 在每轮查询后断开 IPC。返回桌面约 16、39、100、125 秒时，HDC 临时转发到手机回环端口的 SOCKS5 握手均成功。每次检查后撤销转发。扩展有 10 秒状态采样，UI 进程仍在。 |
| 回前台 | UI 和扩展进程都未变化。新会话只做握手、统计和状态查询，未再次执行初始化、应用配置或启动引擎。状态仍为 `running`，SOCKS5 握手通过。 |
| 显式停止 | `stopVpnExtensionAbility` 触发 `onDestroy`。扩展退出，回环监听消失。恢复正常包并开启 VPN 后，系统隧道双向计数及 TCP、UDP DNS 查询正常。 |

复测时使用隔离的临时构建副本。扩展在 `onCreate` 通过测试专用 N-API 入口调用 [HMProbe](native/vpn.go)，在 `onDestroy` 调用 `HMStop`。UI 不启动本地 Concord，使用 [HarmonyVpn.attach](../lib/plugins/harmony_vpn.dart) 的 `probe: true` 通道发送以下请求。不要在 UI 进程内调用 `verifyIpc()` 来代替本实验，该函数会在本进程启动测试服务。

1. 首次连接依次发送 `core.hello`、`core.init`、`config.apply`、`engine.start`、`core.stats`、`engine.state`。主目录指向新建的应用缓存子目录，配置只含回环混合端口、关闭的外部 DNS 和 `MATCH,REJECT`。检查请求 ID、响应错误和运行状态。
2. 断开 IPC，返回桌面。记录 UI 与扩展是否存活、系统是否创建 VPN 接口，另向回环端口发出 SOCKS5 方法协商 `05 01 00`，要求回复 `05 00`。不要仅依据 PID 或定时器断言核心可用。
3. 回前台只重建 IPC，核对原状态和端口。停止扩展、移除测试配置与转发、还原正常签名包及原 VPN 状态。不要将临时包作为公开附件。

后续迁移结果与待验证项见[验证记录](VALIDATION.md)。首次授权应使用单独签名和沙箱的测试包，不卸载有用户数据的包。分别记录首次拒绝、重试允许、已信任重启、显式停止扩展和 UI 进程退出。切换普通代理和 VPN 时对比扩展进程、DNS 套接字、代理监听和隧道双向流量。
