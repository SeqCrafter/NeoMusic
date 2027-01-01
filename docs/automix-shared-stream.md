# 落雪在线曲目的 AutoMix 分析

播放当前曲目和预载下一首时，每个播放实例分别管理自己的 HTTP 请求。AutoMix 复用该实例已经接收的音频。格式探测、跳转和断流重试仍可能产生多个 Range 请求。

## 何时分析

[LxMusicIntegration](../NeoMusic/App/LxMusicIntegration.swift) 在解析播放链接后检查过渡设置、网络、文件格式和时长。已开启 AutoMix、未使用蜂窝网络、时长未超过 15 分钟且格式可识别的曲目可以附带分析任务。切换网络或音质后，已经播放的歌曲继续使用当前链接。

[StreamingPlaybackDeck](../NeoMusic/Core/Playback/StreamingPlaybackDeck.swift) 把缓存计划交给 [ChunkedHTTPMediaSource](../Packages/FFmpegAudio/Sources/FFmpegAudio/ChunkedHTTPMediaSource.swift)。响应提供的总长度必须在 96 MiB 以内。长度未知、超过上限或无法创建临时文件时，播放器继续从内存分段读取。

## 文件与任务的生命周期

1. 播放器为每次打开创建唯一的临时文件。只有已写入的区间连续覆盖整首曲目，才会通知分析器。
2. [LxAutoMixFiles](../NeoMusic/Core/LxMusic/LxAutoMixFiles.swift) 核对字节数和上限，补全文件扩展名，在后台计算 SHA-256 并结合音质标记分析版本。同一首歌切换源或音质后可能得到完全不同的文件。
3. [OnlineTrackCompletion](../NeoMusic/Core/LxMusic/OnlineTrackCompletion.swift) 仅在当前播放资源内共享分析文件。分析任务可以单独超时或取消。最后一个使用者释放文件后删除临时音频，启动时清理上次异常退出留下的临时文件。
4. [播放后端](../NeoMusic/Core/Playback/PlaybackAudioBackend+Transitions.swift) 在解码器就绪后核对实际时长和衔接时机。文件不完整、分析失败或错过切入点时继续常规播放。

## 回归验证

运行 `bash scripts/verify.sh app`，其中 `PlayerEngineTests` 使用本地回环服务器验证共享传输、临时文件交接和长音频跳过分析，`LxMusicSourceTests` 验证不完整文件被拒绝和文件释放。运行 `bash scripts/verify.sh audio` 验证 HTTP 分段读取及缓存行为。
