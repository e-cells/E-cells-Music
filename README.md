<div align="center">

<img src="lib/assets/logo.png" width="128" height="128" alt="易格音乐 Logo" style="border-radius: 24px; box-shadow: 0 8px 24px rgba(0,0,0,0.15);" />

# 易格音乐 (E-Cells Music)

**为车机与移动终端而生的全能音乐播放器 · 懂你的每一首热爱**

[![官网](https://img.shields.io/badge/官网-e--cells.github.io-EC4141?style=for-the-badge&logo=safari&logoColor=white)](https://e-cells.github.io/E-cells-Music/)
[![Release Version](https://img.shields.io/badge/Release-v2.3.0-FF6A00?style=for-the-badge&logo=android)](https://github.com/e-cells/E-cells-Music/releases)
[![Flutter](https://img.shields.io/badge/Flutter-3.x-02569B?style=for-the-badge&logo=flutter)](https://flutter.dev)
[![Engine](https://img.shields.io/badge/Engine-Impeller%20%7C%20Skia-4285F4?style=for-the-badge)](https://flutter.dev)
[![Platform](https://img.shields.io/badge/Platform-Android%20%7C%20Windows%20%7C%20Linux-3DDC84?style=for-the-badge&logo=android)](https://github.com/e-cells/E-cells-Music)
![License](https://img.shields.io/badge/License-GPL--3.0-orange?style=for-the-badge)

<p align="center">
  <a href="https://e-cells.github.io/E-cells-Music/">官网</a> •
  <a href="#-核心亮点">核心亮点</a> •
  <a href="#-软件截图">软件截图</a> •
  <a href="#-功能全景">功能全景</a> •
  <a href="#-下载与安装">下载安装</a> •
  <a href="#-v230-更新日志">更新日志</a> •
  <a href="#-源码构建">源码构建</a> •
  <a href="#-免责声明">免责声明</a>
</p>

</div>

---

## 🚗 项目简介

**易格音乐**是一个专注于**车载中控大屏**与**移动手机/平板**的现代化高保真第三方音乐播放器。基于 Flutter 深度定制与硬件加速渲染，聚合在线双音源、私有 WebDAV 云盘及本地曲库，致力于提供**零干扰、沉浸式、极高兼容性**的安全车载听歌体验。

无论是中控横屏、分屏双拼、老旧车机，还是现代手机竖屏，易格音乐均能自动契合最佳交互视角。

---

## ✨ 核心亮点

<div align="center">

| 🚀 纯净与全能 | 🚘 车机专属优化 | ☁️ 私有网盘互联 |
| :--- | :--- | :--- |
| **酷狗 + 网易云** 双音源秒切<br>标准 / 高品 / 无损音质在线试听<br>多账号扫码登录、VIP 歌单同步 | **专属车机横屏模式**与沉浸动效<br>**SuperLyric** 仪表盘/HUD 歌词广播<br>悬浮桌面歌词、语音助手快捷点歌 | **WebDAV 私有云盘**一键挂载<br>群晖 / QNAP / Alist / 坚果云<br>云端同名 `.lrc` 自动匹配与下架防崩溃 |

| 🏷️ 工业级标签与下载 | 🎨 智能封面三级缓存 | 🎛️ 专业级音效与调音 |
| :--- | :--- | :--- |
| 下载自动内嵌 **ID3v2 / FLAC 封面与歌词**<br>同步生成同名 **`.lrc` 外挂歌词**<br>老车机 U 盘直插 100% 稳定读取 | 内嵌封面解析优先<br>云端高清艺术封面自动匹配<br>内存与磁盘双层 LRU 闪电加载 | **10 段图形均衡器**与低音增强<br>空间虚拟环绕声与无级变速播放<br>**EBU R128** 响度均衡防破音 |

</div>

---

## 📱 软件截图

| 安卓端 · 发现 | 安卓端 · 沉浸播放（深色） | 安卓端 · 全屏歌词（深色） |
| :---: | :---: | :---: |
| <img src="docs/assets/phone-discover.webp" width="220" alt="安卓端发现页" /> | <img src="docs/assets/phone-player-dark.webp" width="220" alt="安卓端沉浸播放页" /> | <img src="docs/assets/phone-lyrics-dark.webp" width="220" alt="安卓端全屏歌词页" /> |

| 桌面端 · 发现音乐 | 桌面端 · 逐字歌词 |
| :---: | :---: |
| <img src="docs/assets/pc-discover.webp" alt="桌面端发现音乐首页" /> | <img src="docs/assets/pc-lyrics.webp" alt="桌面端逐字歌词播放页" /> |

> 更多实机截图、功能介绍与各平台下载请访问 **[官网](https://e-cells.github.io/E-cells-Music/)**。

---

## 🌟 功能全景

### 1. 🚘 全场景交互与感官美学
- **车机沉浸模式**：左侧超大唱片封面磁吸微光、右侧大字号卡拉OK逐行精准滚动歌词，余光即瞥，安全不分心；
- **响应式多端适配**：智能识别车机宽屏、手机横屏双拼双栏（杜绝溢出）、手机竖屏精致毛玻璃与沉浸式黑胶唱机动效；
- **车载悬浮桌面歌词**：深度重构的车载悬浮窗歌词，支持透明度、锁定模式、多行/单行切换与导航避让；
- **系统级车载歌词生态**：支持 **SuperLyric** 系统级广播（配合 Xposed 模块直达仪表盘/HUD），支持车载蓝牙 AVRCP 歌词广播。

### 2. 🎵 双在线音源与账号云同步
- **酷狗音乐音源**：支持微信扫码、酷狗扫码、手机验证码登录；多账号一键切换，独立保存歌单与收藏；
- **网易云音乐音源**：全网海量曲目即搜即播，已全量修复 CDN 鉴权，封面秒级渲染；
- **每日推荐与排行榜**：官方精选榜单、热歌飙升榜、雷达电台个性化推荐。

### 3. ☁️ WebDAV 私有网盘音源
- **自由挂载私藏曲库**：支持标准 WebDAV 协议（群晖 NAS、威联通、Alist、坚果云、自建服务器）；
- **流畅流式在线试听**：无需全量下载即可毫秒级拖动缓冲起播；
- **同名歌词自动侦测**：自动读取网盘同级目录下的同名 `.lrc` 歌词文件；
- **失效防护**：云端文件移动或删除时具备异步容错保护，杜绝因失效曲目导致应用卡死。

### 4. 🏷️ 顶级音频下载与元数据引擎 (v2.3.0 重磅)
- **双重保障机制（Dual-Guarantee Architecture）**：
  - **内嵌元数据**：纯 Dart 跨平台写入 MP3（ID3v2.3 `APIC` 高清封面 + `USLT` 歌词 + 歌曲/歌手/专辑）与 FLAC（Vorbis `LYRICS` + `PICTURE` 封面块）；
  - **同名伴生外挂**：下载音频的同时自动生成同名标准 UTF-8 `.lrc` 歌词文件与 `.jpg` 封面图片文件；
- **车机 U 盘完美兼容**：拷贝至车机本地或 U 盘后，车机自带原生播放器、Poweramp、海贝等 100% 自动秒识别，无需第三方工具刮削；
- **存量歌曲一键补齐**：在「已下载」页面支持**单曲/批量补全标签**，已有歌曲原地一键秒级补齐封面与歌词；
- **文件联动清理**：删除已下载歌曲时自动清理同名 `.lrc` / `.jpg`，保持存储空间整洁。

---

## 📥 下载与安装

前往 [GitHub Releases](https://github.com/e-cells/E-cells-Music/releases) 下载最新发行版：

| 安装包名称 | 渲染引擎 | 适用设备与场景 | 推荐指数 |
| :--- | :---: | :--- | :---: |
| **`*-impeller-arm64.apk`** | **Impeller** | **主流 Android 车机与手机（64 位）**，渲染帧率高、动效极丝滑 | ⭐⭐⭐⭐⭐ |
| **`*-skia-arm64.apk`** | **Skia** | 64 位设备通用，当极少数老 GPU 运行 Impeller 偶发花屏时选用 | ⭐⭐⭐⭐ |
| **`*-skia-arm32.apk`** | **Skia** | **老旧 32 位 Android 车机**（Android 7 ~ 9，1G/2G 内存老中控） | 专用推荐 |

> **💡 安装贴士**：
> 1. 若安装时提示“无法安装”，请核对车机是否为 32 位（老车机请下载 `arm32` 版本）；
> 2. 从 v2.0.0 之前的旧版本跨大版本升级，因签名重构建议先卸载旧版再全新安装。

---

## 📝 v2.3.0 更新日志（对比上一版 v2.2.0）

自 **v2.2.0** 发布以来，易格音乐迎来了架构级的全面进化：

### 🚀 重磅新增
- **[下载] 工业级音频元数据内嵌与伴生引擎**：
  - 下载 MP3 / FLAC 音频时自动内嵌高清封面（APIC / PICTURE）与完整歌词标签（USLT / LYRICS）；
  - 同步生成同名外挂 `.lrc` 歌词文件与 `.jpg` 封面图，解决车载播放器显示空白的行业痛点；
  - 「已下载」页面新增**「补全标签」**入口，支持存量下载歌曲单曲/一键批量补齐封面与歌词；
  - 删除下载音频时自动联动清理同名伴生文件。
- **[音源] WebDAV 私有网盘云端曲库支持**：
  - 支持挂载群晖、威联通、Alist、坚果云等私有网盘；
  - 自动读取网盘同名 `.lrc` 文件与内嵌封面；
  - 增加云端歌曲失效检测与防护机制，彻底修复收藏夹中 WebDAV 歌曲变动导致的卡死问题。
- **[视觉] 车机/横屏/竖屏三端 UI 全场景重构**：
  - 车机专属沉浸式播放面板：左侧磁吸封面、右侧大字号防疲劳卡拉OK歌词；
  - 手机横屏双拼双栏自适应布局，消除所有像素溢出；
  - 手机竖屏沉浸式黑胶唱机视觉与高斯模糊律动背景。
- **[封面] 本地与网盘封面三级智能加载体系**：
  - 本地音频与 WebDAV 音乐全面实现“内嵌解析 > 联网匹配 > 本地/磁盘双缓存”，告别默认音符占位图；
  - 彻底修复网易云 CDN 对移动端请求的 UA 拦截问题，网易云音源封面全部恢复秒开。

### ⚡ 体验优化与修复
- 修复「我的」页面在动态刷新时收藏/本地/下载歌曲统计数字偶尔丢失的问题；
- 优化车载悬浮桌面歌词的触控灵敏度与记忆位置；
- 升级编译构建流水线，全面适配最新 Impeller 渲染引擎。

---

## 🛠️ 源码构建

### 环境准备
- **Flutter SDK**：`^3.11.5`
- **JDK**：`17`
- **Android SDK & NDK**：`API 26 ~ 34`，NDK `28.x`
- **Rust 工具链**（仅在修改 `rust/` 原生引擎时需要，常规构建已内置预编译 so）

### 一键构建 (推荐)
在 Windows 环境下，直接使用工程附带的构建脚本：

```powershell
# 语法: .\build_apk.ps1 [impeller|skia] [release|debug] [arm64|arm32]
# 默认构建推荐的 64 位 Impeller Release 包:
powershell -ExecutionPolicy Bypass -File .\build_apk.ps1 impeller release arm64

# 为老旧车机构建 32 位 Skia Release 包:
powershell -ExecutionPolicy Bypass -File .\build_apk.ps1 skia release arm32
```

构建完成后产物位于：`build\app\outputs\flutter-apk\app-<renderer>-release.apk`。

---

## 🙏 致谢

本项目的诞生与成长离不开开源社区的无私奉献，特向以下项目及作者致以崇高的敬意：

- [时音 APP (shiyin-music)](https://github.com/bamboostrip/shiyin-music) —— 优秀的现代化车机播放器基石（作者 bamboostrip）；
- [kgka_Music_hl](https://github.com/umr-xiaomai/kgka_Music_hl) —— 灵感与底层协议先驱；
- [SuperLyricApi](https://github.com/HChenX/SuperLyricApi) —— 优雅的车载系统级歌词广播解决方案；
- 以及 Flutter / Rust 开源生态中所有杰出的库贡献者。

---

## 📄 免责声明

1. 本项目仅供编程学习、技术研究与车载人机交互探索使用；
2. 播放器涉及的所有音乐、音频流、图片、歌词等版权均归属于原版权方或对应平台；
3. 请于测试体验后 24 小时内自行删除，请支持并购买正版音乐。

---

<div align="center">
  <sub>Made with ❤️ for drivers and music lovers everywhere.</sub>
</div>
