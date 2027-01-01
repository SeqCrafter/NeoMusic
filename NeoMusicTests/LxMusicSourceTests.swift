import XCTest
@testable import NeoMusic

final class LxMusicSourceTests: XCTestCase {
    @MainActor
    func testImportsLargeFileWithUnicodeName() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "测试音源 v1.js")
        let text = sampleScript + "\n//" + String(repeating: "音源", count: 100_000)
        try text.write(to: url, atomically: true, encoding: .utf8)
        let store = LxSourceStore(indexURL: root.appending(path: "index.json"),
                                  scriptDirectory: root.appending(path: "scripts"))
        let snapshot = try await LxSourceStore.readScriptFile(url)
        XCTAssertEqual(snapshot, text)
        XCTAssertTrue(store.scripts.isEmpty)
        try FileManager.default.removeItem(at: url)
        let script = try await store.importScript(text: snapshot)
        try text.write(to: url, atomically: true, encoding: .utf8)
        XCTAssertEqual(store.statuses[script.id]?.isReady, true)
        XCTAssertNil(script.sourceURL)
        let repeated = try await store.importScript(from: url.path)
        XCTAssertEqual(repeated.id, script.id)
        XCTAssertEqual(store.scripts.count, 1)
        try FileManager.default.removeItem(at: url)
        XCTAssertEqual(store.scriptText(for: script), text)
    }

    @MainActor
    func testSourceProbeClassifiesHeaders() {
        typealias Check = LxSourceStore.CheckResult
        guard case .reachable = Check.headers(status: 206, mime: "audio/mpeg", length: 512, quality: "128k"),
              case .uncertain = Check.headers(status: 200, mime: "application/octet-stream", length: 1234567,
                                              quality: "FLAC", fileExtension: "unknown"),
              case .failed = Check.headers(status: 200, mime: "audio/flac", length: 123, quality: "FLAC", fileExtension: "MFLAC"),
              case .uncertain = Check.headers(status: 200, mime: "audio/mpeg", length: 123, quality: "FLAC", fileExtension: "mp3"),
              case .uncertain = Check.headers(status: 405, mime: nil, length: -1, quality: "128k"),
              case .failed = Check.headers(status: 200, mime: "text/html", length: 345, quality: "128k"),
              case .failed = Check.headers(status: 200, mime: "audio/flac", length: 0, quality: "FLAC")
        else { return XCTFail("Incorrect source check classification") }
    }

    @MainActor
    func testPlayerUsesDeferredKuwoCover() throws {
        let song = LxMusicSong.make(source: .kw, songmid: "123456789", name: "慌啥子嘛", singer: "测试",
                                    albumName: "", albumId: nil, duration: 90, artworkURL: nil, qualities: [.k128])
        let remote = try XCTUnwrap(LxArtworkCache.lookupURL(for: song))
        let id = DeferredArtworkKey(domain: .music, session: UUID(), url: remote).rawValue
        let track = LibrarySongItem(id: song.id, title: song.name, artist: song.singer, album: "", albumArtist: "",
                                    trackNumber: 0, artwork: .deferred(id: id, placeholder: .missing))
        XCTAssertEqual(NeoMusicPlaybackSource.coverURL(for: track), LxArtworkCache.shared.cachedFileURL(for: remote) ?? remote)
    }

    func testKuwoPagesStartAtZero() throws {
        for page in 1...2 {
            let request = try LxCatalogClient.kuwoSearchRequest(keyword: "八千里路明月照", page: page, limit: 20)
            let url = try XCTUnwrap(request.url)
            let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
            XCTAssertEqual(items?.first { $0.name == "pn" }?.value, String(page - 1))
        }
    }

    func testKuwoArtworkAndSourceRanking() throws {
        let item = try XCTUnwrap(LxJSON.parse("""
        {"MUSICRID":"MUSIC_123","SONGNAME":"奇迹","N_MINFO":"level:p,bitrate:320,format:mp3,size:8.45Mb"}
        """))
        let song = try XCTUnwrap(LxCatalogClient.kuwoSong(item))
        XCTAssertEqual(song.musicInfo["_types"]?["320k"]?["size"], .string("8.45MB"))
        XCTAssertEqual(LxArtworkCache.lookupURL(for: song)?.query?.hasSuffix("rid=123"), true)
        XCTAssertNil(LxArtworkCache.coverURL("https://fakekuwo.cn/a.jpg", domain: "kuwo.cn"))
        XCTAssertEqual(LxArtworkCache.coverURL("http://img1.kwcdn.kuwo.cn/star/a.jpg", domain: "kuwo.cn")?.absoluteString,
                       "https://img1.kuwo.cn/star/a.jpg")
        XCTAssertEqual(LxArtworkCache.coverURL("http://img4.kuwo.cn/a.jpg\n", domain: "kuwo.cn")?.scheme, "https")
        var live = song
        live.name = "奇迹 (现场)"
        let other = LxMusicSong.make(source: .tx, songmid: "abc", name: "奇迹", singer: "歌手",
                                     albumName: "", albumId: nil, duration: 180, artworkURL: nil, qualities: [.k128])
        XCTAssertEqual(LxCatalogClient.ranked([live, other, song], keyword: "奇迹"), [other, song, live])
    }

    func testKugouCoverAndQualityHashes() async throws {
        let item = try XCTUnwrap(LxJSON.parse("""
        {"Audioid":123,"MixSongID":456,"OriSongName":"奇迹","AlbumImage":"","Image":"http://imge.kugou.com/{size}/a.jpg",
         "FileSize":123,"HQFileSize":234,"FileHash":"standard","HQFileHash":"high"}
        """))
        let song = try XCTUnwrap(LxCatalogClient.kugouSong(item))
        XCTAssertEqual(song.artworkURL?.absoluteString, "https://imge.kugou.com/500/a.jpg")
        XCTAssertEqual(song.musicInfo["songmid"], .number(123))
        XCTAssertEqual(song.musicInfo["albumAudioId"], .number(456))
        XCTAssertEqual(song.musicInfo["types"]?[0]?["hash"], .string("high"))
        XCTAssertEqual(song.musicInfo["_types"]?["320k"]?["hash"], .string("high"))
        XCTAssertEqual(song.musicInfo["_types"]?["128k"]?["hash"], .string("standard"))

        let script = """
        /** @name KG Test */
        const { on, send, EVENT_NAMES } = globalThis.lx
        on(EVENT_NAMES.request, async ({ info }) => {
          const song = info.musicInfo
          return [song.albumAudioId, song._types[info.type].hash].join('-')
        })
        send(EVENT_NAMES.inited, {sources: {
          kg: {name: 'KG', type: 'music', actions: ['musicUrl'], qualitys: ['320k']}
        }})
        """
        let runtime = LxScriptRuntime(scriptID: "kg-test", metadata: LxScriptMetadata(name: "KG Test"))
        defer { runtime.close() }
        _ = try await runtime.start(script: script)
        let result = try await runtime.request(source: .kg, action: "musicUrl", info: .object([
            "type": .string("320k"), "musicInfo": song.musicInfo
        ]))
        XCTAssertEqual(result.stringValue, "456-high")
    }

    func testQQSearchRequestForKissTheRain() throws {
        let request = LxCatalogClient.qqSearchRequest(keyword: "kiss the rain", page: 1, limit: 30)
        let url = try XCTUnwrap(request.url)
        XCTAssertTrue(url.query?.hasPrefix("sign=zzc") == true)
        let body = try XCTUnwrap(request.httpBody)
        XCTAssertTrue(String(decoding: body, as: UTF8.self).contains("kiss the rain"))
    }

    private let sampleScript = """
    /**
     * @name 测试音乐源
     * @description 单元测试用的落雪音乐源
     * @version 1.0.0
     * @author NeoMusic
     * @homepage https://example.com/source
     */
    const { EVENT_NAMES, on, send } = globalThis.lx

    on(EVENT_NAMES.request, ({ source, action, info }) => {
      if (action === 'musicUrl') {
        if (source === 'kw') {
          const digest = globalThis.lx.utils.crypto.md5('abc')
          return Promise.resolve('https://example.com/' + info.musicInfo.songmid + '/' + digest + '.mp3')
        }
        return Promise.reject(new Error('unsupported source'))
      }
      if (action === 'lyric') {
        return Promise.resolve({ lyric: '[00:00.00]测试歌词', tlyric: '' })
      }
      return Promise.reject(new Error('unsupported action'))
    })

    send(EVENT_NAMES.inited, {
      sources: {
        kw: { name: '酷我音乐', type: 'music', actions: ['musicUrl'], qualitys: ['128k', '320k', 'flac'] },
        local: { name: '本地音乐', type: 'music', actions: ['musicUrl', 'lyric', 'pic'], qualitys: [] }
      }
    })
    """

    func testScriptMetadataParsesRequiredAndOptionalFields() throws {
        let metadata = try XCTUnwrap(LxScriptMetadata.parse(from: sampleScript))
        XCTAssertEqual(metadata.name, "测试音乐源")
        XCTAssertEqual(metadata.description, "单元测试用的落雪音乐源")
        XCTAssertEqual(metadata.version, "1.0.0")
        XCTAssertEqual(metadata.author, "NeoMusic")
        XCTAssertEqual(metadata.homepage, "https://example.com/source")
        XCTAssertNil(LxScriptMetadata.parse(from: "console.log('no header')"))
        XCTAssertNil(LxScriptMetadata.parse(from: "/** @description 缺少名称 */\nconst a = 1"))
    }

    func testJSONRoundTripAndAccessors() throws {
        let value: LxJSON = .object([
            "name": .string("歌曲"),
            "number": .number(320),
            "flag": .bool(true),
            "list": .array([.string("128k"), .null]),
            "nested": .object(["size": .string("3.2M")])
        ])
        let text = try XCTUnwrap(value.jsonString())
        let decoded = try XCTUnwrap(LxJSON.parse(text))
        XCTAssertEqual(decoded, value)
        XCTAssertEqual(decoded["name"]?.stringValue, "歌曲")
        XCTAssertEqual(decoded["number"]?.stringValue, "320")
        XCTAssertEqual(decoded["flag"]?.boolValue, true)
        XCTAssertEqual(decoded["list"]?.array?.count, 2)
        XCTAssertEqual(decoded["nested"]?["size"]?.stringValue, "3.2M")
        let encoded = try JSONEncoder().encode(value)
        XCTAssertEqual(try JSONDecoder().decode(LxJSON.self, from: encoded), value)
    }

    func testSongModelBuildsScriptMusicInfoAndQualityOrder() {
        let song = LxMusicSong.make(
            source: .kw,
            songmid: "12345",
            name: "夜曲",
            singer: "周杰伦",
            albumName: "十一月的萧邦",
            albumId: "66",
            duration: 228,
            artworkURL: URL(string: "https://example.com/cover.jpg"),
            qualities: [.k128, .flac, .k320],
            extras: ["hash": .string("abc")]
        )
        XCTAssertEqual(song.id, "lx:kw:12345")
        XCTAssertEqual(song.qualities, [.flac, .k320, .k128])
        XCTAssertEqual(song.musicInfo["songmid"]?.stringValue, "12345")
        XCTAssertEqual(song.musicInfo["interval"]?.stringValue, "03:48")
        XCTAssertEqual(song.musicInfo["hash"]?.stringValue, "abc")
        XCTAssertEqual(song.musicInfo["_types"]?["flac"]?["size"] != nil, true)
        XCTAssertEqual(LxMusicQuality.parse("flac24bit"), .flac24bit)
        XCTAssertEqual(LxMusicQuality.fallbacks(for: .flac), [.flac, .k320, .k128])
    }

    func testKugouQualityHashes() {
        let song = LxMusicSong.make(source: .kg, songmid: "42", name: "Song", singer: "Artist",
                                    albumName: "", albumId: nil, duration: 1, artworkURL: nil,
                                    qualities: [.k128, .flac],
                                    extras: ["typeHashes": .object(["128k": .string("low"), "flac": .string("high")])])
        XCTAssertEqual(song.musicInfo["_types"]?["128k"]?["hash"]?.stringValue, "low")
        XCTAssertEqual(song.musicInfo["types"]?.array?.first?["hash"]?.stringValue, "high")
    }

    func testDelayedInitialization() async throws {
        let metadata = try XCTUnwrap(LxScriptMetadata.parse(from: sampleScript))
        let runtime = LxScriptRuntime(scriptID: "delayed", metadata: metadata)
        defer { runtime.close() }
        let capabilities = try await runtime.start(script: "setTimeout(() => {\n" + sampleScript + "\n}, 10)")
        XCTAssertEqual(capabilities["kw"]?.actions, ["musicUrl"])
    }

    func testOnlineSongIdentitySupportsLXAndLegacyIDs() throws {
        let lx = OnlineSongIdentity.format(source: "tx", songmid: "0039MnYb0qxYhV")
        let parts = try XCTUnwrap(OnlineSongIdentity.parseSourceAndSongID(lx))
        XCTAssertEqual(parts.source, "tx")
        XCTAssertEqual(parts.songmid, "0039MnYb0qxYhV")
        let parsed = try XCTUnwrap(OnlineSongIdentity.parseOwnerAndSong(lx))
        XCTAssertEqual(parsed.ownerID, OnlineSongIdentity.ownerID)
        XCTAssertGreaterThan(parsed.songID, 0)
        XCTAssertTrue(OnlineSongIdentity.hasReservedPrefix(lx))
        let legacy = OnlineSongIdentity.format(owner: 42, song: 7)
        XCTAssertEqual(legacy, "netease:42:7")
        XCTAssertEqual(OnlineSongIdentity.parseOwnerAndSong(legacy)?.ownerID, "42")
        XCTAssertEqual(OnlineSongIdentity.parseOwnerAndSong(legacy)?.songID, 7)
    }

    func testScriptRuntimeHandlesInitAndRequests() async throws {
        let metadata = try XCTUnwrap(LxScriptMetadata.parse(from: sampleScript))
        let runtime = LxScriptRuntime(scriptID: "test", metadata: metadata)
        let capabilities = try await runtime.start(script: sampleScript)
        XCTAssertEqual(capabilities["kw"]?.actions, ["musicUrl"])
        XCTAssertEqual(capabilities["kw"]?.qualitys, [.k128, .k320, .flac])
        XCTAssertEqual(capabilities["local"]?.actions, ["musicUrl", "lyric", "pic"])
        let song = LxMusicSong.make(source: .kw, songmid: "42", name: "Song", singer: "Artist",
                                    albumName: "", albumId: nil, duration: 0, artworkURL: nil,
                                    qualities: [.k128])
        let info: LxJSON = .object(["type": .string("128k"), "musicInfo": song.musicInfo])
        let result = try await runtime.request(source: .kw, action: "musicUrl", info: info)
        XCTAssertEqual(result.stringValue, "https://example.com/42/900150983cd24fb0d6963f7d28e17f72.mp3")
        let lyric = try await runtime.request(source: .local, action: "lyric", info: info)
        XCTAssertEqual(lyric["lyric"]?.stringValue, "[00:00.00]测试歌词")
        do {
            _ = try await runtime.request(source: .kg, action: "musicUrl", info: info)
            XCTFail("Rejected source should throw")
        } catch let error as LxMusicError {
            XCTAssertEqual(error, .requestFailed("unsupported source"))
        }
        runtime.close()
    }

    @MainActor
    func testSourceStoreImportsAndResolvesThroughEnabledScript() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "LxMusicSourceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LxSourceStore(indexURL: root.appending(path: "sources.json"),
                                  scriptDirectory: root.appending(path: "Scripts"), defaults: defaults)
        let script = try await store.importScript(text: sampleScript, sourceURL: "https://example.com/source.js")
        XCTAssertEqual(script.metadata.name, "测试音乐源")
        XCTAssertEqual(store.scripts.count, 1)
        XCTAssertTrue(store.hasScript(for: .kw))
        XCTAssertEqual(store.supportedSources(), [.kw, .local])
        store.playbackQuality = .flac
        let song = LxMusicSong.make(source: .kw, songmid: "99", name: "Song", singer: "Artist",
                                    albumName: "", albumId: nil, duration: 120, artworkURL: nil,
                                    qualities: [.k128])
        let resolved = try await store.musicURL(for: song)
        XCTAssertEqual(resolved.quality, .k128)
        XCTAssertEqual(resolved.url.absoluteString, "https://example.com/99/900150983cd24fb0d6963f7d28e17f72.mp3")
        var highOnly = song
        highOnly.qualities = [.flac]
        let unexpectedFormat = try await store.musicURL(for: highOnly)
        XCTAssertEqual(unexpectedFormat.playbackQuality, "MP3")
        XCTAssertEqual(store.playbackQuality, .flac)
        do {
            _ = try await store.musicURL(for: highOnly, quality: .k128)
            XCTFail("Must not exceed the requested quality")
        } catch LxMusicError.unavailable(_) {}
        store.cellularQuality = .k320
        let lyric = await store.scriptLyrics(for: song)
        XCTAssertNil(lyric, "kw capabilities only declare musicUrl")

        let restored = LxSourceStore(indexURL: root.appending(path: "sources.json"),
                                     scriptDirectory: root.appending(path: "Scripts"), defaults: defaults)
        XCTAssertEqual(restored.scripts.count, 1)
        XCTAssertEqual(restored.cellularQuality, .k320)
        XCTAssertEqual(restored.playbackQuality, .flac)
        await restored.prepare()
        XCTAssertNotNil(restored.statuses[script.id]?.capabilities?["kw"])

        restored.setEnabled(script.id, enabled: false)
        XCTAssertTrue(restored.enabledScripts.isEmpty)
        do {
            _ = try await restored.musicURL(for: song)
            XCTFail("Disabled script should not resolve")
        } catch let error as LxMusicError {
            XCTAssertEqual(error, .noSourceAvailable)
        }
        restored.remove(id: script.id)
        XCTAssertTrue(restored.scripts.isEmpty)
    }

    @MainActor
    func testQQSkipsUnsupportedFormatWithoutChangingPreference() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "LxMusicSourceTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LxSourceStore(indexURL: root.appending(path: "sources.json"),
                                  scriptDirectory: root.appending(path: "Scripts"), defaults: defaults)
        let script = """
        /**
         * @name QQ Format Test
         */
        const { on, send, EVENT_NAMES } = globalThis.lx
        on(EVENT_NAMES.request, async ({info}) => info.type === 'flac'
          ? 'https://example.com/sample.MFLAC?test=1' : 'https://example.com/sample.mp3')
        send(EVENT_NAMES.inited, {sources: {
          tx: {name:'QQ', type:'music', actions:['musicUrl'], qualitys:['flac','320k']}
        }})
        """
        _ = try await store.importScript(text: script)
        store.playbackQuality = .flac
        let song = LxMusicSong.make(source: .tx, songmid: "abc", name: "Test", singer: "",
                                    albumName: "", albumId: nil, duration: 90, artworkURL: nil, qualities: [.flac, .k320])
        let resolved = try await store.musicURL(for: song)
        XCTAssertEqual(resolved.quality, .k320)
        XCTAssertEqual(resolved.url.pathExtension, "mp3")
        XCTAssertEqual(store.playbackQuality, .flac)
    }

    @MainActor
    func testSourceStoreRejectsInvalidScript() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "LxMusicSourceTests.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LxSourceStore(indexURL: root.appending(path: "sources.json"),
                                  scriptDirectory: root.appending(path: "Scripts"), defaults: defaults)
        do {
            _ = try await store.importScript(text: "const a = 1")
            XCTFail("Script without header should fail")
        } catch let error as LxMusicError {
            XCTAssertEqual(error, .invalidScript)
        }
        XCTAssertTrue(store.scripts.isEmpty)
        do {
            let invalid = """
            /**
             * @name Empty
             */
            lx.send(lx.EVENT_NAMES.inited, {sources:{}})
            """
            _ = try await store.importScript(text: invalid)
            XCTFail("Initialization with no sources must fail")
        } catch LxMusicError.sourceInitFailed(_) {}
        let saved = try XCTUnwrap(store.scripts.first)
        XCTAssertNotNil(store.statuses[saved.id]?.errorMessage)
    }
}

