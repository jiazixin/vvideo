<p align="center"><img src="docs/assets/logo.svg" width="96" height="96" alt="vvideo logo"></p>

<h1 align="center">vvideo</h1>

<p align="center">
  A self-hosted media server for Linux/NAS and a native Android app for browsing and playing a folder-organized photo and video library.
</p>

<p align="center">
  <a href="https://github.com/jiazixin/vvideo/actions/workflows/ci.yml"><img src="https://github.com/jiazixin/vvideo/actions/workflows/ci.yml/badge.svg?branch=main" alt="CI"></a>
  <img src="https://img.shields.io/github/go-mod/go-version/jiazixin/vvideo?logo=go&logoColor=white" alt="Go version">
  <img src="https://img.shields.io/badge/platform-Linux%20%7C%20Android-4c8b3f" alt="Linux | Android">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0--or--later-blue" alt="License: GPL-3.0-or-later"></a>
</p>

<p align="center">
  <a href="README.md">简体中文</a> · <b>English</b>
</p>

---

vvideo indexes an existing media library where it already lives. A Go service scans your folders, extracts metadata and covers, and serves the original bytes over HTTP. A Kotlin/Jetpack Compose app shows each folder as an album feed and plays videos full screen with a vertical swipe between them. Originals stay read-only: there is no transcoding, renaming or moving of files.

<p align="center">
  <img src="docs/assets/mockups/01-home-libraries.png" width="200" alt="Home screen mockup">
  <img src="docs/assets/mockups/02-folder-album-feed.png" width="200" alt="Folder album feed mockup">
  <img src="docs/assets/mockups/06-player-controls.png" width="200" alt="Player mockup">
</p>
<p align="center"><sub>Design mockups with placeholder images. See <a href="docs/assets/mockups/">all mockups</a>.</sub></p>

## Project status

**First release, partially accepted.** The server and app are implemented and tested on synthetic media and on a real phone (iQOO 12 Pro). Not yet verified: a full real library on a NAS, every codec/container combination, and a persistent production deployment. After the final layout fix on 2026-11-01, all three warm-album rounds at 120 Hz met the 1% deadline-overrun target; actual 144 Hz, NAS and Wi-Fi conditions remain unverified. The [acceptance record](docs/ACCEPTANCE.md) lists what was measured, on which build, and the known limitations.

The Go server, Android app and [personal self-signed iOS client](ios/README.md) use the home network and original media. iOS device acceptance is pending. Public internet service, transcoding, App Store distribution and recommendations are outside the project scope.

## Features

**Server (Go, Linux/NAS)**

- Streaming, batched scans of large folder trees. A failed or offline scan keeps the previous index, and a file is only treated as deleted after two consecutive complete, healthy scans.
- SQLite in WAL mode with one writer and four read-only connections; the database lives on local disk while media may sit on a network mount.
- Durable background jobs: fast in-process Go metadata parsing for common images (`ffprobe` for videos and fallback), one WebP cover per video, and server-composed 4-tile directory collage covers, with bounded concurrency and a disk-budgeted LRU cover cache. Scans, probes and covers keep running during playback, limited by their worker counts.
- Global sorting by capture time, modification time or name, with cursor paging and stable anchors so clients can restore a position deep inside a folder. Name search covers a folder's whole subtree (using an SQLite FTS5 trigram index for valid UTF-8 queries of 3+ characters, falling back to an indexed scan for shorter queries) with bounded results.
- Bearer-token API with HTTP Range, ETag and per-version checks, so a client never mixes bytes from an old and a new version of a file. Optional index hints let the client prefetch the MP4 `moov`, the MKV/WebM Cues and the TS duration tail at their original offsets.
- Scheduled scans (cron), strict configuration validation, structured logs and graceful shutdown.

**Android app (Kotlin, Compose, Media3)**

- Folder navigation with ten-item albums laid out like Telegram channel albums (ported from Telegram for Android), and per-folder sort and position that survive app restarts.
- Libraries, subfolders and folder search results use two-column cards. Each cover combines up to four of the newest direct photos or videos on the server. Folders without eligible media show a folder icon.
- Name search across the open folder and all its subfolders, from a search box at the top of the folder page.
- A vertical video feed driven by a single reused Media3 player, a versioned byte cache and bounded, cancellable prefetch of the next video.
- Full-screen photos with zoom and horizontal paging; media details show where the sort time came from.
- Media cache budgets of 1, 5 or 10 GB (decimal), separate from RAM buffering. Clearing the cache keeps settings and browsing positions.
- Light and dark themes, high-refresh-rate scrolling, centered 15-second seek/play-pause controls, and playback gestures: double-tap ±15 s seek, hold for 2× speed, and vertical swipes on the left or right edge for brightness or volume.

