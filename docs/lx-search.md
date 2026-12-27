# LX 搜索与自定义源兼容性

对照 [落雪桌面版 84b4638](https://github.com/lyswhut/lx-music-desktop/tree/84b463818107c13933505d937519f3554225f537)。以下路径相对该版本根目录。

## 搜索和显示

- `src/renderer/store/search/music/action.ts` 并发搜索并按关键词相似度重排。`src/renderer/views/Search/MusicList/index.vue` 在聚合列表显示来源。
- NeoMusic 对有可用脚本的平台并发搜索。没有可用平台时仍可浏览四个平台。单个平台失败时保留其他结果。每页按歌名精确匹配、前缀、包含或歌手精确匹配、其他结果排序。同级保留平台和原始返回顺序。同名歌曲的不同平台版本可以分别选择。
- 副标题只在搜索展示层添加平台名。资料库歌手、专辑、歌词查询和传给脚本的字段保持独立。

## 歌曲字段与封面

对照 `src/renderer/utils/musicSdk/{kw,kg,tx,mg}/musicSearch.js`、`kw/pic.js` 与 `src/common/utils/tools.ts`。

| 平台 | 核对重点 |
| --- | --- |
| 酷我 | 第一页使用 pn=0。按 N_MINFO 的 bitrate 和 size 生成音质信息。pic.web 返回图片地址文本，按需解析后再缓存图片。 |
| 酷狗 | 搜索结果 Audioid 对应 songmid，MixSongID 对应 albumAudioId。types 数组和 _types 字典都要携带每档音质自己的 hash。优先使用 AlbumImage，再取 Image。 |
| QQ音乐 | 区分 songmid、songId、strMediaMid 与 albumMid。 |
| 咪咕 | 保留 copyrightId 和歌词地址字段。 |

## 播放

落雪的 `src/renderer/core/music/utils.ts` 选择音质并转换歌曲字段，`src/renderer/core/useApp/useInitUserApi.ts` 将 source、action 和 info 交给脚本。musicUrl 请求的 info 包含 type 和 musicInfo。

NeoMusic 先在原平台按脚本优先级、可用音质回退。原平台失败后先检查已缓存的曲目信息，再按歌名和歌手并发查询缺少候选的已启用平台。歌名、歌手规范化后须相同，时长差不超过 2 秒，专辑中的现场、伴奏等版本标记须一致。同专辑优先，其次按时长差排序。缺少歌手或有效时长时不跨平台。每个平台最多尝试一个候选，不递归替换。

替代链接只用于播放。队列、收藏、歌词和封面继续关联原歌曲 ID。播放引擎重试期间跳过本次已失败的链接，播放成功或手动重试后清空。

## 验证

运行 NeoMusicTests/LxMusicSourceTests。脚本测试使用本地构造的数据，不依赖在线音源。手动搜索「奇迹」「八千里路明月照」，在综合和歌曲列表检查来源、封面和同名版本。实际脚本可用性和播放器解码需要独立验证。

## 综合页、播放封面与音源检测

综合页的「查看全部」由歌曲分组的 hasMore 控制。只有歌曲标签向 FrontAM 公开整页的 hasMore，避免挂载分页加载行。酷我的延迟封面在播放页通过与列表相同的 LxArtworkCache 解析，避免将返回文本的查询地址直接交给图片解码器。

「设置 → 音乐源 → 一键检测音乐源」只检查已启用脚本声明支持的内置在线平台。每个平台取《慌啥子嘛》的第一条同名结果，按所选范围（全部音质或首选音质）逐档请求链接。未声明的音质和样本缺失的音质分开标记，不降质代测。每个脚本单独检测，其他脚本不会代答。检测只发 HEAD 查看文件信息，无法证明音频内容能解码。拒绝 HEAD 时结果为待确认。格式取自响应建议文件名或地址后缀，大小取自响应头。

QQ 音乐播放时，遇到明确标为 MFLAC 或 MGG 的链接会尝试下一档音质。地址无法直接判断时，最多等待 3 秒获取响应头。探测失败时沿用原播放路径。测试脚本验证了回退不会更改首选音质。