extension LxMusicSourceTests {
    private func sample(_ source: LxSourceKey, title: String = "轨道", singer: String = "测试歌手",
                        album: String = "测试专辑", duration: Double = 180) -> LxMusicSong {
        .make(source: source, songmid: source.rawValue, name: title, singer: singer,
              albumName: album, albumId: nil, duration: duration, artworkURL: nil, qualities: [.flac, .k320])
    }

    func testRecordingMatchExcludesOtherEditionsAndRanksAlbum() {
        let original = sample(.tx)
        let preferred = sample(.kw, duration: 181)
        let other = sample(.kg, album: "精选")
        let results = original.matchingRecordings(in: [
            original, sample(.mg), sample(.kw, title: "轨道 (Live)"), sample(.kg, singer: "翻唱"),
            sample(.kg, duration: 183), sample(.kw, album: "精选"), other, preferred
        ], platforms: [.kw, .kg])
        XCTAssertEqual(results, [preferred, other])
        XCTAssertFalse(sample(.tx, singer: "").canMatchRecording)
        XCTAssertFalse(sample(.tx, duration: 0).canMatchRecording)
        XCTAssertTrue(original.matchingRecordings(in: [sample(.kw, singer: "其他人"), sample(.kw, duration: 0),
            sample(.kw, album: "巡演现场"), sample(.kw, title: "轨道 (伴奏)")], platforms: [.kw]).isEmpty)
    }

