# vvideo iOS

本工程用于在局域网浏览 vvideo 媒体库，并通过个人 Apple 账户将原生客户端安装到自己的 iPhone。部署目标为 iOS 18.0，工程使用 Xcode 26.3、Swift 6.2.4 和随附的 swift-format 6.2.3。目标设备为 iPhone 15 Pro Max。产品约定见[本次 iOS 决策](../docs/decisions/2026-12-06-ios-client.md)和[服务端接口](../docs/API.md)。

## 工程与数据

直接打开 `ios/vvideo.xcodeproj`。共享 scheme 为 `vvideo`。工程采用磁盘同步文件夹，App 的 Info.plist 作为构建输入显式排除出资源阶段。各 target 继承 Configs 中的配置。

| 位置 | 职责 |
| --- | --- |
| `vvideo/App` | 导航、连接恢复与依赖装配 |
| `vvideo/Features` | 连接表单、目录拼图、视频和照片分页器、设置与存储用量 |
| `vvideo/Data` | HTTP 契约、系统 SQLite3 书签、Keychain 凭据和图片缓存 |
| `Packages/MediaEngine` | AVPlayer、libmpv、带版本检查的回环代理、分块缓存及邻近预取 |
| `vvideoTests`、`vvideoUITests` | Swift Testing 行为测试与 XCTest 界面测试 |
| `Packages/MediaEngine/Tests` | 媒体包的独立测试 |

MediaEngine 默认采用非隔离并发语义，播放器的 UIKit 接口显式隔离到主 actor。工程精确依赖 MPVKit 的 LGPL 产品 1.1.0-n9.0.2 和 Nuke 13.2.3。首次解析需访问 GitHub 和 MPVKit 二进制下载地址，二进制解压需要额外磁盘空间。[第三方声明](../NOTICE)

启动后填写协议、主机、端口及访问令牌。允许系统的“本地网络”权限。App 向服务器验证能力和媒体库访问权，再按服务器地址将令牌存入钥匙串。支持内网 HTTP 的 ATS 例外仅为 `NSAllowsLocalNetworking`。如设备对所用明文地址实施更严格的 ATS 限制，可给 NAS 配置受信任的 HTTPS 或使用可解析的本地主机名。

浏览书签位于 Application Support，SQLite 的 user_version 为 1。发布前遇到不兼容的版本会重建本地书签表。媒体缓存在 Caches，视频和图片分别使用所选十进制配额的 90% 与 10%。视频按 256 KiB 原字节块存储。图片按显示尺寸解码，原图下载使用临时文件与内存映射，按元信息字节数限制传输并为系统保留 256 MB 可用空间。左缘手势调节当前窗口所在屏幕的亮度；iOS 按屏幕设置亮度，查看器退出或前台场景失活时恢复手势开始前的值。右缘手势调节系统媒体音量。

## 免费账户真机自签

