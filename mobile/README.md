# KiloGuard Android 2.0.0

[下载通用 APK](https://github.com/sumusangan/KiloGuard/releases/download/v2.0.0/kiloguard-2.0.0-android.apk) · [发布文件和校验值](https://github.com/sumusangan/KiloGuard/releases/tag/v2.0.0) · [隐私说明](assets/legal/privacy.txt) · [依赖与许可](assets/legal/native.txt)

支持 Android 7.0（API 24）及以上，通用包包含 arm64-v8a、armeabi-v7a、x86_64。应用 ID 为 `io.github.sumusangan.kiloguard`，版本代码 20018。音频由 AndroidX Media3 播放，无需下载 Windows 的 mpv 组件。

## 安装和迁移

从本仓库下载 APK，用系统安装器打开。按需仅为当前来源允许安装，安装后可撤销授权。首次打开先核对服务器和隐私说明，再选择游客或账号登录。也可以从登录页进入本机下载。仅使用自己可信的服务和有权访问的内容。

**从内部测试版迁移前请先导出备份。** 测试签名和正式签名不同，同包名无法直接覆盖。在原应用“备份与恢复”中导出文件到应用目录外，确认文件已保存并另存需要保留的下载后，再卸载旧测试版。安装正式版，连接同一服务并使用相同账号或游客身份，选择备份合并。备份含收藏、列表、进度和片段，不含音频、历史、译文和设置。卸载会清除应用私有文件。独立的 KG Beta Silent 不属于正式包。

正式签名证书 SHA-256

```text
9E8AE2A0C43F1E2B1A087A8031C90F0D728A89244445635192EEFC6AA240F992
```

使用 Android SDK 的 `apksigner verify --verbose --print-certs kiloguard-2.0.0-android.apk` 核对证书。APK 文件的 SHA-256 另见发布页，二者用途不同。

## 使用

- 浏览、搜索和收藏作品，整理播放列表，保存逐轨进度、片段与 A–B 循环。
- 在播放器调整倍速、定时、均衡器和循环方式，查看波形、字幕及可选译文。翻译会将所需文字发送给 Google。
- 下载管理支持暂停、恢复和离线播放。在线播放缓存与离线文件分开管理。
- 默认安全模式隐藏敏感标题并检查耳机路由。无法确认设备时可能暂停。先用低音量确认实际输出，勿将安全模式当作绝对防外放保证。
- 可在个性化设置调整主题、布局和播放按钮。后台播放受系统省电和音频焦点策略影响。

## 自行构建

安卓工程在仓库的 `mobile` 目录，与根目录 Windows 工程独立。使用 Flutter 3.44.7、JDK 17 或兼容版本、Android SDK 36 和 Build Tools 36.0.0。先执行 `flutter doctor -v` 并配置 Android 工具链。下列命令从仓库根目录开始，单独下载安卓源码包时直接进入其中的 mobile 目录。

```sh
cd mobile
flutter pub get --enforce-lockfile
flutter build apk --release --no-pub
```

未签名产物在 `build/app/outputs/apk/release/app-release-unsigned.apk`。如需本机调试，可用 `flutter run`。自行分发请用自己的密钥，切勿提交私钥和口令。签名示例使用 Android SDK Build Tools，密钥由维护者自行保管。

```sh
zipalign -P 16 -f 4 build/app/outputs/apk/release/app-release-unsigned.apk aligned.apk
apksigner sign --ks release.p12 --out signed.apk aligned.apk
apksigner verify --verbose --print-certs signed.apk
```

## 开源与反馈

KiloGuard 基于 [KikoFlu v3.8.2](https://github.com/pa-jesusf/KikoFlu/tree/v3.8.2) 发展，安卓工程由 KiloGuard 贡献者独立维护。2026-12-30 发布安卓 2.0.0，修改范围包括移动界面、播放、隐私、存储和下载。感谢上游作者、贡献者及 [LINUX DO](https://linux.do/) 社区。

应用按 [GPLv3](assets/legal/gpl-3.txt) 发布，不提供担保。修改的 [just_audio 0.10.6](third_party/just_audio) 保留 [MIT 许可](third_party/just_audio/LICENSE)。[Apache 2.0](assets/legal/apache-2.txt) 和 [MPL 2.0](assets/legal/mpl-2.txt) 适用范围见[运行时声明](assets/legal/native.txt)。Flutter 及其组件的许可可从登录页“开源许可”查看。发布页提供对应源码、依赖材料和校验清单。反馈时请勿附带令牌、账号、签名链接、备份或私人路径。