    @MainActor
    private func withTestSources(_ body: (LxSourceStore, LxStoredScript) async throws -> Void) async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let suite = "LxMusicSourceTests." + UUID().uuidString
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = LxSourceStore(indexURL: root.appending(path: "sources.json"),
                                  scriptDirectory: root.appending(path: "Scripts"), defaults: defaults)
        let script = try await store.importScript(text: """
        /**
         * @name Mock
         */
        const {on,send,EVENT_NAMES} = globalThis.lx
        on(EVENT_NAMES.request, async ({source,info}) => {
          if (source === 'tx') return 'https://example.invalid/a.mflac'
          if (info.type === 'flac') throw new Error('fixture unavailable')
          return 'https://example.invalid/kw.mp3'
        })
        send(EVENT_NAMES.inited, {sources:{
          tx:{name:'QQ',type:'music',actions:['musicUrl'],qualitys:['flac','320k']},
          kw:{name:'KW',type:'music',actions:['musicUrl'],qualitys:['flac','320k']}
        }})
        """)
        try await body(store, script)
    }

    @MainActor
    func testCachedAlternateAndExactQualityCheck() async throws {
        try await withTestSources { store, script in
            let song = sample(.tx)
            let resolved = try await store.resolvePlayback(for: song, cached: [sample(.kw)], excluding: []) { _ in
                XCTFail("Cached recording should avoid search")
                return []
            }
            XCTAssertEqual(resolved.url.lastPathComponent, "kw.mp3")
            XCTAssertEqual(resolved.quality, .k320)
            let check = await store.check(script, song: sample(.kw), quality: .flac)
            XCTAssertEqual(check, .failed("脚本未能解析样本"))
            let missing = await store.check(script, song: sample(.kw), quality: .flac24bit)
            XCTAssertEqual(missing, .uncertain("样本无此音质"))
        }
    }

    @MainActor
    func testDifferentScriptBeforeCrossPlatformAndFailedURLSkipped() async throws {
        try await withTestSources { store, _ in
            _ = try await store.importScript(text: """
            /**
             * @name Backup
             */
            const {on,send,EVENT_NAMES} = globalThis.lx
            on(EVENT_NAMES.request, async () => 'https://example.invalid/backup.flac')
            send(EVENT_NAMES.inited,{sources:{tx:{name:'QQ',type:'music',actions:['musicUrl'],qualitys:['flac']}}})
            """)
            let song = sample(.tx)
            let link = try await store.resolvePlayback(for: song, cached: [sample(.kw)], excluding: []) { _ in
                XCTFail("Should use the backup script")
                return []
            }
            XCTAssertEqual(link.scriptName, "Backup")
            let other = try await store.resolvePlayback(for: song, cached: [], excluding: [link.url]) { targets in
                XCTAssertEqual(targets, [.kw])
                return [self.sample(.kw)]
            }
            XCTAssertEqual(other.url.lastPathComponent, "kw.mp3")
        }
    }

    @MainActor
    func testFailureNeverChangesToDifferentSinger() async throws {
        try await withTestSources { store, _ in
            do {
                _ = try await store.resolvePlayback(for: sample(.tx), cached: [], excluding: []) { _ in
                    [self.sample(.kw, singer: "翻唱")]
                }
                XCTFail("Different recording selected")
            } catch let error as LxMusicError {
                XCTAssertTrue(error.actionablePlaybackMessage?.contains("格式") == true)
            }
        }
    }

    func testSafePlaybackFailureMessages() {
        XCTAssertTrue(LxMusicError.requestFailed("请求超时").actionablePlaybackMessage?.contains("超时") == true)
        XCTAssertTrue(LxMusicError.requestFailed("network failure").actionablePlaybackMessage?.contains("网络") == true)
        XCTAssertFalse(LxMusicError.requestFailed("private-value").actionablePlaybackMessage?.contains("private-value") == true)
    }
}

