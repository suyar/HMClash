# 上游合并与鸿蒙发布

维护入口为项目技能 [harmony-release](../.agents/skills/harmony-release/SKILL.md)。每次发布先确定是升级上游还是修订同一基线。下面的命令从仓库根目录在 PowerShell 执行，开发环境见[从源码构建](../README_zh_CN.md#从源码构建)。

| 对象 | 维护约定 |
| --- | --- |
| `origin/ohos` | HMClash 默认分支，也是唯一的鸿蒙发布来源。保留原有提交和合并历史。 |
| `upstream` | 仅从 `concord-net/FlClash` 获取已经核对的正式标签 `vX.Y.Z`。 |
| `main`、`app-catalog` | 前者跟踪上游主分支，后者独立更新公开目录。发版不改动这两个分支。 |
| [release.json](release.json) | 固定上游标签、提交、依赖、工具链、资源哈希、包名、构建号和鸿蒙发布标签。 |
| `hmclash/vX.Y.Z[+N]` | 首次发布可省略修订号。相同基线再发布时递增数字 N，保留旧 Git 标签，每个应用版本只保留最后发布的正式 Release。应用检查更新会比较写入包中的 `releaseTag`。 |

## 1. 确认起点

先保存并单独审查未提交的开发改动。合并上游时从干净且与远端同步的 `ohos` 开始。检查两个远端地址，避免向上游发布。

```powershell
git remote -v
git status --short
git switch ohos
git pull --ff-only origin ohos
git submodule status --recursive
python harmony/release.py verify
python harmony/release.py index
python harmony/release.py plan
gh release list -R suyar/HMClash --limit 10
```

逐条检查退出码。比较命令只抓取最新正式版到 `refs/harmony/releases/`，记录目标提交和 `.build/upstream.diffstat`。保留升级前索引供对照。索引读取上游所有文件，人工复核结论另记在 [reviews.json](reviews.json)。不要把已索引计作已读或真机通过。

### 合并演练与升级报告

`plan` 包含原有的 `compare`，随后通过 `git merge-tree --write-tree` 对已提交的 HEAD 和上游正式版执行三方合并演练。使用支持 `GIT_ATTR_SOURCE` 的 Git，将仓库属性固定到 HEAD。Git 临时对象在独立目录中生成并清理。命令不切换分支、不暂存或合并工作区文件、不改版本锁或 FETCH_HEAD。可在有未提交改动时预览，此时报告不包含这些改动。实际升级前须先审查并保存开发成果，在干净的 `ohos` 上重跑。

查看本次新生成的 `.build/upgrade.md` 或 `.build/upgrade.json`，核对分支、HEAD、基线、共同祖先和目标提交。若命令异常退出，禁止沿用旧报告。目标已经合入时跳过第 2 步。

| 结果 | 处理方式 |
| --- | --- |
| 0 | 模拟无冲突且没有报告前置问题。按风险清单检查语义，仍需正常构建和真机验证。 |
| 1 且新报告标明冲突 | 按冲突路径、类型和双方修改记录制定处理方案。在获准的实际升级中逐项解决。 |
| 2 且生成新报告 | 检查工作区、分支或共同祖先，解决后重跑。 |
| 3 或未生成新报告 | 演练失败。检查 Git 版本、GitHub 访问、标签、基线和工具报错。旧报告无效。 |

变更按实际共同祖先计算。双方修改同一文件可能自动合并。风险判定同时检查改名前后的路径，将冲突、双方改动、核心、数据库、启动、构建依赖列为高风险。子模块变更只比较 gitlink，需要另查模块内部提交和接口。报告用于本地审查，不随 HAP 发布。

**同版本修订**直接进入第 3 步。保持上游标签、提交、应用版本和构建号不变。以 `hmclash/v0.9.5+2-resume` 到 `hmclash/v0.9.5+3` 为例，数字修订号从 2 递增到 3。不要移动已有标签或覆盖旧附件。

## 2. 仅在升级时合并正式标签

把比较输出中的正式标签和完整提交填入下方变量。若选定的正式版并非最新，先单独核对该版本的官方 Release 和标签提交，再以对应提交重做差异审查。

```powershell
$tag = 'vX.Y.Z'
$expected = '<比较结果中的完整提交>'
git fetch --no-tags upstream "refs/tags/${tag}:refs/tags/${tag}"
if ($LASTEXITCODE -ne 0) { throw 'Fetch failed' }
$commit = git rev-parse --verify "refs/tags/$tag^{commit}"
if ($LASTEXITCODE -ne 0 -or $commit -ne $expected) { throw 'Unexpected upstream commit' }
git diff --stat HEAD...$commit
git merge --no-ff --no-commit "refs/tags/$tag"
```

出现冲突时逐项核对两边语义，禁止整体覆盖一侧。要放弃未完成的合并，可在确认起点干净后执行 `git merge --abort`。解决冲突后先检查 `.gitmodules`、上游 gitlink 和实际依赖布局，再同步并初始化子模块。若上游迁移或删除内核、证书资源、子模块或构建入口，应先调整工具和测试，禁止直接沿用旧路径或跳过校验。

| 检查范围 | 合并时核对 |
| --- | --- |
| Flutter、Dart、Prism | SDK 约束、平台分支、主题和导航、七种语言、生成代码、构建钩子。仅在构建副本应用覆盖。 |
| 内核和原生接口 | Go 版本、协议和字段、TLS、Rust ABI、N-API、系统 VPN 描述符、DNS、进程规则、扩展生命周期。检查 `prepare.py` 与 `concord_build.py` 的每个替换点。复核移动端 ABI、tsnet 的 Go 工具链及 TLS、事件订阅重建、路由字段和系统调用。 |
| 持久化和资源 | 从上一个公开版本验证配置和数据库迁移、订阅校验、四库来源、备份恢复。确认敏感数据留在沙箱。 |
| 鸿蒙入口 | 以[适配矩阵](COMPATIBILITY.md)为准核对权限、普通包降级路径、选择器、桌面操作、应用内更新和分应用代理。 |

## 3. 对齐版本并回归

升级时让 `pubspec.yaml`、`ohos/AppScope/app.json5`、锁文件的应用版本与上游一致。鸿蒙构建号需高于已安装版本。若上游构建号偏低，记录差异并取鸿蒙上一构建号加一。核对 `releaseTag` 和中英文 README 的发布链接、克隆命令、工具链。检查 `.build/review.csv` 中的 changed、removed 和新增入口，按实际复核更新哈希和未决事项。将改动加入暂存区，检查 `git diff --cached --submodule=log`。升级时保留双亲合并提交，修订使用常规提交。

```powershell
python harmony/release.py verify
python harmony/release.py index
python harmony/test_release.py
python harmony/test_upgrade.py
python harmony/test_apps.py
python harmony/test_process.py
python harmony/test_host.py
```

合并涉及 Android 服务、应用列表、快捷方式或权限的变更时，按[平台分工](CORE_HOST.md#平台分工)复核共享入口。检查启动、重连和设置页是否只在对应平台注册监听或请求权限。可先运行 `python harmony/test_host.py test/application_test.dart test/core/lib_test.dart test/providers/usage_label_test.dart`，再执行上述回归。

`verify` 会检查鸿蒙专用 Dart 文件中的常见 Android 通道、服务依赖和共享代码中绕过平台选择的服务构造。构建及安装前的 HAP 校验会拒绝 Android 清单、APK、DEX、AAB、AAR、class 文件及 Android 权限。静态规则无法识别所有间接调用，仍需用真机检查启动、VPN 启停、前后台恢复、统计和设置入口。

按[回归计划](PLAN.md)运行受影响的专项和真机用例。`--ipc-test` 检查 tsnet 导出函数返回的 ABI 版本。上游 Cargo 自带的桌面 tsnet 编译步骤可能提示未生成库，鸿蒙脚本会单独使用 Go 和 DevEco SDK 交叉编译，校验两个 Go 动态库的 TLS 并检查 HAP 中的 `libconcord_tsnet.so`。记录设备 API、签名类别、成功和失败、跳过原因、最终恢复状态。区分首次失败与独立重跑，对照基线的文件、用例和失败原因。新增鸿蒙失败、无法解释的相关回归、基线不符或隐私风险未排除时暂停发布。历史失败和未实测项写入 [VALIDATION.md](VALIDATION.md) 和发布说明。

## 4. 审查和构建

1. 检查 `git status --short --untracked-files=all`、`git diff --cached --name-status`、`git diff --cached --check` 和实际暂存内容。只加入确认需要的文件。检查签名、私钥、凭据、设备标识、个人路径、订阅、节点、Wi-Fi 名称、本机应用目录、日志、截图和临时测试文件。核对 Git 作者及标签邮箱可公开。
2. 提交后在 `ohos` 核对干净状态、`git merge-base --is-ancestor <上游提交> HEAD`、`git ls-tree HEAD` 下的各个 gitlink 和锁文件。确认应用及依赖输入与审查快照一致。只从该提交和固定依赖构建。使用不含个人标识的干净构建目录，避免复用 DevEco 签名配置。
3. 执行 `python harmony/build.py --release`，完整重建原生库。公开包不附带 `--signed`、`--app-picker` 或测试参数。检查未签名 HAP 的包名、版本、修订标签、ARM64 动态库、四库哈希、权限、调试标志、探针及压缩包内部的敏感字符串。签名真机包仅在本地使用。
4. 给公开附件名加上修订号。用 `Get-FileHash -Algorithm SHA256` 计算最终文件哈希，生成 UTF-8 无 BOM 的 `SHA256SUMS`，每行写小写摘要、两个空格和文件名。只上传未签名 HAP 和校验文件。

## 5. 发布与复核

取得发布授权后，显式指定目标仓库。先检查远端没有同名标签，当前提交与验证记录相符。

**每个应用版本的发布说明都要覆盖该版本从首发到当前修订的累计变化。** 同版本修订时，先保存上一条正式 Release 的正文，结合该版本的首发说明、修订标签、提交差异及验证记录查漏。按功能合并重复项，说明最终行为，保留升级、迁移和不兼容事项。区分早期构建与最终包的验证范围，更新已解决的问题和仍存在的限制。附件名、签名要求、SHA-256 和下载链接以本次发布为准。不要依赖即将清理的旧 Release 页面。跨应用版本时从新版本的首发重新累计。

```powershell
$repo = 'suyar/HMClash'
$release = (Get-Content harmony/release.json -Raw | ConvertFrom-Json).releaseTag
git tag -a $release -m "HMClash $release" HEAD
git push --atomic origin refs/heads/ohos "refs/tags/$release"
gh release create $release -R $repo --verify-tag --draft --title "HMClash $release" --notes-file $notes $hap $checksums
gh release view $release -R $repo --json tagName,isDraft,assets
```

`$notes`、`$hap` 和 `$checksums` 使用已复核的本地文件。逐项成功后再执行 `gh release edit $release -R $repo --draft=false --latest`。复查远端分支、标签解引用和已验证提交相同，Latest 指向新版本，附件名称、大小、SHA-256 一致。失败时保留可用的旧版，修复后按新修订发布，避免重写公共历史。

## 6. 每个应用版本只保留最后一个正式 Release

完成发布与附件校验后，分页列出 `suyar/HMClash` 的正式 Release。只处理本次发布的 `hmclash/vX.Y.Z` 及其 `+N`、`+N-后缀` 修订，按 `published_at` 保留最后发布的一条。排除草稿、预发布和其他版本。若保留项与本次核验的 Release 不一致，停止清理。

删除前回读新 Release 正文，与已核对的累计说明逐项比对。若首发或中间修订内容缺失，先补齐并重新验证。按旧 Release ID 逐条核对并删除发布记录及其附件。保留全部 Git 标签和提交历史。清理后复查保留项、附件摘要、Latest 和远端标签。
