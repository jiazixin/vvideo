# iOS 客户端决策（个人自用免费自签版）

日期：2026-12-06。状态：**已确认，作为当前 `ios/` 施工的唯一决策依据**（替代已过时的 [2026-10-22 历史决策](2026-10-22-ios-client.md)）。

## 背景与目标

- **目标与分发**：面向个人自用，不上架 App Store、不购买付费开发者账号，由个人通过免费 Apple ID 电脑自签（Xcode）或侧载重签工具（Sideloadly / AltStore / SideStore 等，需接受 7 天续签与单设备最多 3 个自签应用限制）安装到个人设备。发布工作流随 Release 附带**未签名 IPA**（`vvideo_<版本>_ios_unsigned.ipa`，不含证书、描述文件与个人团队标识）供个人自签工具重签，不提供可直接安装的公开签名 IPA。
- **目标设备与系统**：iPhone 15 Pro Max（120 Hz ProMotion，A17 Pro），最低部署目标 **iOS 18.0**。
- **工具链**：本地已核实 **Xcode 26.3（Swift 6.2.4）**、iOS 26.2 SDK、工具链自带 `swift format 6.2.3`。
- **交付范围**：一次性对齐截至 `v1.1.7` 的现有 Android 全部产品功能与 HTTP API 契约（以 [DESIGN.md](../DESIGN.md) 与 [API.md](../API.md) 为单一来源）。服务端 API、目录规则和性能门槛不变。

## 架构与技术决策

### 1. 工程结构与目录（严格遵循 `iOS目录规范.md` 与 `iOS代码规范.md`）

- **唯一应用根**：仓库根 `ios/`，采用方式 A（提交手维护的 `ios/vvideo.xcodeproj/`，配合 Xcode 与磁盘同步的文件夹，不引入 XcodeGen / Tuist / CocoaPods）。
- **目标划分**：
  - 主应用 target：`ios/vvideo/`（`App/`、`Features/{Connection,Library,Player,Settings}/`、`Data/{Library,Settings,Cache}/`、`Models/`、`Core/`、`UI/{Theme,Components}/`、`Resources/`）。禁止 `Utils/`、`Common/`、`Shared/`、`Helpers/`、`Managers/` 等收纳目录。
  - 主应用单元测试 target：`ios/vvideoTests/`（使用 Swift Testing `@Test` / `#expect`）。
  - UI 测试 target：`ios/vvideoUITests/`（使用 XCTest，按 `accessibilityIdentifier` 定位）。
  - 本地 Swift 包：`ios/Packages/MediaEngine/`（SwiftPM tools 6.2，负责双播放引擎、版本化字节缓存、回环 HTTP 代理与邻近预加载；自带单元测试 `Tests/MediaEngineTests/`）。
- **构建配置与自签隔离**：
  - 构建设置集中在 `ios/Configs/`（`Shared.xcconfig`、`Debug.xcconfig`、`Release.xcconfig`、`vvideo.xcconfig`、`vvideoTests.xcconfig`、`vvideoUITests.xcconfig`），`project.pbxproj` 不重复覆盖。
  - `Shared.xcconfig` 通过 `#include? "Local.xcconfig"` 可选引入被 Git 忽略的 `ios/Configs/Local.xcconfig`（放置个人免费签名团队 `DEVELOPMENT_TEAM` 和自定义 `PRODUCT_BUNDLE_IDENTIFIER`），并提供 `ios/Configs/Local.xcconfig.example` 说明填写方式。缺失 `Local.xcconfig` 时可无签名完成模拟器编译测试与 `generic/platform=iOS`（`CODE_SIGNING_ALLOWED=NO`）真机构建检查。
- **Swift 6.2 严格并发与格式化**：
  - 全部 target 启用 Swift 6 语言模式与严格并发检查；主应用固定 `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`、`SWIFT_APPROACHABLE_CONCURRENCY = YES`；`MediaEngine` 为非 UI 包，在 `Package.swift` 中使用 `.defaultIsolation(nil)` 与 `.enableUpcomingFeature("NonisolatedNonsendingByDefault")`、`.enableUpcomingFeature("InferIsolatedConformances")`。
  - 生成完整 `ios/.swift-format`（`indentation.spaces = 4`、`lineLength = 120`、`NeverForceUnwrap = true`、`NeverUseForceTry = true`、`NeverUseImplicitlyUnwrappedOptionals = true`），全仓源码必须通过 `swift format lint --strict`。

### 2. 界面技术与交互对齐（对齐 `v1.1.7`）

- **UIKit + SwiftUI 混合边界**：
  - 滚动与手势密集的页面使用 UIKit（`UICollectionView` + `UICollectionViewDiffableDataSource` + `CellRegistration`、`UIScrollView`），通过 `UIViewControllerRepresentable` / `UIViewRepresentable` 嵌入：目录相册流（含双列子文件夹卡片与十项拼图相册）、全屏竖向视频分页器、全屏横向照片缩放查看器。
  - 表单、设置与面板页面使用 SwiftUI：首次/编辑连接页、设置页、存储用量页、排序/菜单/媒体详情面板。
  - 状态管理一律使用 `@Observable`（Observation），不使用 `ObservableObject` / `@Published` / Combine。