extension LxMusicSourceTests {
    @MainActor
    func testLXAutoplayUsesEnabledCatalogsAndRegistersOnlyPlayableUniqueRecordings() async throws {
        try await withTestSources { sources, script in
            let defaults = autoplayTestDefaults()
            let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: root) }
            let player = NowPlayingModel(queue: [], currentIndex: 0, isPlaying: false, defaults: defaults)
            let container = AppContainer(albumDefaults: defaults, documents: root, store: root, player: player)
            defer { player.shutdownPlayback() }
            let registry = LxSongRegistry(url: root.appending(path: "registry.json"))
            let seed = sample(.tx)
            let next = sample(.kw, title: "下一首")
            let unplayable = LxMusicSong.make(source: .tx, songmid: "low", name: "不支持的音质", singer: "甲",
                               albumName: "", albumId: nil, duration: 20, artworkURL: nil, qualities: [.k128])
            let alternate = LxMusicSong.make(source: .tx, songmid: "other", name: next.name, singer: next.singer,
                                              albumName: "", albumId: nil, duration: 180, artworkURL: nil, qualities: [.k320])
            registry.register([seed])
            let lx = LxMusicIntegration(container: container, sources: sources, registry: registry, defaults: defaults)
            lx.recommendationSearch = { _, targets in
                XCTAssertEqual(targets, [.kw, .tx])
                return [.success(.init(songs: [seed, next, alternate, unplayable, self.sample(.mg)], hasMore: false))]
            }
            let original = lx.item(for: seed)
            player.play([original], from: "测试", shuffled: false)
            XCTAssertTrue(container.supportsSimilarSongs?(original) == true)
            player.toggleAutomaticContinuation()
            await player.recommendationTask?.value
            XCTAssertEqual(player.queue.map(\.id), [seed.id, next.id])
            XCTAssertEqual(registry.song(id: next.id)?.musicInfo, next.musicInfo)
            XCTAssertNil(registry.song(id: alternate.id))
            XCTAssertNil(registry.song(id: unplayable.id))
            let resolved = try await sources.musicURL(for: next)
            XCTAssertEqual(resolved.quality, .k320)
            XCTAssertTrue(container.librarySongs.isEmpty)
            sources.setEnabled(script.id, enabled: false)
            player.autoplayAvailabilityChanged()
            XCTAssertFalse(player.canAutomaticallyContinue)
            XCTAssertEqual(player.queue.map(\.id), [seed.id])
            XCTAssertTrue(player.autoplayPreferred)
            await registry.flush()
        }
    }

    @MainActor
    func testLXLibraryIncludesFavoritesAndPlaylistArtistsWithoutAddingSearchResults() throws {
        let defaults = autoplayTestDefaults()
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let container = AppContainer(albumDefaults: defaults, documents: root, store: root)
        defer { container.player.shutdownPlayback() }
        let registry = LxSongRegistry(url: root.appending(path: "registry.json"))
        let first = sample(.kw, title: "一")
        let second = sample(.tx, title: "二")
        registry.register([first, second, sample(.mg, title: "仅搜索", singer: "其他人")])
        let lx = LxMusicIntegration(container: container, registry: registry, defaults: defaults)
        lx.setOnlineFavorite(first.id, true)
        let list = try XCTUnwrap(container.playlistLibrary.createPlaylist(named: "测试", artwork: .playlist, in: nil))
        container.playlistLibrary.addSongs([lx.item(for: first), lx.item(for: second)], to: list.id)
        XCTAssertEqual(Set(container.librarySongs.map(\.id)), [first.id, second.id])
        XCTAssertEqual(container.librarySongs.count, 2)
        let artist = try XCTUnwrap(container.libraryArtists.first { $0.name == first.singer })
        XCTAssertFalse(artist.isDownloaded)
        XCTAssertEqual(container.libraryArtist(artist.id)?.songs.count, 2)
        let album = try XCTUnwrap(artist.albums.first)
        XCTAssertEqual(container.libraryArtistAlbum(artist.id, albumID: album.id)?.songs.count, 2)
        XCTAssertEqual(container.localArtistRoutes(for: lx.item(for: second)).first?.name, first.singer)
        XCTAssertFalse(container.libraryArtists.contains { $0.name == "其他人" })
    }

    @MainActor
    func testLXDiscoveryKeepsSavedSongMetadataAcrossCacheEvictionAndRelaunch() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let url = root.appending(path: "registry.json")
        let defaults = autoplayTestDefaults()
        let saved = [sample(.kw), sample(.tx), sample(.kg)]
        let registry = LxSongRegistry(url: url)
        registry.register(saved)
        let container = AppContainer(albumDefaults: defaults, documents: root, store: root,
            player: NowPlayingModel(queue: [], currentIndex: 0, isPlaying: false, defaults: defaults))
        defer { container.player.shutdownPlayback() }
        let lx = LxMusicIntegration(container: container, registry: registry, defaults: defaults)
        lx.setOnlineFavorite(saved[0].id, true)
        let list = try XCTUnwrap(container.playlistLibrary.createPlaylist(named: "测试", artwork: .playlist, in: nil))
        container.playlistLibrary.addSongs([lx.item(for: saved[1])], to: list.id)
        container.player.play([lx.item(for: saved[2])], from: "测试", shuffled: false)
        let results = (0...600).map { index in
            LxMusicSong.make(source: .mg, songmid: String(index), name: "搜索结果", singer: "测试",
                             albumName: "", albumId: nil, duration: 90, artworkURL: nil, qualities: [.k320])
        }
        lx.remember(results)
        await registry.flush()
        let restored = LxSongRegistry(url: url)
        for song in saved { XCTAssertEqual(restored.song(id: song.id), song) }
        XCTAssertNil(restored.song(id: results[0].id))
        XCTAssertEqual(restored.allSongs().count, 603)
    }

    @MainActor
    func testLXScriptLyricsKeepWordTimingTranslationAndFilterCreditsOnlyForDisplay() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = LxSourceStore(indexURL: root.appending(path: "index.json"), scriptDirectory: root.appending(path: "scripts"))
        _ = try await store.importScript(text: #"""
        /**
         * @name Test timing
         */
        const {on,send,EVENT_NAMES} = lx
        on(EVENT_NAMES.request, async () => ({
          lyric: '[00:00.00]作词：甲\n[00:01.00]测试',
          lxlyric: '[00:00.00]作词：甲\n[00:01.00]<00:01.00>测<00:01.50>试<00:02.00>',
          tlyric: '[00:01.00]Test'
        }))
        send(EVENT_NAMES.inited,{sources:{kw:{name:'KW',type:'music',actions:['musicUrl','lyric'],qualitys:['320k']}}})
        """#)
        let registry = LxSongRegistry(url: root.appending(path: "registry.json"))
        let song = sample(.kw)
        registry.register([song])
        let container = AppContainer(documents: root, store: root)
        defer { container.player.shutdownPlayback() }
        let lx = LxMusicIntegration(container: container, sources: store, registry: registry, defaults: autoplayTestDefaults())
        await lx.connect()
        let reader = container.referenceLibrary.reader
        let raw = try await reader.load(trackID: song.id)
        XCTAssertEqual(raw.lines.count, 2)
        XCTAssertEqual(raw.lines.last?.words.map(\.start), [1, 1.5])
        let display = try await reader.loadPlayerLyrics(trackID: song.id)
        XCTAssertEqual(display.lines.map(\.text), ["测试"])
        XCTAssertEqual(display.lines.first?.translation, "Test")
    }

    @MainActor
    func testLXAutoMixRejectsIncompleteFileAndReleasesTemporaryAudio() async throws {
        let root = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let files = LxAutoMixFiles(directory: root)
        let (plan, source) = files.playbackAttachments(fileExtension: "flac", quality: .flac)
        let part = plan.makePartialFileURL()
        XCTAssertNotEqual(part, plan.makePartialFileURL())
        try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data([1, 2]).write(to: part)
        plan.onComplete(part, 3)
        do {
            _ = try await source.acquire()
            XCTFail("Truncated stream must never be analyzed")
        } catch OnlineTrackCompletion.Failure.incomplete {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: part.path))
    }
}
