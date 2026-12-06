<p align="center"><img src="docs/assets/logo.svg" width="96" height="96" alt="vvideo 标志"></p>

<h1 align="center">vvideo</h1>

<p align="center">
  自托管的 Linux/NAS 媒体服务，配合原生安卓应用浏览和播放按文件夹整理的照片与视频库。
</p>

<p align="center">
  <a href="https://github.com/jiazixin/vvideo/actions/workflows/ci.yml"><img src="https://github.com/jiazixin/vvideo/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <img src="https://img.shields.io/github/go-mod/go-version/jiazixin/vvideo?logo=go&logoColor=white" alt="Go version">
  <img src="https://img.shields.io/badge/platform-Linux%20%7C%20Android-4c8b3f" alt="Linux | Android">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue" alt="License: GPL-3.0-or-later"></a>
</p>

<p align="center">
  <b>简体中文</b> · <a href="README.en.md">English</a>
</p>

---

vvideo 在媒体库原有位置建立索引。Go 服务扫描文件夹、提取元信息和封面，通过 HTTP 提供原始字节；Kotlin/Jetpack Compose 应用把每个文件夹显示为相册流，全屏播放视频并上下滑动切换。原文件只读：不转码，不改名，也不移动文件。

<p align="center">
  <img src="docs/assets/mockups/01-home-libraries.png" width="200" alt="首页效果图">
  <img src="docs/assets/mockups/02-folder-album-feed.png" width="200" alt="文件夹相册流效果图">
  <img src="docs/assets/mockups/06-player-controls.png" width="200" alt="播放器效果图">
</p>
<p align="center"><sub>以上为使用占位图的设计效果图，全部效果图见 <a href="docs/assets/mockups/">docs/assets/mockups</a>。</sub></p>

## 项目状态

**首个版本，验收尚未全部完成。** 服务端和应用已实现，并在合成媒体和真机（iQOO 12 Pro）上测试。尚未验证：NAS 上的完整真实媒体库、全部编码与容器组合、持久化的正式部署。2026-11-01 最终布局修复后的 120 Hz 暖相册三轮达到 1% 超时帧门槛；实际 144 Hz、真实 NAS 与 Wi-Fi 条件仍未验证。[验收记录](docs/ACCEPTANCE.md)列出测量内容、对应构建和已知限制。

Go 服务端、安卓应用和[个人自签 iOS 客户端](ios/README.md) 面向家庭内网和原画播放。iOS 真机验收待完成。项目范围不含公网服务、转码、App Store 上架和推荐。

## 功能

**服务端（Go，Linux/NAS）**

- 对大型目录树做流式、分批扫描。扫描失败或目录离线时保留原有索引；文件只有在连续两次完整、健康的扫描中都不存在时才视为删除。
- SQLite WAL 模式，一个写连接、四个只读连接；数据库放本机磁盘，媒体可以位于网络挂载盘。
- 持久化后台任务：图片优先纯 Go 快速解析元数据（视频及回退使用 `ffprobe`），每个视频生成一张 WebP 封面并支持服务端合成目录四宫格拼图封面；并发受限，封面缓存按磁盘预算做 LRU 淘汰。播放期间扫描、探测和抽帧照常进行，由各自的并发数限制。
- 按拍摄时间、修改时间或文件名全局排序，游标分页并带稳定锚点，客户端可以恢复到大目录深处的位置。按名称搜索覆盖整个子目录树（3 字符及以上有效 UTF-8 查询走 SQLite FTS5 trigram 索引，短词回退范围扫描），结果数量有上限。
- Bearer 令牌鉴权的 API，支持 HTTP Range、ETag 和逐版本校验，客户端不会混用同一文件新旧版本的字节。可选的索引提示让客户端按原始偏移预取 MP4 的 `moov`、MKV/WebM 的 Cues 和 TS 的末尾时长区。
- 定时扫描（cron）、严格的配置校验、结构化日志和优雅退出。

**安卓应用（Kotlin、Compose、Media3）**

