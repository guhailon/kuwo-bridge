# 酷我桥探针 — 注入机制笔记（2026-11-27）

来源：LiveContainer 官方仓库主分支（2026-11-27 clone）：`TweakLoader/TweakLoader.m`、`LiveContainer/LCBootstrap.m`、`LiveContainerSwiftUI` 的 `LCTweaksView.swift` / `LCAppModel.swift` / `LCAppSettingsView.swift` / `LCUtilsExtensions.swift`。目标机 LC 3.8.12 是 nightly，机制自 3.5.0 起未变；截图里的「補丁」页签就是 LCTweaksView，与之一致。

## 注入链（已证实）

1. 装客体时 LC 打补丁：客体可执行文件 `MH_EXECUTE`→`MH_DYLIB`，`__PAGEZERO` 改 `0xFFFFC000`/`0x4000`，注入 `LC_LOAD_DYLIB`（`@loader_path/../../Tweaks/TweakLoader.dylib`）。
2. 启动客体前，LCBootstrap 设环境变量 `LC_GLOBAL_TWEAKS_FOLDER`＝LC `Documents/Tweaks`（共享包则为 App Group 下 `LiveContainer/Tweaks`），并确保该目录有 `TweakLoader.dylib` 软链指向 LC 自带的 `Frameworks/TweakLoader.dylib`。
3. TweakLoader 构造器：读环境变量后 unset；若 `LCAppInfo.plist` 的 `dontInjectTweakLoader` 为真则跳过；先 dlopen LC 包内 `Frameworks/CydiaSubstrate.framework`；再用 `dlopen(RTLD_LAZY|RTLD_GLOBAL)` 加载全局 Tweaks 目录下所有 `.dylib`/`.framework`（跳过自身与 `.disabled`）；最后递归加载客体所选文件夹（`LCAppInfo.plist` 的 `LCTweakFolder`）。
4. 普通 dylib 只要带 `__attribute__((constructor))` 就会被执行，不需要 CydiaSubstrate、不需要 hook。加载失败会在屏幕上弹提示框，所以失败是可见的。

## 只进酷我（两层）

- 放专属子文件夹 `Tweaks/KuwoBridge/`，在酷我客体的设置里「tweak folder」选 KuwoBridge（写进 `LCAppInfo.plist` 的 `LCTweakFolder`），TweakLoader 只在启动酷我时加载它。放全局 Tweaks 目录会进所有客体，绝不能放。
- dylib 内再加 bundle id 前缀检查（`com.yeelion.kwplayer`），双保险。

## 签名（iOS 27 走 JIT-less）

- 启动客体前，LC 用内置 ZSign 以 LC 自己的 SideStore 证书重签所选 tweak 文件夹 + 全局文件夹（`LCAppModel`，`signTweaks`；签名无效才重签）。导入 tweak 时 LC 还会补两条 rpath（`@executable_path/../../Tweaks`、`@loader_path`）。所以云端构建的 dylib 不用带签名，LC 启动时自己签。
- CydiaSubstrate 若缺失只会记错并弹提示，不阻断 tweak 加载；且我们的 dylib 不链接它。

## 给 dylib 的约束

- 构造器里只做 bundle id 检查 + 起 GCD 定时器，不要碰 UIKit；轮询读 `[MPNowPlayingInfoCenter defaultCenter].nowPlayingInfo`。
- 写快照用 `LC_HOME_PATH` 环境变量 + `Documents`（LCProbe T4 已证实跨客体可见），没有该变量时退回自家 Documents 并在日志注明。
- 仍未知、由探针验证：酷我自己进程里 nowPlayingInfo 读不读得到。机制只保证进得去进程，读不读得到是探针要测的。