- **必须对齐的 `v1.1.7` 全部产品功能**：
  1. **连接配置**：拆分为协议（HTTP/HTTPS）、主机地址、端口与访问令牌四项，连接前经 `GET /api/info` 和 `GET /api/libraries` 校验可达性与鉴权；不跟随重定向。
  2. **首页媒体库、子文件夹与搜索目录**：统一双列正方形卡片，调用 `GET /api/directories/{id}/cover?version=...` 加载服务端合成四宫格 WebP 封面；无 `cover_version` 时按稳定 ID 绘制淡色文件夹图标且省去网络请求；首页显示库的在线/离线状态。
  3. **目录浏览与十项拼图相册**：
     - 混合目录中子文件夹直接列在相册之前（取消历史底部面板），子文件夹 100 项/页双向游标加载，仅在确认已到相册开头时显示。
     - 顶部提供 `全部 / 视频 / 照片` 筛选标签、搜索框（输入停顿 300 ms 调用 `GET /api/directories/{id}/search?q=...`，最多 50 目录 + 200 媒体，超出提示缩小范围）与右上角“⋮”菜单（拍摄/录制时间、文件修改时间、文件名，升序/降序；默认“拍摄/录制时间，最早在前”）。
     - 相册按 10 项一组，严格移植 Telegram 分组拼图布局算法（2–4 项固定版式、5–10 项宽高比约束 0.67–1.7 且选总高度最接近 4/3 宽度的 2–4 行分法；外角 15 pt、内角 4 pt、格缝 2 pt；日期胶囊分隔；视频显示时长角标；保留预计算布局缓存，避免滚动重复计算）。在根目录 `NOTICE` 中登记 iOS 移植文件路径。
     - 元信息与子目录分页窗口均保持有界（最多保留 3 页），支持双向游标回取；处理 409 `revision_changed` 锚点重定位。
  4. **浏览位置持久化与恢复**：
     - 退出重开自动恢复最后访问目录及各目录排序、内容锚点（稳定媒体 ID、排序键、邻近 ID、布局位置与版本号）；滚动节流写盘，停止滚动/切换目录/进后台补充落盘；支持锚点缺失时的邻近回退与目录离线保护；记录存 Application Support 的 SQLite，不随“清理媒体缓存”删除。
     - 本次运行内存中记住最多 64 个文件夹的离开滚动行偏移，返回上一级时恢复。
  5. **全屏视频流与播放器控件**：
     - 上下滑动切换当前目录全部视频（跨相册分组），复用单一前台播放会话，封面保持到目标视频首帧呈现后再撤除，严防串画、串音。
     - 控件区采用居中三键（后退 15 秒 / 播放暂停 / 前进 15 秒），底部进度条支持拖动精确 seek、倍速菜单（`0.5× / 0.75× / 1× / 1.25× / 1.5× / 2×`）与横竖屏切换，顶部栏显示文件名/时间/详情按钮；双击左右快进快退 ±15 秒（600 ms 内连击累加），长按 2× 倍速。
     - 左右各约 1/5 宽边缘条带竖向拖动分别调节本窗口亮度（离开查看器恢复原亮度）与媒体音量（通过隐藏 `MPVolumeView` 滑块触发系统音量调节），顶部显示百分比，不与翻页/点按冲突；点按仅识别未超过触摸阈值的按压。
     - 媒体详情面板展示文件名、尺寸、时长、大小、排序有效时间及拍摄时间原始来源；无法解码时给出可诊断错误提示并引导查看详情或重试。
  6. **全屏照片查看器**：
     - 左右滑动切换当前目录照片，支持双指捏合与双击缩放，放大后单指平移不触发翻页，竖滑不隐藏顶栏，支持详情面板。
  7. **主题与存储管理**：
     - 浅色 / 深色（夜蓝）/ 跟随系统三档主题，查看器始终纯黑底白字。
     - 媒体磁盘缓存上限可选 1 GB / 5 GB / 10 GB（十进制字节，视频占 90%、图片占 10%，与 RAM 预算分离）；展示视频与图片占用及合计；清理缓存先停止预取、暂停播放并安全释放句柄后在后台执行，不删连接设置和浏览书签；低磁盘空间自动停止预取并回收旧缓存。

### 3. 双播放引擎与统一版本化缓存（`ios/Packages/MediaEngine`）

- **双引擎路由**：
  - `MP4 / MOV / M4V` 默认由系统 `AVPlayer`（`AVFoundation`）播放，获得最佳硬解首帧、功耗与系统集成。
  - `MKV / WebM / TS / M2TS / AVI` 以及 `AVPlayer` 报告无法解码/不支持的媒体自动切换至基于 `libmpv`（`MPVKit`）的播放器（FFmpeg 解复用、VideoToolbox 硬解、dav1d 软解兜底）。
  - 同一时刻只保留一个活跃播放会话实例，翻页复用，不为每个分页创建独立解码器。