- 文件夹浏览，每十个媒体组成一块相册，排版与 Telegram 频道相册相同（移植自 Telegram for Android）；各文件夹的排序和浏览位置在重启应用后保留。
- 首页媒体库、子文件夹和搜索结果均使用双列目录卡片。封面取本层最新的最多四个视频或照片，在服务端合成为一张图。纯目录显示文件夹图标。
- 文件夹页顶部的搜索框可按名称搜索当前文件夹及其全部子文件夹。
- 竖向视频流复用同一个 Media3 播放器，带版本化字节缓存，并有限量、可取消地预加载下一个视频。
- 全屏查看照片，支持缩放和左右翻页；媒体详情显示排序时间的来源。
- 媒体缓存上限可选 1、5、10 GB（十进制），与内存缓冲分开计算。清理缓存不会删除设置和浏览位置。
- 浅色与深色主题、高刷新率滚动、居中 15 秒快进/快退与播放暂停控制，以及播放手势：双击快进快退 15 秒、长按 2 倍速，在屏幕左侧或右侧边缘上下滑动调节亮度或音量。

设计时参考的库规模（约 13 万视频、38 万图片）是所有者的估计，不是实际统计。规模测试使用 51 万行的合成数据库，与真实媒体的索引是两回事。

## 架构

```text
安卓应用 ──HTTP（Bearer 令牌）──▶ Go 服务 ──▶ SQLite（索引、任务）
  Compose 界面                      │  扫描器 ─▶ 只读媒体目录
  Media3 播放器 ◀── Range 字节 ─────┤  ffprobe / FFmpeg ─▶ 封面缓存
  磁盘缓存（1/5/10 GB）             └  REST API /api
```

产品行为与性能目标见 [docs/DESIGN.md](docs/DESIGN.md)，服务端扫描、存储与性能规则见 [docs/IMPLEMENTATION.md](docs/IMPLEMENTATION.md)。

## 目录结构

```text
.
├── .github/workflows/  CI 与发布工作流
├── cmd/vvideo/         服务入口（参数、日志、启动与退出）
├── internal/           服务端各包
│   ├── app/            装配存储、后台任务、HTTP API 与 Range 响应
│   ├── config/         严格的配置加载
│   ├── jobs/           持久任务队列与播放活动跟踪
│   ├── library/        已发布索引：目录、媒体、分页、相册锚点
│   ├── mediafs/        基于目录描述符的只读文件访问与挂载身份
│   ├── probe/          ffprobe 与 EXIF 元信息
│   ├── scanner/        两遍观测目录并发布结果
│   ├── storage/        SQLite 独占、连接与 schema
│   ├── streaming/      原容器的索引范围提示
│   ├── thumbnail/      封面生成与 LRU 缓存
│   └── timefmt/        UTC 毫秒时间的传输格式
├── tests/              Go 跨包集成测试
├── configs/            配置示例（本地配置被 Git 忽略）
├── deploy/             systemd 服务定义
├── scripts/            真机测量与合成媒体工具
├── android/            安卓 Gradle 工程（:app、:core:media、:benchmark）
├── ios/                原生 iOS 应用、Xcode 工程与 MediaEngine 本地包
└── docs/               设计、API、部署、决策、计划与验收记录
```

目录规则见 [目录规范.md](目录规范.md)（Go）、[安卓目录规范.md](安卓目录规范.md)（安卓）和[项目目录决策](docs/decisions/2026-10-08-project-layout.md)；目录例外统一记录在该决策中。[iOS目录规范.md](iOS目录规范.md) 与 [iOS代码规范.md](iOS代码规范.md) 适用于原生 iOS 工程。

## 快速开始

### 环境要求

| 组件 | 版本 |
| --- | --- |
| Go | **1.27.4** 或更高，以 [go.mod](go.mod) 为准 |
| FFmpeg | `PATH` 中有 `ffmpeg` 和 `ffprobe`；`ffmpeg` 必须带 `libwebp` 编码器 |
| JDK（安卓） | 21 |
| Android SDK | Platform 36、Build-Tools 35.0.0；设备需 Android 9（API 28）及以上 |

用 `ffmpeg -hide_banner -encoders | grep libwebp` 检查 FFmpeg。Debian/Ubuntu 的 `ffmpeg` 软件包带有该编码器，当前 Homebrew 的 `ffmpeg` 没有。

