<div align="center">

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/screenshots/icon-dark.png">
  <source media="(prefers-color-scheme: light)" srcset="docs/screenshots/icon-light.png">
  <img src="docs/screenshots/icon-light.png" width="128" height="128" alt="NeoMusic 图标">
</picture>

# NeoMusic

**为 iPhone（与 iPad）打造的第三方音乐客户端**

Apple 原生交互 · 落雪音乐源播放 · 本地与在线歌单 · 沉浸歌词与桌面小组件

[![Release](https://img.shields.io/github/v/release/Fab1e2000/NeoMusic?style=flat-square&color=E53757&label=release)](https://github.com/Fab1e2000/NeoMusic/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/Fab1e2000/NeoMusic/total?style=flat-square&color=E53757)](https://github.com/Fab1e2000/NeoMusic/releases)
[![iOS / iPadOS 26+](https://img.shields.io/badge/iOS%20%2F%20iPadOS-26%2B-111111?style=flat-square&logo=apple&logoColor=white)](#安装)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?style=flat-square&logo=swift&logoColor=white)](https://www.swift.org)
[![SwiftUI](https://img.shields.io/badge/UI-SwiftUI-0A84FF?style=flat-square&logo=swiftui)](https://developer.apple.com/xcode/swiftui/)
[![License: GPL v3](https://img.shields.io/badge/license-GPL--3.0-8A8F98?style=flat-square)](LICENSE)

[下载](#安装) · [功能](#功能亮点) · [快速上手](#快速上手) · [从源码构建](#从源码构建) · [更新记录](https://github.com/Fab1e2000/NeoMusic/releases)

</div>

<br>

## 应用截图

### iPhone

<table>
  <tr>
    <td align="center" width="50%"><a href="docs/screenshots/player.jpg"><img src="docs/screenshots/player.jpg" width="200" alt="播放器：专辑封面、音质标识与播放控制"></a><br><b>播放</b></td>
    <td align="center" width="50%"><a href="docs/screenshots/synced-lyrics.jpg"><img src="docs/screenshots/synced-lyrics.jpg" width="200" alt="逐行高亮歌词"></a><br><b>歌词</b></td>
  </tr>
</table>

### iPad

<table>
  <tr>
    <td align="center" width="50%"><a href="docs/screenshots/ipad-lyrics-landscape.jpg"><img src="docs/screenshots/ipad-lyrics-landscape.jpg" width="280" alt="iPad 横屏双栏歌词"></a><br><b>横屏双栏歌词</b></td>
    <td align="center" width="50%"><a href="docs/screenshots/ipad-lyrics-portrait.jpg"><img src="docs/screenshots/ipad-lyrics-portrait.jpg" width="280" alt="iPad 竖屏逐行歌词"></a><br><b>竖屏逐行歌词</b></td>
  </tr>
</table>

> [!IMPORTANT]
> NeoMusic 是个人开发的非官方第三方客户端，与网易云音乐、Apple 及落雪音乐（LX Music）均无隶属、合作或授权关系，仅供个人学习与交流，免费且不得用于商业用途。使用前请阅读 [免责声明与许可](#免责声明与许可)。

## 功能亮点

### 落雪音乐源

- **导入与管理**：在「设置 → 音乐源」通过链接、文件或粘贴代码导入 LX Music（落雪音乐）自定义源脚本，支持启用 / 停用、拖动调整优先级、查看各平台与支持的音质、删除与重新加载，并展示脚本发送的更新提示
- **脚本运行环境**：应用内用 JavaScriptCore 执行源脚本，提供与 LX Music 移动版一致的 `globalThis.lx` 接口（`EVENT_NAMES`、`on`、`send`、`request`、`utils.crypto` / `utils.buffer`、`currentScriptInfo`、`version`、`env` 与 `setTimeout` / `clearTimeout`），脚本发出的网络请求由应用代为转发
- **播放解析**：播放在线歌曲时按首选音质（标准 / 高品质 / 无损 / Hi-Res）依次请求启用中的源脚本；脚本不支持当前音质或解析失败时自动降质并回退到下一个启用的脚本

### 发现与搜索

- **内置搜索与热门搜索**：无需登录即可搜索酷我音乐、QQ音乐、酷狗音乐与咪咕音乐的歌曲，获取封面与歌词，首页展示热门搜索与音乐源状态
- **自动续播与相似歌曲**：根据队尾曲目、最近播放或喜爱歌曲，在已启用的落雪源支持的目录中搜索，按曲名与歌手去重。推荐只在本机筛选，搜索词会发送至对应平台
- **最近搜索与分页**：搜索页保留最近搜索记录，支持下拉刷新与加载更多

### 本地曲库

- **零门槛本地曲库**：将音频放入「文件 → 我的 iPhone / 我的 iPad → NeoMusic → 音乐」即可自动扫描，按歌曲、专辑与艺人浏览，也可整理为本地歌单；支持 MP3、AAC、M4A、ALAC、FLAC、WAV 与 AIFF
- **混合歌单**：把本地歌曲与搜索到的在线歌曲加入同一张自己创建的本地歌单连续播放，在线歌曲的信息随歌单保存在本机

### 沉浸式播放与歌词

- **原生播放体验**：底部悬浮迷你播放器与全屏播放器共用播放队列，支持逐行高亮歌词、播放历史，以及锁屏与灵动岛控制播放与收藏红心
- **逐字歌词**：支持音乐源返回的逐字时间、翻译和 TTML 歌词，播放页自动隐藏匹配的制作人员信息。旧版已导入的歌词仍优先读取。新版本的本地歌曲可使用与音频同目录的同名 `.lrc` 文件或内嵌歌词
- **横屏双栏歌词**：轻点迷你播放器打开歌词，再横置手机，专辑封面与逐行高亮歌词会自动左右分栏呈现
- **沉浸模式与 AutoMix**：在设置页开启「沉浸模式」（默认关闭）后，专辑、歌单与播放器封面将铺满顶部（iPad 宽屏下专辑与歌单保持分栏头图布局，全屏播放器呈现沉浸封面）；开启 AutoMix 后，具备分析数据的曲目可按节拍自然衔接。非蜂窝网络下，符合条件的落雪曲目会复用播放流临时文件做端侧分析，文件不完整或超出限制时仍可正常播放

### 主屏幕与系统外观

- **桌面「正在播放」小组件**：支持小号（2×2）纯封面桌面小组件，随切歌实时同步专辑封面，轻点即可打开应用；无播放队列时自动按喜爱歌曲或本地曲库补位
- **适配系统外观**：黑白斜条图标与桌面小组件均已适配浅色、深色、透明与染色主屏幕模式
- **iPad 原生适配**：支持全方向旋转、可折叠侧边栏与顶部悬浮标签栏、宽屏分栏歌单/专辑详情页、三段式悬浮迷你播放器以及横竖屏分栏全屏播放器
- **开发者留言板与检查更新**：设置页提供完全手动触发的「开发者留言板」与「检查更新」，支持一键跳转 SideStore 更新、下载安装包与前往发布页

## 运行环境

- iOS 26.0 或更高版本的 iPhone，以及 iPadOS 26.0 或更高版本的 iPad
- 安装到真机：可用于签名的 Apple ID 或开发者账号
- 从源码构建：Xcode 27.1 或更高版本、Swift 6、[XcodeGen](https://github.com/yonaskolb/XcodeGen)

## 安装

NeoMusic 以未签名的 IPA 形式发布，需使用常用 iOS 签名工具（如 SideStore、AltStore、Sideloadly 或个人开发者证书）签名后安装。

1. 打开 [最新发布页](https://github.com/Fab1e2000/NeoMusic/releases/latest)，在 **Assets** 中下载以 `-unsigned.ipa` 结尾的安装包。
2. 使用 iOS 签名工具为 IPA 签名并安装到 iPhone 或 iPad。若需使用桌面小组件，请确认签名工具保留了小组件扩展，并为主应用和扩展配置了同一个 App Group。
3. 使用 SideStore 时，也可添加更新源 `https://n015.top/neomusic/apps.json` 获取版本信息与更新。

<details>
<summary>在 Mac 上校验安装包完整性</summary>

将同一版本的 `SHA256SUMS.txt` 与 IPA 放在同一目录，运行以下命令：

```sh
shasum -a 256 -c SHA256SUMS.txt
```

</details>

## 快速上手

- **导入落雪音乐源**：打开「设置 → 音乐源 → 导入」，在「文件」中选择可信的 `.js` 脚本并轻点「导入」，也可粘贴链接或脚本代码。导入后可在列表中查看支持的平台与音质、调整优先级。未提供脚本支持音质的平台会自动降级或回退
- **发现在线音乐**：在首页热门搜索或搜索页输入歌名 / 歌手，轻点结果即可播放；播放音质可在「设置 → 音质与音效」选择
- **导入本地歌曲**：无需登录。先打开一次 NeoMusic，在系统「文件」进入「我的 iPhone / 我的 iPad → NeoMusic → 音乐」并拷入音频，返回应用等待扫描完成即可在「资料库」浏览
- **创建混合歌单**：新建或打开自己的本地歌单，把本地歌曲或搜索结果的「加入播放列表」放进同一张歌单即可混播

## 从源码构建

独立工程 `NeoMusic.xcodeproj` 按 `Package.resolved` 中的提交获取界面包 [FrontAM](https://github.com/Fab1e2000/FrontAM)。若要同时修改界面包，请将 FrontAM 放在相邻的 `../FrontAM` 目录，再打开开发工作区。下列命令在 NeoMusic 根目录执行：

```sh
brew install xcodegen
xcodegen generate
open NeoMusic.xcodeproj
# 同时开发 FrontAM 时改用 open NeoMusic-Development.xcworkspace
```

`project.yml` 为工程配置唯一来源。选择 `NeoMusic` scheme 与 iPhone 或 iPad 模拟器即可构建运行。真机 Debug 使用本机开发团队：在 `Config/Signing.local.xcconfig` 中填写 `DEVELOPMENT_TEAM[sdk=iphoneos*] = 你的团队 ID`，然后在 Xcode 选择已配对的 iPhone 或 iPad 运行（Git 会忽略该本机配置）。

主应用与小组件扩展（`NeoMusicWidget`）通过 App Group（`group.com.elsterlee.NeoMusic`）共享当前曲目与封面，真机签名需保证两者使用同一开发团队并启用该共享组；若运行环境不支持共享组，主应用仍可正常运行，小组件将显示占位状态。

## 本机验证

使用开发工作区构建受影响的 target。若问题只在独立工程中出现，用 `NeoMusic.xcodeproj` 复验并记录锁定的 FrontAM 版本。仅修改文档时核对内容和链接即可。

运行 `bash scripts/verify.sh` 可检查模块边界与第三方声明，并执行 FFmpegAudio 测试、应用单测和 iPhone 界面测试。可用 `audio`、`app`、`ui` 分别验证，也可用 `bash scripts/verify.sh ipad` 单独运行 iPad 界面测试。脚本会自动选择模拟器，也支持指定 `SIMULATOR_UDID`。

在线层已迁移为 `Core/LxMusic` 中的落雪音乐源引擎（JavaScriptCore 执行脚本 + 内置搜索目录）。验证重点：

- 在「设置 → 音乐源」导入一个 LX Music 自定义源脚本，确认状态为可用并显示支持的平台与音质
- 通过首页热门搜索或搜索页播放歌曲，确认切换音质时按「源脚本 → 降质 → 下一个源」回退
- 在「音质与音效」分别设置 Wi-Fi 和蜂窝网络的首选音质，切换网络并重新播放，确认播放页音质标识同步更新
- 若改动界面，按用户提供的 Apple Music 参照复现相同的起始状态和手势，检查操作过程与结束状态。可参照 [底栏配色记录](docs/Uneed2no.md) 选取录屏中的对照帧

核心逻辑改动可在 Xcode Test Navigator 运行对应的 `NeoMusicTests` 测试类，或指定模拟器进行定向测试，例如：

```sh
xcodebuild -workspace NeoMusic-Development.xcworkspace -scheme NeoMusic \
  -destination "platform=iOS Simulator,id=$SIMULATOR_UDID" \
  -only-testing:NeoMusicTests/LxMusicSourceTests test
```

将 `SIMULATOR_UDID` 设为可用模拟器的标识，并将示例测试类替换为受影响的类。

模块边界与第三方来源检查也可在本地运行：

```sh
python3 scripts/check-module-boundaries.py
python3 scripts/check-vendor-notices.py
```

## 文档

| 文档 | 内容 |
| --- | --- |
| [底栏配色记录](docs/Uneed2no.md) | 歌单封面缩放时的底栏配色与对照帧记录 |
| [在线 AutoMix](docs/automix-shared-stream.md) | 落雪播放流复用、分析限制与临时文件清理 |
| [iPad 播放器](docs/ipad-player-layout.md) | 宽屏布局与交互验收 |
| [iPhone 横屏播放器](docs/phone-landscape-player.md) | 旋转、歌词与队列验收 |
| [项目规范](AGENTS.md) | 交互准则、构建约定与协作说明 |

## 免责声明与许可

- NeoMusic 是个人独立开发的**非官方**第三方客户端，与网易云音乐、Apple 及落雪音乐（LX Music）没有任何隶属、合作或授权关系。
- 在线曲目信息来自酷我、QQ音乐、酷狗、咪咕等平台的公开接口，音频播放链接由用户自行导入的落雪音乐源脚本解析；本项目**不托管、不转载、不分发**任何音乐内容，**不运行服务端**，不收集用户数据。
- 仅供个人学习与交流，免费提供，**不得用于商业用途**。
- 本项目源代码采用 [GNU GPL v3.0](LICENSE) 许可发布；第三方依赖与来源声明如下：

<details>
<summary>第三方许可与来源声明</summary>

- [播放器来源声明](NeoMusic/Features/Player/Resources/PlayerSourceNotices.txt)、[导入清单](NeoMusic/Features/Player/Resources/PlayerSourceManifest.json)与[流媒体解码来源声明](NeoMusic/Features/Player/Resources/FFmpegAudioNotices.txt)
- [第三方许可](NeoMusic/Features/Player/ThirdPartyLicenses.txt)、[GPL-3.0](NeoMusic/Features/Player/Resources/GPL-3.0.txt)、[Nuke 许可](NeoMusic/Features/Player/Resources/Nuke-LICENSE.txt)、[AudioTags 许可](NeoMusic/Resources/AudioTagsLicenses.txt)
- [FFmpegAudio 声明](Packages/FFmpegAudio/NOTICE.md)、[AudioTags 来源](Packages/AudioTags/PROVENANCE.md)
- [FrontAM 独立仓库与许可声明](https://github.com/Fab1e2000/FrontAM)（含 `THIRD_PARTY_NOTICES.md` 及 vendored `LNPopupUI` / `LNPopupController` 修改说明）
- 落雪音乐源脚本接口参考 [LX Music](https://github.com/lyswhut/lx-music-mobile)（Apache-2.0），应用内以独立实现提供兼容的 `globalThis.lx` 运行环境

</details>
