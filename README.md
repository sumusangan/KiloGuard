<div align="center">
  <img src="assets/icons/app_icon_login.png" alt="KiloGuard 图标" width="96" />
  <h1>KiloGuard</h1>
  <p>适用于 Android 和 Windows 的 Kikoeru 音频客户端</p>
  <p>在线与本地播放 · 多标签浏览 · 片段收藏 · 安全模式</p>
  <p>
    <a href="https://github.com/sumusangan/KiloGuard/releases/download/v1.3.1/kiloguard-1.3.1-online-setup.exe">Windows v1.3.1 安装器</a> ·
    <a href="https://github.com/sumusangan/KiloGuard/releases/download/v2.0.0/kiloguard-2.0.0-android.apk">Android v2.0.0 APK</a> ·
    <a href="#安装">ZIP 与安装说明</a> ·
    <a href="#快速开始">快速开始</a> ·
    <a href="#从源码构建">源码构建</a> ·
    <a href="https://github.com/sumusangan/KiloGuard/issues">反馈问题</a>
  </p>
</div>

KiloGuard 是基于 [KikoFlu v3.8.2](https://github.com/pa-jesusf/KikoFlu/tree/v3.8.2) 独立维护的 Android 和 Windows x64 客户端。连接兼容的 Kikoeru 服务后，可以浏览作品、在线播放、保存下载，并按需要隐藏播放信息或绑定音频输出设备。

项目使用 Flutter 构建，按 **GNU GPL 第 3 版**开源。感谢 Meteor-Sage 和上游项目的所有贡献者。KiloGuard 与 KikoFlu、ASMR.ONE 均无官方隶属关系。

## Android 2.0.0

[下载通用 APK](https://github.com/sumusangan/KiloGuard/releases/download/v2.0.0/kiloguard-2.0.0-android.apk) · [校验与源码](https://github.com/sumusangan/KiloGuard/releases/tag/v2.0.0) · [安装、迁移与构建](mobile/README.md) · [隐私说明](mobile/assets/legal/privacy.txt)

支持 Android 7.0 及以上。提供在线播放、下载与离线收听、逐轨续播、收藏与备份、波形、片段循环、均衡器、字幕翻译和安全模式。安卓端内置 Media3 播放支持。

**内部测试版用户请先导出并核实备份。** 正式签名不同，无法覆盖安装同包名测试版。卸载前请另存需要保留的音频，备份文件不含音频。详细步骤见上方迁移说明。

安卓和 Windows 独立发布。仓库的 Latest 入口保留给 Windows 更新器，安卓请使用上方链接。下列安装、快捷键、缓存及构建说明适用于 Windows。

## Windows 功能概览

| 功能 | 说明 |
|---|---|
| 作品浏览 | 浏览、搜索作品，查看评分、发布日期和资源列表 |
| 在线播放 | 播放队列、进度恢复与缓存复用；在服务端支持时进行断点续传 |
| 缓存管理 | 调整缓存容量与闲置期限，按类别或作品清理，减少重复请求 |
| 本地下载 | 将选定资源保存到下载目录，管理已下载作品 |
| 安全模式 | 隐藏封面、标签和字幕，以 RJ 号及文件编号显示相关内容 |
| 声音保护 | 绑定输出设备、手动静音，以及可配置的 Windows 全局静音快捷键 |
| 外观与翻译 | 浅色、深色、跟随系统及多种界面风格；页面可显示原文、译文或双语 |

## v1.3.1 使用提示

- **本地音频库**可添加音频目录，使用本地全文搜索定位曲目。
- **多标签浏览**可同时打开多个页面。切换标签时，当前播放队列保持不变。
- **悬浮迷你播放器**可在主窗口之外控制播放，外观跟随客户端主题。
- **逐轨记忆**会分别保存不同音轨的收听位置。切回之前听过的音轨时，可以接着上次的位置播放。

## 播放工具

点击底部进度条右侧或完整播放器顶部的声波图标。波形在本地文件或完整缓存就绪后由 mpv 在后台生成，不额外下载音频。生成前也可以拖动进度条定位。

- 在「波形与片段」中拖到起点，点「标记 A」，再定位到终点并点「标记 B」。选择「循环播放」或「收藏片段」。再次打开同一音轨即可查看收藏，点击收藏可循环播放。切歌或跳出片段会退出循环。
- 在「均衡器」中选择预设，或调节七个频段。松开滑块后保存设置，选择「原声」关闭均衡器。

## 安装

**Windows x64 用户推荐下载 [在线安装器](https://github.com/sumusangan/KiloGuard/releases/download/v1.3.1/kiloguard-1.3.1-online-setup.exe)**（约 2.5 MiB）。双击后，安装器会从本仓库下载 v1.3.1 客户端并核对 SHA-256。默认安装到当前用户的 `%LOCALAPPDATA%\Programs\KiloGuard`。升级前请先退出旧版。

如果安装器无法联网，可[直接下载客户端 ZIP](https://github.com/sumusangan/KiloGuard/releases/download/v1.3.1/kiloguard-1.3.1-windows-x64.zip)（约 17.8 MiB）。完整解压到可写目录，保留 DLL 和 `data` 文件夹，再运行 `KiloGuard.exe`。两种方式首次播放都需要准备音频组件。

安装器未做代码签名。可在下载目录打开 PowerShell，运行以下命令，将结果与 [sha256.txt](https://github.com/sumusangan/KiloGuard/releases/download/v1.3.1/sha256.txt) 中对应文件的值比较。

```powershell
Get-FileHash .\kiloguard-1.3.1-online-setup.exe -Algorithm SHA256
```

[完整发布页](https://github.com/sumusangan/KiloGuard/releases/tag/v1.3.1) 另提供[项目源码](https://github.com/sumusangan/KiloGuard/releases/download/v1.3.1/kiloguard-1.3.1-source.zip)和[第三方依赖源码与许可材料](https://github.com/sumusangan/KiloGuard/releases/download/v1.3.1/kiloguard-1.3.1-dependency-sources.zip)。

如果系统提示缺少 `VCRUNTIME` 或 `MSVCP` 等运行库，可安装[微软 Visual C++ x64 运行库](https://aka.ms/vs/17/release/vc_redist.x64.exe)后重试。

### 准备音频组件

播放依赖独立的 **libmpv** 组件。客户端发布包不捆绑此组件，提供两种安装方式。

**自动安装：**首次启动时点击「下载安装」，程序会从 [mpv 官方 v0.42.0 发布页](https://github.com/mpv-player/mpv/releases/tag/v0.42.0)下载 Windows x64 LGPL 版，校验压缩包与 DLL 的 SHA-256 后安装到程序目录。下载大小约 **54 MiB**。

**手动或离线安装：**从可信来源取得 Windows x64 版 `libmpv-2.dll`，放到 `KiloGuard.exe` 旁边，再点击「重新检测」或重新启动。自行提供的组件需要兼容 libmpv 客户端 API 2.x。

主要文件的位置如下，实际运行时仍需保留解压得到的其他文件：

```text
kiloguard/
├── KiloGuard.exe
├── libmpv-2.dll
├── *.dll
└── data/
```

更换音频组件前，请完全退出客户端。组件来源、校验值和许可说明见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md)。

## 快速开始

1. **连接服务器。**在登录页选择预设服务器，或填写兼容的 Kikoeru 服务地址。自建服务可填写完整地址，例如 `http://localhost:8888`；无需自行追加 `/api`。
2. **配置连接方式。**需要代理或 Cookie 时，打开登录页的「高级设置」。可先使用「测试连接」检查服务器是否响应。
3. **登录。**使用所选服务提供的账号登录。游客入口依赖服务端演示账号，是否可用由服务器决定。
4. **开始播放。**打开作品详情，在资源列表中选择音轨。需要长期保留的资源可加入下载任务。
5. **按需要调整。**在设置中选择外观、缓存和下载路径；需要隐藏播放信息时启用安全模式，需要固定音频输出时配置声音保护。

连接测试显示的是服务器接口响应时间，可用于比较连接状况，不能直接代表音频下载速度或实际起播时间。

### 代理设置

代理入口位于**登录页 → 高级设置**。新安装默认使用系统代理。

| 模式 | 行为 |
|---|---|
| 直连 | 不经过应用配置的代理 |
| 系统代理 | 跟随操作系统的代理设置 |
| 手动代理 | 使用填写的 HTTP 代理地址 |

手动地址示例：

```text
127.0.0.1:7890
http://127.0.0.1:7890
```

请填写代理软件实际提供的 **HTTP 端口**。手动配置不支持 SOCKS 地址或带用户名、密码的代理 URL。本机及私有 IP 目标直接连接。

## 缓存与下载

**播放缓存**用于复用已经获取的内容、减少重复请求，可能因容量限制、闲置期限或手动清理而被删除。只有完整写入且校验有效的音频缓存，才能用于后续离线重播。

**正式下载**保存到独立的下载目录，适合长期保留资源；缓存清理不删除正式下载文件。可在本地下载页面管理作品，并在下载路径设置中选择保存位置。

断点续传依赖服务端提供可验证的字节区间和资源版本信息。资源发生变化或服务端不支持续传时，可能需要重新获取；不要把尚未完成的缓存当作完整下载文件。

## 安全模式与声音保护

两项功能分别控制屏幕信息与音频输出，可以按需要独立使用。

### 安全模式

开启后隐藏封面、标签、播放字幕及桌面悬浮字幕，以 RJ 号和文件编号代替相关名称。新建播放队列会保留目录中的文件编号，方便与作品详情对应。

- 默认 **F8** 切换名称显示；仅在应用窗口内、且安全模式开启时生效。可改为其他功能键或禁用。
- 按住条目的鼠标右键可临时查看该项，松开后恢复隐藏。
- 系统媒体控制中的标题隐藏可在相关设置中单独配置。

### 声音保护

可绑定指定输出设备。绑定后，设备离线或播放设备发生偏离时会触发静音；确认输出设备后，需要手动解除静音。「跟随系统（不绑定）」不会提供相同的设备绑定保护。

默认全局静音快捷键为 **Ctrl + Shift + M**，可在界面中修改或禁用。再次按下仍保持静音；如出现快捷键冲突，按提示更换组合。

**开启安全模式本身不会自动静音。**需要声音保护时，请同时检查设备绑定和静音状态。

## 常用操作

| 操作 | 方法 |
|---|---|
| 新建、切换、关闭浏览标签 | Ctrl + T、Ctrl + Tab、Ctrl + W |
| 刷新当前页面 | 按 F5，或点击页面刷新按钮 |
| 返回正在播放的作品 | 点击播放条中的作品信息 |
| 查看完整播放器 | 展开底部播放条 |
| 调整页面翻译 | 在页面翻译菜单选择关闭翻译、仅译文或原文与译文 |

页面翻译显示模式在本次运行中生效，重启后恢复原文。在线翻译会将待翻译文本发送至所选服务，请按需要启用。

## 常见问题

### 无法连接或播放加载较慢

先确认服务器地址和账号，再使用登录页的「测试连接」。如果使用代理，检查代理程序是否运行、HTTP 端口是否正确，以及当前代理模式是否符合预期。接口响应快也不代表音频源传输一定快，实际速度还受服务端与网络线路影响。

### 一直停留在音频组件页面

确认 `libmpv-2.dll` 与 EXE 位于同一目录、组件为 Windows x64 版，且满足客户端 API 2.x。自动下载失败时，可按上面的手动安装步骤准备组件。已有组件无法加载时，完全退出客户端后检查组件版本及其运行依赖。

### 为什么缓存过的音轨又需要联网

音轨可能尚未完整缓存，或缓存已被清理。需要稳定保留时，请使用正式下载功能。离线播放已缓存的音轨，也不意味着所有作品页面和在线功能都能离线使用。

### 没有声音

检查播放器音量、系统混音器、当前输出设备，以及声音保护是否处于静音状态。绑定设备离线时，先恢复有效设备，再手动解除静音。

## 从源码构建

### 环境准备

- Windows x64。
- Git 和 **Flutter 3.44.7**；该版本与仓库 Windows 构建工作流一致。
- Visual Studio 或 Build Tools，安装「使用 C++ 的桌面开发」工作负载及所需 MSVC、CMake 和 Windows SDK。
- 支持插件符号链接的 Windows 开发环境。环境配置参见 [Flutter Windows 官方说明](https://docs.flutter.dev/platform-integration/windows/setup)。

首次恢复依赖和构建需要访问 Flutter 软件源、pub.dev 与 GitHub。

### 构建命令

克隆仓库，在项目根目录依次执行：

```powershell
git clone https://github.com/sumusangan/KiloGuard.git
cd KiloGuard
flutter doctor -v
flutter pub get --enforce-lockfile
dart analyze --fatal-infos lib test
flutter test --no-pub
flutter build windows --release --no-pub
```

构建产物位于 `build/windows/x64/runner/Release/`。保留整个目录，准备音频组件后运行其中的 `KiloGuard.exe`。从源码 ZIP 构建时，完整解压后从 `flutter doctor -v` 开始执行。

[Windows 构建工作流](.github/workflows/build-windows.yml)执行依赖恢复、静态分析、测试和 Release 构建，不自动上传客户端。

自行维护分支时，可用以下参数指定更新检查仓库：

```powershell
flutter build windows --release --dart-define=KILOGUARD_REPOSITORY=owner/repo
```

使用空值 `--dart-define=KILOGUARD_REPOSITORY=` 可禁用更新检查。

## 问题反馈与贡献

欢迎通过 [Issues](https://github.com/sumusangan/KiloGuard/issues)报告问题，或提交 Pull Request。

反馈时请附上客户端版本、Windows 版本、操作步骤、预期结果与实际结果；网络问题可补充代理模式和连接测试结果。提交日志或截图前，请移除账号、密码、Cookie、令牌、私人路径以及不希望公开的作品信息。

涉及代码修改时，请运行受影响的测试及静态分析，并保留上游署名与第三方许可声明。

## 许可与致谢

本项目按 [GNU GPL 第 3 版](LICENSE)发布。根目录的 [COPYING.LESSER](COPYING.LESSER) 仅用于说明 Windows 外置音频组件的 LGPLv3 许可，安卓包不包含 mpv。项目来源、署名及修改说明见 [NOTICE](NOTICE)，第三方组件及独立音频组件的许可见 [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) 和 [COPYING.LESSER](COPYING.LESSER)。再分发时请保留相应声明，并提供匹配的源码材料。

感谢 [KikoFlu](https://github.com/pa-jesusf/KikoFlu/tree/v3.8.2)、[Flutter](https://github.com/flutter/flutter)、[mpv](https://github.com/mpv-player/mpv) 及所有相关开源项目和贡献者。

感谢 LINUX DO 社区为开源项目提供交流与分享的空间。 [LINUX DO](https://linux.do/)

连接第三方服务时，请遵守所选服务的使用规则，并仅访问或下载有权使用的内容。