HEIC/HEIF 照片（如 iPhone 拍摄的切块图）的尺寸、旋转和拍摄时间由服务端直接读取文件元数据，与 FFmpeg 版本无关；生成其封面需要 FFmpeg 7.1 或更高版本（更早的版本要么只取到第一个 512×512 切块，封面只是图的一角；要么无法解码，封面标记为失败）。

### 下载发布版

推送 `vX.Y.Z` 形式的 tag 后，[发布工作流](.github/workflows/release.yml) 会在 [Releases](https://github.com/jiazixin/vvideo/releases) 生成：

- `vvideo_<版本>_linux_amd64.tar.gz` 和 `vvideo_<版本>_linux_arm64.tar.gz` 仅包含服务端程序 `vvideo`、配置示例 `config.example.yaml` 和 `LICENSE`，三个文件都在包的根目录。解压后，将示例复制为 `config.local.yaml`，设置媒体目录和私密令牌，再运行 `./vvideo --config ./config.local.yaml`。运行仍需上表的 FFmpeg。
- `vvideo_<版本>_android.apk`：正式签名的安卓应用。它与本地构建的 debug、profile、device 包签名不同，手机上已装开发构建时要先卸载才能安装，应用内的书签和设置会丢失。
- `vvideo_<版本>_ios_unsigned.ipa`：**未签名**的 iOS Release 应用包（不含签名证书、描述文件与个人团队标识），无法直接安装，仅供个人通过 Sideloadly、AltStore、SideStore 等自签工具用免费 Apple ID 重签后安装与 7 天续签；详见 [ios/README.md](ios/README.md)。
- `checksums.txt`：以上文件的 SHA-256。

### 运行服务端

```sh
go mod download
go build -trimpath -o bin/vvideo ./cmd/vvideo
cp configs/config.example.yaml configs/config.local.yaml
# 修改媒体路径，并设置私密、非空的 auth.token
chmod 600 configs/config.local.yaml
bin/vvideo --config configs/config.local.yaml
```

SQLite 数据目录放在服务器本机磁盘，不要放在 SMB/NFS 上；媒体目录可以是网络挂载。发布构建可用 `-ldflags "-X main.version=v1.0.0"` 写入版本号，否则 `--version` 显示 Go 根据 Git 推导的版本，输出形如 `vvideo v1.0.0 (revision=0123456789ab)`。

```text
vvideo - serve an existing media library to the vvideo Android app

Usage:
  vvideo [options]

Options:
  -c, --config <file>  Configuration file (default: configs/config.local.yaml)
  -h, --help           Print this help and exit
      --version        Print version information and exit

Environment:
  CONFIG_FILE          Configuration file, used when --config is not given
  VVIDEO_<SECTION>__<KEY>
                       Override one setting, e.g. VVIDEO_AUTH__TOKEN or
                       VVIDEO_THUMBNAIL__PATH; takes precedence over the file

Relative paths resolve against the working directory.
ffmpeg (with libwebp) and ffprobe must be on PATH.
```

退出码：成功、`--help` 或 `--version` 为 0（帮助与版本输出到 stdout，不读取配置）；命令行错误为 2；服务无法启动或运行失败为 1。命令行错误以 `vvideo: <错误>` 写入 stderr，另起一行附 `Run 'vvideo --help' for usage.`；配置错误（含配置文件及出错行）和日志文件无法打开时，写一行 `vvideo: config: <错误>` 或 `vvideo: log: <错误>`。错误文本为英文，配置项错误以字段路径开头，例如 `vvideo: config: server.port: must be an integer between 1 and 65535`。日志就绪后的启动失败记录一条 `service_failed` 事件并写明原因，例如缺少 `ffmpeg`/`ffprobe`、FFmpeg 不带 `libwebp`、数据库已被另一进程锁定、端口已被占用。收到 SIGTERM 后取消后台工作：进行中的 HTTP 请求最多再等 10 秒，之后仍未结束的连接（例如已停止读取的播放流）被关闭；整个停止过程不超过 30 秒。

### 构建并安装安卓应用

Gradle Wrapper 固定 Gradle 8.14.7。AGP 8.13.2、Kotlin 2.4.21、用于支持 Kotlin 2.4 的 D8/R8 9.1.57 及 Media3 1.8.1 等依赖固定在 [android/gradle/libs.versions.toml](android/gradle/libs.versions.toml)。请设置 `ANDROID_HOME` 或被 Git 忽略的 `android/local.properties`。

```sh
android/gradlew -p android :app:assembleDebug
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
```

在应用连接设置中选择协议（HTTP 或 HTTPS），分别填写服务器主机地址（例如 `192.168.1.10`）、端口（例如 `8080`）和令牌。任意主机都可以使用 HTTP 或 HTTPS。HTTP 不加密连接，同一网络中的任何人都能读到令牌和媒体内容。

令牌通过 Android Keystore 的 AES/GCM 密钥加密保存。本次未保留旧接口或明文令牌存储的兼容逻辑，旧开发包升级后需重新输入令牌。

构建变体、真机测试和性能测量见 [android/README.md](android/README.md)。

## 配置

[configs/config.example.yaml](configs/config.example.yaml) 列出全部支持的字段。只有 `auth.token` 和非空的 `media` 列表是必填项，其余都有默认值。配置只在启动时读取，修改后需要重启。

**选择配置文件。** `-c`/`--config`（也可写 `--config=<file>`；同时给出不同文件时报命令行错误）优先于 `CONFIG_FILE`，后者优先于工作目录下的 `configs/config.local.yaml`。相对路径以工作目录为基准。`CONFIG_FILE` 已设置但为空或全空白时报 `CONFIG_FILE is set but empty`（退出码 1）。显式指定的文件为空、不存在、不可读或格式错误时报错；只有隐式默认文件允许不存在，此时必须由环境变量提供必填项。

**优先级与环境变量。** `VVIDEO_*` 环境变量覆盖 YAML 文件，YAML 覆盖默认值。变量名为 `VVIDEO_` 加大写字段路径，层级之间用 `__` 连接，例如 `VVIDEO_AUTH__TOKEN`、`VVIDEO_THUMBNAIL__PATH`。`VVIDEO_MEDIA` 和 `VVIDEO_IGNORE` 用 JSON 字符串数组（例如 `["/mnt/media1"]`）替换整个列表。未知或旧字段、重复键、YAML 别名和标签、类型错误、必填项为空都会被拒绝；不对应任何字段的 `VVIDEO_*` 变量（含大小写不符的变量名）同样被拒绝。不加载 `.env`，YAML 中也不做变量替换。

| 配置项 | 含义 | 默认值 |
| --- | --- | --- |
| `server.listen` | 主机名或 IP 地址，不含端口；IPv6 写作 `::` | `0.0.0.0` |
| `server.port` | TCP 端口，1–65535 | `8080` |
| `auth.token` | 客户端必须携带的 Bearer 令牌，1–4096 个可见 ASCII 字符，不含空格 | 必填 |
| `data` | 数据目录，内含 `data.sqlite` 和扫描暂存区 `.scan-tmp/` | `data` |
| `media` | 媒体根目录，彼此不能重叠 | 必填 |
| `ignore` | 媒体根内要排除的具体文件或目录子树，不支持通配符 | 无 |
| `scan.cron` | 五段式 cron，可加 `CRON_TZ=` 前缀；留空则关闭定时扫描，仍可手动扫描 | `0 */6 * * *` |
| `scan.on_startup` | 启动时扫描一次；YAML 使用布尔值，环境变量只接受小写 `true` 或 `false` | `true` |
| `workers.probe` | 同时运行的 `ffprobe` 任务数 | `2` |
| `thumbnail.path` | 封面缓存目录 | `cache` |
| `thumbnail.max_size` | 封面缓存上限，单位 `MB`、`GB`、`MiB` 或 `GiB` | `30GB` |
| `workers.thumbnail` | 同时运行的 FFmpeg 抽帧任务数，前后台共用 | `2` |
| `thumbnail.percent` | 封面取自视频时长的百分比位置，范围 `[0, 100)` | `10` |
| `log.level` / `log.format` | `debug`、`info`、`warn` 或 `error` / `json` 或 `text` | `info` / `json` |
| `log.file` | 留空输出到 stdout；填写文件路径则追加写入；拒绝纯空白 | `""` |

所有相对路径都以工作目录为基准，升级时请核对 YAML 中的路径仍指向预期位置。数据目录与缩略图目录不能相同或相互包含，两者及日志文件均不得与媒体根重叠。两个工作者数均接受 1–32 的整数。扫描最多同时读取 4 项文件属性，每个抽帧任务使用 1 个解码线程。日志文件只追加、不轮转，请用 logrotate 的 `copytruncate`。生成封面期间，每 5 分钟输出一条 `thumbnail_progress` 事件，报告进度、速度和预计剩余时间；队列空闲时不输出。

媒体库的 ID 在重启和调整顺序后保持不变。修改根目录路径会产生新的媒体库；移除根目录只停止管理，不会动文件。超时、重试次数、分页大小等资源策略内置于程序，见[设计文档](docs/DESIGN.md)和 [HTTP API](docs/API.md)。

## 部署

[deploy/vvideo.service](deploy/vvideo.service) 是一个加固的 systemd 服务定义，假设程序位于 `/opt/vvideo`，以 `vvideo` 服务账户运行。安装前：

1. 创建该账户和可写的 `/opt/vvideo/data`、`/opt/vvideo/cache` 目录，安装程序和 `configs/config.local.yaml`。
2. 按你的系统调整路径和账户。该服务只允许写 `data/` 和 `cache/`；如果填写了 `log.file`，请把日志目录加入 `ReadWritePaths`（或保留默认的 stdout，由 journald 收集）。保留对媒体挂载点的读取权限。
3. 安装为 `/etc/systemd/system/vvideo.service`，然后执行 `systemctl daemon-reload` 和 `systemctl enable --now vvideo`。

尽量以只读方式挂载媒体。服务写入数据目录、封面缓存和已配置的日志文件。锁文件会阻止第二个进程打开同一个数据库。

**备份与状态。** 请备份私有配置，以及 `data/data.sqlite` 的一致快照（先停止服务，或使用 SQLite 在线备份）。封面缓存和扫描暂存区可以重建。首个稳定版本之前不提供 schema 迁移：如果新版本提示 schema 版本不匹配，请停止服务、删除数据目录，让程序重新建立索引。媒体文件不受影响。

## 开发

```sh
gofmt -l . && go vet ./...
go test ./...
android/gradlew -p android :app:testDebugUnitTest :core:media:testDebugUnitTest :app:lintDebug :core:media:lintDebug
```

每次推送到 `main` 和每个 PR 都会运行 [GitHub Actions CI](.github/workflows/ci.yml)：Go 部分检查模块校验、`tidy -diff`、`gofmt`、`goimports`、`go vet`（Linux 两架构及 macOS）、Staticcheck、`go test -race`、govulncheck 和 Linux amd64/arm64 交叉编译；安卓部分运行 ktlint、单元测试、零警告 Lint、debug/profile/release 构建，并编译设备测试与 benchmark APK；iOS 部分在 `macos-26` 上运行 `swift format lint --strict`、`Package.resolved` 锁定依赖解析、`vvideoTests` 与 `MediaEngine` 模拟器单元测试、无签名真机 Debug 构建以及未签名 Release IPA 归档校验。CI 还用 GoReleaser 快照检查发布配置。推送 `vX.Y.Z` tag 时，[发布工作流](.github/workflows/release.yml) 用仓库 Secrets 中的密钥签名 APK、并行构建并校验未签名 iOS IPA，再用 GoReleaser 发布服务端压缩包、APK、未签名 IPA 与校验和；签名与自签方式见 [android/README.md](android/README.md#release-signing) 和 [ios/README.md](ios/README.md)。UI 测试、真机测试和性能测量不在 CI 中运行。

`scripts/generate-media.py <目录>` 生成一个小型合成媒体库（MP4、MKV、TS、MOV 容器中的 H.264、HEVC、AV1 视频，以及照片），用于本地测试。不要提交真实媒体、令牌或服务器地址。

工作流程、代码风格和提交 PR 前需要通过的检查见[贡献指南](docs/CONTRIBUTING.md)。使用 AI 代理参与开发时，还需遵守 [AGENTS.md](AGENTS.md)。

### 代码例外

| 规则 | 实际做法 | 原因与依据 | 适用范围 | 重新评估条件 |
| --- | --- | --- | --- | --- |
| [Go代码规范.md](Go代码规范.md) 第 7 节 `config.Source` 只有 `Path`、`Explicit`、`WorkDir`、`LookupEnv` | 另有 `Environ []string`（生产中为 `os.Environ()`），只用其中的变量名拒绝不对应任何字段的 `VVIDEO_*` 变量；取值仍只经 `LookupEnv` | `LookupEnv` 无法枚举变量，而拒绝拼错或已废弃的变量是既有配置协议（见“配置”） | `internal/config`、`cmd/vvideo` | 不再拒绝未知 `VVIDEO_*` 变量，或规范提供枚举方式时 |
| [Go代码规范.md](Go代码规范.md) 第 2 节包名不用复数 | 保留 `internal/jobs` 与跨包测试 `tests` | [项目目录决策](docs/decisions/2026-10-08-project-layout.md) 已指定这两个职责目录；包名与目录一致 | Go 队列与跨包测试 | 项目目录决策调整时 |
| [Go代码规范.md](Go代码规范.md) 第 6 节 `os.OpenRoot` | 使用固定目录描述符、逐段 `openat` / `O_NOFOLLOW` 与 `filepath.IsLocal` | [设计](docs/DESIGN.md) 禁止跟随根内媒体符号链接；本地 Go 1.27.4 `go doc os.Root` 确认其允许跟随根内链接，不能直接替代更严格的现有行为 | `internal/mediafs`；Linux 目标及 Darwin 测试适配 | 标准库提供等价的不跟随链接与目录身份守卫时 |
| [Go代码规范.md](Go代码规范.md) 第 8 节 Store 只暴露业务方法、两参数 Write | Store 提供受控 Query/QueryRow/BeginRead 与 `Write(ctx, rows, fn)`，连接字段私有；业务 SQL 在各领域包 | [实施说明](docs/IMPLEMENTATION.md) 明确 storage 不放媒体业务 SQL，且要求写入行数与事务计量；所有正式写入仍经单一写者 | `internal/storage` 及其领域调用方 | 改变数据库边界或性能计量模型时 |
| [Go代码规范.md](Go代码规范.md) 第 7 节存储时间格式 | SQLite 内部使用 UTC Unix 纳秒及整数排序键；HTTP 时间统一转 UTC 毫秒 RFC 3339 | [实施说明](docs/IMPLEMENTATION.md) 的文件版本守卫须保留文件系统纳秒精度，分页需索引范围比较；不可把毫秒传输格式当原始指纹精度 | 内部索引、任务时间与版本守卫；不改变 API 格式 | 文件系统精度、存储或游标设计改变时 |
| [Go代码规范.md](Go代码规范.md) 第 6 节 `/api/` 全部 no-store | JSON 与错误 no-store；成功的版本化媒体/封面为 private、immutable | [设计](docs/DESIGN.md) 要求同版本缓存复用；[API](docs/API.md) 的版本键和 ETag 防止混用字节 | 仅成功的 bytes/thumbnail 二进制响应 | 不再使用不可变版本键或新增非版本化媒体时 |

## 文档

| 文档 | 内容 |
| --- | --- |
| [docs/DESIGN.md](docs/DESIGN.md) | 产品行为与性能目标 |
| [docs/IMPLEMENTATION.md](docs/IMPLEMENTATION.md) | 服务端扫描、存储与性能规则 PERF-01 至 PERF-12 |
| [docs/API.md](docs/API.md) | HTTP API 与错误码 |
| [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) | 测试机部署记录 |
| [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) | 测量与验证结果及限制 |
| [docs/decisions/](docs/decisions/) 与 [docs/plans/](docs/plans/) | 设计决策与实施计划 |
| [android/README.md](android/README.md) | 安卓构建变体、真机测试与测量（英文） |

## 安全

API 面向可信的家庭内网设计。请使用足够长的随机令牌，把监听地址和防火墙限制在局域网内；网络不可信时请使用 HTTPS（例如放在反向代理之后）。报告安全漏洞请按 [docs/SECURITY.md](docs/SECURITY.md) 操作，不要公开提交 issue。

## 许可证

Copyright 2026 jzx。依据 [GNU 通用公共许可证 v3.0 或更高版本](LICENSE) 授权。

安卓相册排版移植自 [Telegram for Android](https://github.com/DrKLO/Telegram)（GPL-2.0 或更高版本），详见 [NOTICE](NOTICE)。vvideo 与 Telegram 没有关联。