The library size this was designed for (about 130,000 videos and 380,000 images) is the owner's estimate, not a measured count. Scale tests used a 510,000-row synthetic database, which is separate from indexing real media.

## Architecture

```text
Android app ──HTTP (Bearer token)──▶ Go service ──▶ SQLite (index, jobs)
  Compose UI                           │  scanner ─▶ read-only media folders
  Media3 player ◀── Range bytes ───────┤  ffprobe / FFmpeg ─▶ cover cache
  disk cache (1/5/10 GB)               └  REST API /api
```

[docs/DESIGN.md](docs/DESIGN.md) describes the product behavior and performance targets, and [docs/IMPLEMENTATION.md](docs/IMPLEMENTATION.md) the server's scan, storage and performance rules.

## Repository layout

```text
.
├── .github/workflows/  CI and release workflows
├── cmd/vvideo/         server entry point (flags, logging, startup, shutdown)
├── internal/           server packages
│   ├── app/            storage, workers, HTTP API and Range responses
│   ├── config/         strict configuration loader
│   ├── jobs/           durable job queue and playback-activity tracker
│   ├── library/        published index: directories, media, paging, album anchors
│   ├── mediafs/        descriptor-relative, read-only file access and mount identity
│   ├── probe/          ffprobe and EXIF metadata
│   ├── scanner/        two-pass directory observation and publication
│   ├── storage/        SQLite ownership, connections and schema
│   ├── streaming/      original container index ranges
│   ├── thumbnail/      cover generation and LRU cache
│   └── timefmt/        UTC millisecond wire timestamps
├── tests/              cross-package Go integration tests
├── configs/            configuration example (local copies are git-ignored)
├── deploy/             systemd unit
├── scripts/            device measurement and synthetic-media tools
├── android/            Android Gradle project (:app, :core:media, :benchmark)
├── ios/                Native iOS app, Xcode project and MediaEngine package
└── docs/               design, API, deployment, decisions, plans and acceptance records
```

Directory rules are in [目录规范.md](目录规范.md) (Go), [安卓目录规范.md](安卓目录规范.md) (Android) and the [project layout decision](docs/decisions/2026-10-08-project-layout.md), which also lists the project's documented exceptions. [iOS directory rules](iOS目录规范.md) and [Swift conventions](iOS代码规范.md) apply to the native client.

## Getting started

### Requirements

| Component | Version |
| --- | --- |
| Go | **1.27.4** or newer, as declared in [go.mod](go.mod) |
| FFmpeg | `ffmpeg` and `ffprobe` on `PATH`; `ffmpeg` must include the `libwebp` encoder |
| JDK (Android) | 21 |
| Android SDK | Platform 36 and Build-Tools 35.0.0; devices running Android 9 (API 28) or later |

Check FFmpeg with `ffmpeg -hide_banner -encoders | grep libwebp`. Debian and Ubuntu's `ffmpeg` package includes it; the current Homebrew `ffmpeg` does not.

For HEIC/HEIF photos (such as tiled iPhone photos) the server reads size, rotation and capture time from the file's own metadata, whatever the FFmpeg version; making their covers needs FFmpeg 7.1 or later (earlier versions either read only the first 512×512 tile, so the cover shows one corner, or cannot decode the file, and the cover is marked failed).

### Download a release