1. 在 Xcode → Settings → Accounts 添加 Apple 账户，确认出现 Personal Team。连接并信任 iPhone，在设备上启用开发者模式。
2. 在仓库根执行 `cp ios/Configs/Local.xcconfig.example ios/Configs/Local.xcconfig`。在副本中取消两条设置的注释，填入个人团队的 Team ID 和自己唯一的反向域名 Bundle ID。此文件已加入 Git 忽略规则。
3. 打开工程，选择 `vvideo` scheme 和该 iPhone。在 Signing & Capabilities 核对自动管理签名与解析出的团队。按 Run 构建并安装，按手机上的系统提示信任开发者。
4. Personal Team 的 provisioning profile 自签发起 **7 天**到期。到期前用同一账户、团队和 Bundle ID 再次 Run，覆盖安装。卸载会清除应用容器，因此保留书签时应直接覆盖。7 天覆盖安装后的数据保留仍需在目标设备实测。[Apple 账户与 Personal Team 限制](https://developer.apple.com/help/account/basics/about-your-developer-account/)

### 使用发布版未签名 IPA 侧载自签

推送 `vX.Y.Z` tag 后，[发布工作流](../.github/workflows/release.yml) 会在 GitHub Releases 附带 `vvideo_<版本>_ios_unsigned.ipa`（不含签名与描述文件，无法直接安装到未越狱 iPhone）。如使用 Sideloadly、AltStore、SideStore 等工具侧载：

1. 下载对应版本的 `vvideo_<版本>_ios_unsigned.ipa`，并在侧载工具中使用自己的 Apple ID 重签安装。
2. 7 天续签或升级时保持同一 Apple ID 与重签后的 Bundle ID 覆盖安装，不要先卸载，以免清除应用容器中的连接设置与浏览书签。
3. 如需在本机直接生成并校验同样的未签名 Release IPA，可从仓库根运行：

```sh
sh scripts/package-ios-unsigned-ipa.sh \
  --version 1.1.8 \
  --build-number 1001008 \
  --output ios/build/vvideo_1.1.8_ios_unsigned.ipa
```

## 构建与测试

从仓库根运行。模拟器与通用设备编译无需 Local.xcconfig。先核对 Xcode 的活动开发目录和已安装的 iOS 18.6 模拟器，下面的设备名称须与本机设备列表相符。如使用 UDID，将 destination 改为 `platform=iOS Simulator,id=<UDID>`。

```sh
xcodebuild -version
swift --version
xcrun simctl list devices available
xcodebuild -resolvePackageDependencies -project ios/vvideo.xcodeproj -scheme vvideo \
  -onlyUsePackageVersionsFromResolvedFile -derivedDataPath ios/build/DerivedData
xcodebuild -list -project ios/vvideo.xcodeproj
swift format lint --strict --parallel --recursive ios/vvideo ios/vvideoTests ios/vvideoUITests \
  ios/Packages/MediaEngine/Sources ios/Packages/MediaEngine/Tests
mkdir -p ios/test-results
xcodebuild test -project ios/vvideo.xcodeproj -scheme vvideo \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro Max,OS=18.6' \
  -derivedDataPath ios/build/DerivedData -onlyUsePackageVersionsFromResolvedFile \
  -resultBundlePath "ios/test-results/vvideo-$(date +%Y%m%d-%H%M%S).xcresult"
(cd ios/Packages/MediaEngine && xcodebuild test -scheme MediaEngine \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro Max,OS=18.6' \
  -derivedDataPath ../../build/DerivedData-MediaEngine)
for configuration in Debug Release; do
  xcodebuild build -project ios/vvideo.xcodeproj -scheme vvideo \
    -configuration "$configuration" -destination 'generic/platform=iOS' \
    -derivedDataPath ios/build/DerivedData -onlyUsePackageVersionsFromResolvedFile CODE_SIGNING_ALLOWED=NO || break
done
```

主工程 `vvideo` scheme 运行应用单测（`vvideoTests`）和 UI 测试（`vvideoUITests`）；本地包 `MediaEngineTests` 在 `ios/Packages/MediaEngine` 下单独执行（也可用 `swift test --package-path ios/Packages/MediaEngine` 跑 macOS 宿主逻辑测试）。UI 测试在回环地址提供合成目录、照片和两秒视频，使用独立的测试偏好及数据目录。包中的真实套接字测试同样需要系统允许在 127.0.0.1 绑定随机端口。真机用 Metal 的呈现回调判断 libmpv 首帧；模拟器 SDK 不提供此回调，模拟器测试会等到新渲染层复用 drawable 且 libmpv 确认视频输出。

## 使用真实 Go 服务的端到端测试

下面的命令从仓库根启动仅监听回环地址的 Go 服务，使用 UI 测试随附的合成图片、H.264 MP4 和 MKV。媒体与索引均放在新建的临时目录。需要 Go、FFmpeg（带 libwebp）、ffprobe、已安装的 iOS 18.6 模拟器，以及空闲的 18187 端口。

```sh
fixture_dir="$(mktemp -d)"
mkdir -p "$fixture_dir/vvideo-ios-e2e/child"
cp ios/vvideoUITests/Fixtures/chart.png "$fixture_dir/vvideo-ios-e2e/photo-1.png"
cp ios/vvideoUITests/Fixtures/chart.png "$fixture_dir/vvideo-ios-e2e/photo-2.png"
cp ios/vvideoUITests/Fixtures/color-bars.mp4 "$fixture_dir/vvideo-ios-e2e/movie-1.mp4"
cp ios/vvideoUITests/Fixtures/color-bars.mkv "$fixture_dir/vvideo-ios-e2e/movie-2.mkv"
touch -t 202601011200 "$fixture_dir/vvideo-ios-e2e/photo-1.png" "$fixture_dir/vvideo-ios-e2e/movie-1.mp4"
touch -t 202601021200 "$fixture_dir/vvideo-ios-e2e/photo-2.png" "$fixture_dir/vvideo-ios-e2e/movie-2.mkv"
cat > "$fixture_dir/config.yaml" <<EOF
server:
  listen: "127.0.0.1"
  port: 18187
auth:
  token: "synthetic"
data: "$fixture_dir/data"
media:
  - "$fixture_dir/vvideo-ios-e2e"
thumbnail:
  path: "$fixture_dir/cache"
scan:
  on_startup: true
EOF
go run ./cmd/vvideo --config "$fixture_dir/config.yaml"
```

首次扫描与缩略图任务完成后，在另一终端从仓库根执行下面的命令。测试从连接表单进入，通过真实服务搜索照片、横向缩放翻页、纵向切换两个视频引擎，并检查清理成功提示。测试结束后，在服务终端按 Ctrl-C。

```sh
TEST_RUNNER_VVIDEO_GO_E2E=1 xcodebuild test -project ios/vvideo.xcodeproj -scheme vvideo \
  -destination 'platform=iOS Simulator,name=iPhone 16 Pro Max,OS=18.6' \
  -only-testing:vvideoUITests/LibraryUITests/testLocalGoService \
  -derivedDataPath ios/build/DerivedData -onlyUsePackageVersionsFromResolvedFile
```

## 真机验收

使用同一套代表性媒体分别测量冷缓存、磁盘命中和邻近预取场景。记录 Release 构建标识、系统版本、刷新率、低电量模式、温度及 NAS 网络条件。用 Instruments 分开采集相册滚动的帧截止超限比例和首帧耗时，覆盖两种引擎、精确 seek、连滑后音画归属、横竖屏与 30 分钟内存变化。还需检查低空间回收、覆盖续签和浏览书签恢复。模拟器测试和通用设备编译不能提供这些真机结果。
