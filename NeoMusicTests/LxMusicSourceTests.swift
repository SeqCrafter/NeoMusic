import XCTest
@testable import NeoMusic

final class LxMusicSourceTests: XCTestCase {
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