- **统一回环代理与版本化字节缓存**：
  - 应用内建仅监听 `127.0.0.1` 的回环 HTTP Range 代理（带随机会话一次性路径前缀/校验令牌，防止本机其他进程误读）。
  - 缓存键严格绑定 `服务端标识|库|媒体 ID|内容版本`，按原始字节偏移缓存分块，实施 LRU 淘汰与 1/5/10 GB 预算协调；检测到 409/版本变化立即作废旧缓存块，不混用新旧文件字节。
  - 代理以 `Authorization: Bearer <token>` 请求服务端 `/api/media/{id}/bytes?version=...`（不跟随重定向，令牌永不进入播放器 URL 或日志）。
  - 邻近预加载器遵循 [DESIGN.md](../DESIGN.md) 预加载窗口：优先拉取 `/api/media/{id}/index?version=...` 提示的初始化/索引字节范围（MP4 `moov`、MKV/WebM `Cues`、TS 末尾时长区），再预取有界开头样本写入同一份缓存；快速连滑立即取消过时任务，当前播放缓冲不足时让步。

### 4. 精确固定的第三方依赖（已核实工具链兼容性）

- **[MPVKit](https://github.com/mpvkit/MPVKit)** 精确版本 `1.1.0-n9.0.2`（`swift-tools-version:5.9`，选用 LGPL `MPVKit` 产品，含 `Libmpv` + `_FFmpeg` + `MoltenVK` + `Libdav1d`，与本项目 GPL-3.0-or-later 兼容）。
- **[Nuke](https://github.com/kean/Nuke)** 精确版本 `13.2.3`（`swift-tools-version:6.0`，选用 `Nuke` 产品负责缩略图/目录封面/原图的下载、有界内存缓存、磁盘缓存与按显示尺寸降采样；注：`14.0.0` 要求 `swift-tools-version:6.4`，不兼容当前 Xcode 26.3 的 Swift 6.2.4，故固定在 `13.2.3`）。
- 浏览位置本地数据库直接使用系统自带 `SQLite3` C API（封装在 `Data/Library/Local/` 独立 actor 中，无额外 ORM 依赖，发布前 schema 版本不符直接重建本地书签表）。
- 所有远程包锁定在 `ios/vvideo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved` 中并提交；第三方声明同步写入 `NOTICE`。

### 5. 平台安全、权限与 ATS 约定

- 访问令牌存 Keychain（`kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`），其他非敏感设置存 `UserDefaults`（集中常量 key）。
- 仅请求所需权限与最小范围 ATS 例外：
  - `NSLocalNetworkUsageDescription`（局域网访问 NAS 说明）。
  - `NSAppTransportSecurity` 仅启用 `NSAllowsLocalNetworking = YES`（不全局放开 `NSAllowsArbitraryLoads`），满足家庭内网 HTTP 连接需求；若需非局域网地址则使用 HTTPS。
- 包含真实有效的 `PrivacyInfo.xcprivacy`（声明 `UserDefaults` 与磁盘空间 API 访问原因）。

## 验证与验收策略

- **编码与静态检查**：`swift format lint --strict` 零错误；Swift 6.2 严格并发零警告/零错误；遵守 `iOS目录规范.md` 第 13 节施工检查表与 `iOS代码规范.md`。
- **自动化构建与测试**：
  - 本地包 `MediaEngine` 单元测试（缓存键版本隔离、Range 代理、LRU 预算与清理、索引提示预取与取消、引擎路由与回退）。
  - 主应用单元测试（API DTO/错误码/RFC 3339 毫秒时间解析、Telegram 拼图布局、双向分页窗口与 409 重定位、书签 SQLite 持久化与回退、连击 seek 链、连接地址拆分校验、缓存协调）。
  - 模拟器端到端与 UI 测试（连接本地合成媒体 Go 服务，验证双列目录卡片、相册浏览、搜索、视频切换播放、照片缩放翻页与缓存清理）。
  - 真机通用架构编译（`generic/platform=iOS`，`CODE_SIGNING_ALLOWED=NO`，Debug 与 Release）与未签名 Release IPA 归档校验确认零编译链接错误。
  - GitHub Actions CI（`macos-26`）在每次推送 `main` 与 PR 自动执行 `swift format lint --strict`、`Package.resolved` 锁定依赖解析、`vvideoTests` 与 `MediaEngine` iOS 模拟器单元测试、无签名真机 Debug 构建以及未签名 Release IPA 归档校验；UI 测试、真实 Go 服务端到端测试与真机性能测量不在 CI 中运行。
- **真机性能验收（待连接 iPhone 15 Pro Max 后补齐）**：
  - 在用户 iPhone 15 Pro Max 上使用电脑免费自签的 Release 构建测量 120 Hz ProMotion 相册滚动、AVPlayer / libmpv 首帧与拖动、双引擎切换、30 分钟内存稳定性和 7 天覆盖重签后的书签保留。未在真机测量的项目在验收记录中如实标记未验证，不以模拟器替代真机性能结论。
