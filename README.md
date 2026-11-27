# KuwoBridge 0.1.0

最小 LiveContainer 探针 dylib：验证**酷我音乐自己进程里能不能读到自己的 `nowPlayingInfo`**。

## 它做什么

- 注入酷我音乐客体（`com.yeelion.kwplayer…`）后，每 2 秒读一次
  `[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo`（歌名 / 歌手 /
  专辑 / 时长 / 已播时间 / 播放速率）。
- 每次结果写 JSON 快照 `KuwoBridgeSnapshot.json`（覆盖写），同时往
  `KuwoBridge.log` 追加一行日志（含 nil 的情况也记）。
- 两个文件都在共享目录 `LC_HOME_PATH/Documents/`（与 LCProbe 同一个，
  跨客体可见）；没有该变量时退回自家 Documents 并在日志里注明。

## 它不做什么

- 不 hook、不 swizzle 酷我的任何方法；不用 MediaRemote；不用私有权限；不联网。
- 只链接 Foundation + MediaPlayer（`MPNowPlayingInfoCenter` 是公开框架）。
- 构造器里只做 bundle id 检查 + 起 GCD 定时器，不碰 UIKit。
- bundle id 前缀不是 `com.yeelion.kwplayer` 就什么都不做（防止注进别的客体时捣乱），只记一行日志。

## 机制

注入链与签名方式见 `KUWO_BRIDGE_MECHANISM.md`（LiveContainer 官方仓库调研笔记）：
TweakLoader 加载所选 tweak 文件夹下的 dylib，`__attribute__((constructor))`
即执行；LC 启动客体前用自己的证书重签 tweak，云端构建的 dylib 不用带签名。

## 构建

推代码即触发 GitHub Actions（macOS 云构建，`xcodebuild build`，
`CODE_SIGNING_ALLOWED=NO`），产物是单个未签名的 `KuwoBridge.dylib`
（arm64，iOS 部署目标 16.0），在 run 的 Artifacts 里下载。

## 安装（给用户）

见仓库外的安装步骤（随 dylib 一起发）：在 LC「補丁」页签里建
`KuwoBridge` 文件夹、导入 dylib、在酷我客体设置里把 tweak folder
选成 `KuwoBridge`、开酷我放歌、导出 `KuwoBridge.log` 与快照。

## License

MIT — see `LICENSE`.
