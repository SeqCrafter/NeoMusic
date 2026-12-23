# NeoMusic

## 产品定位

NeoMusic 致力于成为拥有最佳 Apple 平台原生体验的音乐播放器，以落雪音乐（LX Music）源脚本解析在线音频，并整合本地音乐。

追求高品质音频与可靠播放，让用户轻松导入音乐源、发现音乐、管理资料库。以 Apple Music 为重要的设计与交互参照，同时探索更好的体验。

## 产品决策

以用户价值和产品体验为判断依据。主动研究、借鉴优秀的同类产品。即使其他产品已经具备某项能力，也可以在相同方向上追求更好的实现。无需为了差异化而回避有价值的功能。

区分长期产品愿景与本次迭代范围。根据实际收益、实现成本和回归风险决定具体需求的优先级。

## 在线音乐架构

- 不再登录或调用网易云音乐 API；在线层位于 `NeoMusic/Core/LxMusic`，由 `LxSourceStore` 管理导入的 LX Music 自定义源脚本，`LxScriptRuntime` 用 JavaScriptCore 提供 `globalThis.lx` 接口，`LxCatalogClient` 提供酷我 / QQ音乐 / 酷狗 / 咪咕的搜索、热门搜索与歌词
- 在线歌曲 ID 形如 `lx:<source>:<songmid>`（见 `OnlineSongIdentity`），播放、歌词与封面统一通过 `LxMusicIntegration` 接入现有的播放器与资料库；旧的 `netease:` ID 仍可被识别以兼容已保存的队列与歌单
- 本地曲库、歌单、播放器与 Apple Music 风格界面保持在 `Core/Library`、`Features/Player` 与 FrontAM 中，不要在在线层反向持有本地资料库或播放器状态

## 开发与协作

日常功能与修复在 `develop` 分支开发，待大版本整体验收确认无误后再合并回 `main`。

优先采用 Apple 原生交互。界面按用户提供的 Apple Music 参照验收。

影响用户数据、架构或重要依赖的选择先讨论。用户体验确认后才本地提交，推送与发布须单独授权。

按[本机验证](README.md#本机验证)选择构建和测试方式。涉及界面包时，确认实际构建使用的 FrontAM 来源，避免把相邻仓库的本地效果当作锁定版本的表现。