Pushing a `vX.Y.Z` tag makes the [release workflow](.github/workflows/release.yml) publish to [Releases](https://github.com/jiazixin/vvideo/releases):

- `vvideo_<version>_linux_amd64.tar.gz` and `vvideo_<version>_linux_arm64.tar.gz` contain only the `vvideo` server binary, `config.example.yaml`, and `LICENSE`, all at the archive root. After extraction, copy the example to `config.local.yaml`, set the media paths and a private token, then run `./vvideo --config ./config.local.yaml`. The server still needs FFmpeg as listed above.
- `vvideo_<version>_android.apk`: the release-signed Android app. Its signature differs from local debug, profile and device builds, so a phone with a development build installed must uninstall it first, which deletes the app's bookmarks and settings.
- `vvideo_<version>_ios_unsigned.ipa`: an **unsigned** iOS Release bundle (no certificate, provisioning profile or personal team ID). It cannot be installed directly; re-sign it with your own Apple ID using a sideloading tool such as Sideloadly, AltStore or SideStore (with 7-day renewals). See [ios/README.md](ios/README.md).
- `checksums.txt`: SHA-256 checksums of the files above.

### Run the server

```sh
go mod download
go build -trimpath -o bin/vvideo ./cmd/vvideo
cp configs/config.example.yaml configs/config.local.yaml
# Edit media paths and set a private, non-empty auth.token.
chmod 600 configs/config.local.yaml
bin/vvideo --config configs/config.local.yaml
```

Put the SQLite data directory on the server's local disk, not on SMB/NFS; media folders may be network mounts. For a release build, stamp the version with `-ldflags "-X main.version=v1.0.0"`; otherwise `--version` reports the version Go derives from Git, printed like `vvideo v1.0.0 (revision=0123456789ab)`.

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

The exit status is 0 on success, `--help` or `--version` (both print to stdout without reading configuration); 2 for a command-line error; and 1 when the service cannot start or fails. Command-line errors are written to stderr as `vvideo: <error>` followed by a line `Run 'vvideo --help' for usage.`; configuration errors (including the file and line) and an unopenable log file are written as one line `vvideo: config: <error>` or `vvideo: log: <error>`. Error text is English, and a setting's error starts with its field path, for example `vvideo: config: server.port: must be an integer between 1 and 65535`. Once logging is set up, a failed start logs one `service_failed` event naming the cause, for example a missing `ffmpeg`/`ffprobe`, an FFmpeg build without `libwebp`, a database already locked by another process, or a port already in use. SIGTERM cancels background work: in-flight HTTP requests get up to 10 more seconds, after which connections still open (such as a stream to a client that stopped reading) are closed; the whole stop takes at most 30 seconds.

### Build and install the Android app

The Gradle Wrapper pins Gradle 8.14.7. The [version catalog](android/gradle/libs.versions.toml) pins AGP 8.13.2, Kotlin 2.4.21, D8/R8 9.1.57 for Kotlin 2.4 support, Media3 1.8.1, and the other dependencies. Set `ANDROID_HOME` or an ignored `android/local.properties`.

```sh
android/gradlew -p android :app:assembleDebug
adb install -r android/app/build/outputs/apk/debug/app-debug.apk
```

Open Connection Settings in the app, choose the protocol (HTTP or HTTPS), and enter the server host (for example `192.168.1.10`), port (for example `8080`) and token. HTTP and HTTPS are both accepted for any host. Plain HTTP does not encrypt the connection: anyone on the same network can read the token and the media.

Tokens are stored encrypted with an Android Keystore AES/GCM key. This change retains no old API or plaintext-token compatibility path; upgrading an older development build requires entering the token again.

Build variants, device tests and performance measurement are described in [android/README.md](android/README.md).

## Configuration

[configs/config.example.yaml](configs/config.example.yaml) lists every supported field. Only `auth.token` and a nonempty `media` list are required; everything else has a default. Configuration is read once at startup, so changes need a restart.

**Choosing the file.** `-c`/`--config` (also `--config=<file>`; naming different files is a command-line error) takes precedence over `CONFIG_FILE`, which takes precedence over `configs/config.local.yaml` in the working directory. Relative selections resolve against the working directory. A `CONFIG_FILE` that is set but empty or blank fails with `CONFIG_FILE is set but empty` (exit status 1). An explicitly selected file that is empty, missing, unreadable or invalid is an error; only the implicit default may be absent, in which case environment variables must supply the required settings.

**Precedence and environment variables.** `VVIDEO_*` environment variables override the YAML file, which overrides the defaults. A variable name is `VVIDEO_` plus the uppercase field path with `__` between levels, for example `VVIDEO_AUTH__TOKEN` or `VVIDEO_THUMBNAIL__PATH`. `VVIDEO_MEDIA` and `VVIDEO_IGNORE` replace the whole list with a JSON string array such as `["/mnt/media1"]`. Unknown or legacy fields, duplicate keys, YAML aliases and tags, wrong types and empty required values are rejected, as are `VVIDEO_*` variables that match no field (including names in the wrong case). There is no `.env` loading and no variable interpolation in YAML.

| Setting | Meaning | Default |
| --- | --- | --- |
| `server.listen` | Host name or IP address without a port; write IPv6 as `::` | `0.0.0.0` |
| `server.port` | TCP port, 1–65535 | `8080` |
| `auth.token` | Bearer token clients must send: 1–4096 visible ASCII characters, no spaces | required |
| `data` | Data directory holding `data.sqlite` and the `.scan-tmp/` staging area | `data` |
| `media` | Media roots; they must not overlap | required |
| `ignore` | Exact files or directory subtrees inside a media root, not globs | none |
| `scan.cron` | Five-field cron with optional `CRON_TZ=`; empty disables periodic scans (manual scans remain available) | `0 */6 * * *` |
| `scan.on_startup` | Scan once at startup; use a YAML boolean or the exact environment value `true` or `false` | `true` |
| `workers.probe` | Concurrent `ffprobe` jobs | `2` |
| `thumbnail.path` | Cover cache directory | `cache` |
| `thumbnail.max_size` | Cover cache budget, with unit `MB`, `GB`, `MiB` or `GiB` | `30GB` |
| `workers.thumbnail` | Concurrent FFmpeg cover jobs, shared by foreground and background requests | `2` |
| `thumbnail.percent` | Position of the cover frame as a percentage of the duration, in `[0, 100)` | `10` |
| `log.level` / `log.format` | `debug`, `info`, `warn` or `error` / `json` or `text` | `info` / `json` |
| `log.file` | Empty writes to stdout; a file path selects append-only logging. Whitespace alone is invalid. | `""` |

All relative paths resolve against the working directory, including paths in YAML. When upgrading, check that each path still points to the intended directory. The data and thumbnail directories must be disjoint. Both directories and any log file must stay outside the media roots. Each worker setting accepts integers from 1 to 32. Scans use up to four concurrent file attribute reads, and each cover job uses one decode thread. Log files are appended to and never rotated, so use logrotate with `copytruncate`. While covers are being generated, a `thumbnail_progress` event every five minutes reports progress, throughput and an ETA; an idle queue logs nothing.

Libraries keep their IDs across restarts and reordering. Changing a root's path creates a new library, and removing a root stops managing it without touching the files. Timeouts, retry limits, page sizes and other resource policies are built in; see the [design](docs/DESIGN.md) and the [HTTP API](docs/API.md).

## Deployment

[deploy/vvideo.service](deploy/vvideo.service) is a hardened systemd unit for a binary in `/opt/vvideo` running as a `vvideo` service account. Before installing it:

1. Create the account and the writable `/opt/vvideo/data` and `/opt/vvideo/cache` directories, and install the binary and `configs/config.local.yaml`.
2. Adjust paths and the account to your system. The unit only allows writes to `data/` and `cache/`; when `log.file` is set, add the log directory to `ReadWritePaths` (or keep the default stdout, which goes to journald). Keep read access to the media mounts.
3. Install it as `/etc/systemd/system/vvideo.service`, then run `systemctl daemon-reload` and `systemctl enable --now vvideo`.

Mount media read-only where possible. The service writes its data directory, cover cache and any configured log file. A lock prevents a second process from opening the same database.

**Backups and state.** Back up the private configuration and a consistent snapshot of `data/data.sqlite` (stop the service, or use SQLite's online backup). The cover cache and scan staging area can be rebuilt. Before the first stable release there are no schema migrations: if a new build reports a schema version mismatch, stop the service, delete the data directory and let it reindex. Media files are never affected.

## Development

```sh
gofmt -l . && go vet ./...
go test ./...
android/gradlew -p android :app:testDebugUnitTest :core:media:testDebugUnitTest :app:lintDebug :core:media:lintDebug
```

[GitHub Actions CI](.github/workflows/ci.yml) runs on every push to `main` and every pull request: module verification, `tidy -diff`, `gofmt`, `goimports`, `go vet` (both Linux targets and macOS), Staticcheck, `go test -race`, govulncheck and Linux amd64/arm64 cross-builds for the server; ktlint, unit tests, zero-warning lint, debug/profile/release builds, and compilation of device-test and benchmark APKs for Android; and `swift format lint --strict`, locked `Package.resolved` dependency resolution, `vvideoTests` and `MediaEngine` simulator unit tests, unsigned device Debug build, and unsigned Release IPA archive verification on `macos-26` for iOS. CI also checks the release configuration with a GoReleaser snapshot. Pushing a `vX.Y.Z` tag runs the [release workflow](.github/workflows/release.yml), which signs the APK with the key stored in the repository secrets, builds and verifies the unsigned iOS IPA in parallel, and publishes the server archives, APK, unsigned IPA and checksums with GoReleaser; see [release signing](android/README.md#release-signing) and [ios/README.md](ios/README.md). UI tests, device tests and performance measurements are not run in CI.

`scripts/generate-media.py <dir>` creates a small synthetic library (H.264, HEVC and AV1 in MP4, MKV, TS and MOV, plus photos) for local testing. Never commit real media, tokens or server addresses.

See [CONTRIBUTING](docs/CONTRIBUTING.md) for the workflow, code style and checks expected in a pull request. Contributors using AI agents should also follow [AGENTS.md](AGENTS.md).

### Code exceptions

| Rule | Practice | Reason | Scope | Revisit when |
| --- | --- | --- | --- | --- |
| [Go代码规范.md](Go代码规范.md) §7: `config.Source` has only `Path`, `Explicit`, `WorkDir` and `LookupEnv` | An extra `Environ []string` (`os.Environ()` in production) is used only for its names, to reject `VVIDEO_*` variables that match no field; values still come only from `LookupEnv` | `LookupEnv` cannot list variables, and rejecting misspelt or retired variables is part of the existing configuration contract (see Configuration) | `internal/config`, `cmd/vvideo` | Unknown `VVIDEO_*` variables are no longer rejected, or the convention gains a way to list them |
| [Go代码规范.md](Go代码规范.md) §2: singular package names | Keep `internal/jobs` and the cross-package `tests` directory | The existing [project layout decision](docs/decisions/2026-10-08-project-layout.md) assigns these directories; package names match their directories | Go queue and cross-package tests | The project layout changes |
| [Go代码规范.md](Go代码规范.md) §6: `os.OpenRoot` | Pinned directory descriptors, component-by-component `openat` / `O_NOFOLLOW`, and `filepath.IsLocal` | The [design](docs/DESIGN.md) forbids following even in-root media symlinks; local Go 1.27.4 `go doc os.Root` confirms that Root follows in-root links | `internal/mediafs`, Linux target and Darwin test adapter | The standard library provides equivalent no-follow and directory identity guarantees |
| [Go代码规范.md](Go代码规范.md) §8: business-only Store API and two-argument Write | Controlled Query/QueryRow/BeginRead and `Write(ctx, rows, fn)`, with private connection fields; domain packages own business SQL | The [implementation rules](docs/IMPLEMENTATION.md) explicitly exclude media business SQL from storage and require row/transaction metrics; all primary writes still use one writer | `internal/storage` and domain callers | Database boundaries or performance metrics change |
| [Go代码规范.md](Go代码规范.md) §7: stored time format | SQLite uses UTC Unix nanoseconds and integer sort keys; HTTP times use UTC millisecond RFC 3339 | [Version guards](docs/IMPLEMENTATION.md) retain filesystem precision, and pagination uses indexed ranges; wire precision must not reduce fingerprint precision | Internal index, job times and version guards; API format unchanged | Filesystem precision, storage or cursor design changes |
| [Go代码规范.md](Go代码规范.md) §6: no-store throughout `/api/` | JSON and errors use no-store; successful versioned media/covers use private, immutable caching | The [design](docs/DESIGN.md) requires cache reuse; [API](docs/API.md) version keys and ETags prevent mixing bytes | Successful bytes/thumbnail binary responses only | Immutable version keys are removed or unversioned media is introduced |

## Documentation

| Document | Contents |
| --- | --- |
| [docs/DESIGN.md](docs/DESIGN.md) | Product behavior and performance targets (Chinese) |
| [docs/IMPLEMENTATION.md](docs/IMPLEMENTATION.md) | Server scan, storage and performance rules PERF-01 to PERF-12 (Chinese) |
| [docs/API.md](docs/API.md) | HTTP API and error codes (Chinese) |
| [docs/DEPLOYMENT.md](docs/DEPLOYMENT.md) | Deployment record of the test machine (Chinese) |
| [docs/ACCEPTANCE.md](docs/ACCEPTANCE.md) | What was measured and verified, with limitations (Chinese) |
| [docs/decisions/](docs/decisions/) and [docs/plans/](docs/plans/) | Design decisions and implementation plans |
| [android/README.md](android/README.md) | Android build variants, device tests and measurement |

## Security

The API is designed for a trusted home network. Use a long random token, restrict the listening address and firewall to your LAN, and use HTTPS (for example behind a reverse proxy) if the network is not trusted. To report a vulnerability, follow [docs/SECURITY.md](docs/SECURITY.md); please do not open a public issue.

## License

Copyright 2026 jzx. Licensed under the [GNU General Public License v3.0 or later](LICENSE).

The Android album layout is ported from [Telegram for Android](https://github.com/DrKLO/Telegram) (GPL-2.0-or-later); see [NOTICE](NOTICE). vvideo is not affiliated with Telegram.
