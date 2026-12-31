# 易格音乐 Windows 桌面端 (Go 轻量架构)

基于 **Go (纯 Go 零 CGO)** + **Win32 原生集成** + **极简内嵌前端 (Preact + TypeScript)** 构建的 Windows 轻量级音乐客户端，完整移植 Android 端全部核心能力。

## 核心特性
- **全版本 Windows 适配**：使用 **Go 1.20.14** 工具链零 CGO 编译，原生适配 **Windows 7 SP1 ~ Windows 11**；支持 `x86 (32位)`、`x64 (64位)`、`ARM64` 全量三架构。
- **极小体积**：不捆绑 Electron/Chromium 与 15MB+ 的 `libmpv/ffmpeg`，单 exe 仅约 **9~12 MB**，便携压缩包约 **4~6 MB**；Win10/11 直接复用系统 WebView2，Win7 自动检测 WebView2 v109 并支持一键降级无框浏览器应用模式。
- **中式经典桌面布局**：参考网易云音乐 / 酷狗音乐经典三段式布局，默认**网易云经典红（浅/深双模）**，内置**酷狗清凉蓝**与**易格活力橙**一键换肤。
- **安卓全量功能移植**：
  - 酷狗全加密协议（微信扫码 / 酷狗扫码 / 手机验证码 / 多账号切换 / 概念版每日自动领 VIP）
  - 酷狗 + 网易云双音源搜索与网易云/QQ 外部歌单导入
  - 纯 Go 音频解码（MP3 / FLAC / OGG / WAV + Win7+ Media Foundation 解码 AAC/M4A）
  - 纯 Go 实时 DSP 音效引擎（10 段 EQ 16 预设 + 6 套命名音效档案 + 低音增强 + 3D 环绕 + WSOLA 无级变速 + EBU R128 响度均衡）
  - 独立 Win32 GDI+ 透明穿透悬浮桌面歌词 + 系统托盘 + 全局媒体快捷键
  - WebDAV 私有云盘、本地音乐扫描、下载队列 + 纯 Go ID3v2.3/FLAC 内嵌标签与 `.lrc`/`.jpg` 伴生文件生成及批量补全标签
  - WASAPI 系统内录 / 麦克风听歌识曲、MV 原生硬解播放、评论区、历史与统计、GitHub Releases 更新检查

## 一键构建三架构
```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\build_windows.ps1
```
产物位于 `windows-app\dist\`。
