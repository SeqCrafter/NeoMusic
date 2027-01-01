import CommonCrypto
import CryptoKit
import Foundation
import JavaScriptCore
import Security

enum LxMusicError: LocalizedError, Equatable {
    case noSourceAvailable
    case unsupportedSource(String)
    case unsupportedAction(String)
    case invalidScript
    case sourceInitFailed(String)
    case requestFailed(String)
    case unavailable(String)
    case invalidResponse
    case cancelled

    var errorDescription: String? {
        switch self {
        case .noSourceAvailable: "请先在「设置 → 音乐源」导入落雪音乐源脚本。"
        case .unsupportedSource(let source): "当前启用的音乐源脚本不支持 \(source) 平台的歌曲。"
        case .unsupportedAction(let action): "当前音乐源脚本不支持该操作（\(action)）。"
        case .invalidScript: "脚本缺少必需的信息头（@name 等），或文件为空。"
        case .sourceInitFailed(let message): "音乐源脚本初始化失败：\(message)"
        case .requestFailed(let message): "音乐源请求失败：\(message)"
        case .unavailable(let message): "暂无可用音源：\(message)"
        case .invalidResponse: "音乐源返回了无法识别的数据。"
        case .cancelled: "已取消。"
        }
    }
}

struct LxScriptUpdateAlert: Equatable, Sendable {
    let scriptID: String
    let scriptName: String
    let log: String
    let updateURL: String?
}

/// Runs LX Music user API scripts inside JavaScriptCore with the `globalThis.lx` bridge.
final class LxScriptRuntime: @unchecked Sendable {
    private struct PendingRequest {
        let continuation: CheckedContinuation<LxJSON, Error>
    }

    private let scriptID: String
    private let scriptMetadata: LxScriptMetadata
    private let queue = DispatchQueue(label: "com.elsterlee.NeoMusic.lx-script", qos: .userInitiated)
    private let onUpdateAlert: @Sendable (LxScriptUpdateAlert) -> Void
    private let onLog: @Sendable (String) -> Void

    private var context: JSContext?
    private var startup: CheckedContinuation<[String: LxSourceCapabilities], Error>?
    private var initResult: Result<[String: LxSourceCapabilities], Error>?
    private var pending: [String: PendingRequest] = [:]
    private var httpTasks: [String: Task<Void, Never>] = [:]
    private var timerTasks: [String: DispatchWorkItem] = [:]
    private var requestCounter = 0
    private var timerCounter = 0
    private var isClosed = false

    init(scriptID: String, metadata: LxScriptMetadata,
         onUpdateAlert: @escaping @Sendable (LxScriptUpdateAlert) -> Void = { _ in },
         onLog: @escaping @Sendable (String) -> Void = { _ in }) {
        self.scriptID = scriptID
        self.scriptMetadata = metadata
        self.onUpdateAlert = onUpdateAlert
        self.onLog = onLog
    }

    deinit {
        startup?.resume(throwing: LxMusicError.cancelled)
        for pending in pending.values {
            pending.continuation.resume(throwing: LxMusicError.cancelled)
        }
        for task in httpTasks.values { task.cancel() }
        for item in timerTasks.values { item.cancel() }
    }

    private func finishStartup(_ result: Result<[String: LxSourceCapabilities], Error>) {
        let waiter = startup
        startup = nil
        waiter?.resume(with: result)
    }

    func start(script: String) async throws -> [String: LxSourceCapabilities] {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard self.context == nil else {
                    continuation.resume(throwing: LxMusicError.sourceInitFailed("脚本已启动"))
                    return
                }
                do {
                    try self.startOnQueue(script: script)
                    self.startup = continuation
                    if let result = self.initResult {
                        self.finishStartup(result)
                    } else {
                        self.queue.asyncAfter(deadline: .now() + 15) { [weak self] in
                            self?.finishStartup(.failure(LxMusicError.sourceInitFailed("等待脚本初始化超时")))
                        }
                    }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    func request(source: LxSourceKey, action: String, info: LxJSON, timeout: TimeInterval = 20) async throws -> LxJSON {
        try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                guard !self.isClosed, let context = self.context else {
                    continuation.resume(throwing: LxMusicError.cancelled)
                    return
                }
                self.requestCounter += 1
                let key = "request_\(self.requestCounter)"
                self.pending[key] = PendingRequest(continuation: continuation)
                let payload: LxJSON = .object([
                    "source": .string(source.rawValue),
                    "action": .string(action),
                    "info": info
                ])
                guard let payloadText = payload.jsonString() else {
                    if let pending = self.pending.removeValue(forKey: key) {
                        pending.continuation.resume(throwing: LxMusicError.invalidResponse)
                    }
                    return
                }
                context.evaluateScript("globalThis.__lxDispatchRequest(\(Self.jsString(key)), \(Self.jsString(payloadText)));")
                if let exception = context.exception {
                    context.exception = nil
                    if let pending = self.pending.removeValue(forKey: key) {
                        pending.continuation.resume(throwing: LxMusicError.requestFailed(exception.toString() ?? "脚本调用失败"))
                    }
                    return
                }
                self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in
                    guard let self, let pending = self.pending.removeValue(forKey: key) else { return }
                    pending.continuation.resume(throwing: LxMusicError.requestFailed("请求超时"))
                }
            }
        }
    }

    func close() {
        queue.async { [self] in
            isClosed = true
            finishStartup(.failure(LxMusicError.cancelled))
            for pending in pending.values {
                pending.continuation.resume(throwing: LxMusicError.cancelled)
            }
            pending.removeAll()
            for task in httpTasks.values { task.cancel() }
            httpTasks.removeAll()
            for item in timerTasks.values { item.cancel() }
            timerTasks.removeAll()
            if let context {
                context.evaluateScript("globalThis.__lxDispatchRequest = function () {}; globalThis.__lxOnHttpResponse = function () {};")
            }
            context = nil
        }
    }

    // MARK: - Script lifecycle (queue confined)

    private func startOnQueue(script: String) throws {
        guard !isClosed else { throw LxMusicError.cancelled }
        guard let context = JSContext() else {
            throw LxMusicError.sourceInitFailed("无法创建 JavaScript 运行环境")
        }
        self.context = context
        initResult = nil
        installNativeFunctions(on: context)
        context.evaluateScript(Self.glueScript)
        if let exception = context.exception {
            context.exception = nil
            throw LxMusicError.sourceInitFailed(exception.toString() ?? "初始化脚本环境失败")
        }
        let info: LxJSON = .object([
            "name": .string(scriptMetadata.name),
            "description": .string(scriptMetadata.description ?? ""),
            "version": .string(scriptMetadata.version ?? ""),
            "author": .string(scriptMetadata.author ?? ""),
            "homepage": .string(scriptMetadata.homepage ?? ""),
            "rawScript": .string(script)
        ])
        if let infoJSON = info.jsonString() {
            context.evaluateScript("globalThis.lx.currentScriptInfo = \(infoJSON);")
        }
        var source = script
        if source.hasPrefix("\u{FEFF}") { source.removeFirst() }
        context.evaluateScript(source, withSourceURL: URL(string: "neolx://\(scriptID)/source.js"))
        if let exception = context.exception {
            context.exception = nil
            throw LxMusicError.sourceInitFailed(exception.toString() ?? "脚本执行失败")
        }
    }

    private func handleInited(json: String) {
        guard initResult == nil else { return }
        defer {
            if let result = initResult { finishStartup(result) }
        }
        guard let value = LxJSON.parse(json) else {
            initResult = .failure(LxMusicError.sourceInitFailed("inited 数据格式错误"))
            return
        }
        var capabilities: [String: LxSourceCapabilities] = [:]
        if let sources = value["sources"]?.dictionary {
            for (key, sourceValue) in sources {
                guard let sourceKey = LxSourceKey(rawValue: key) else { continue }
                guard sourceValue["type"]?.stringValue == "music" else { continue }
                let actions = (sourceValue["actions"]?.array ?? [])
                    .compactMap { $0.stringValue }
                    .filter { [LxSourceCapabilities.musicURL, LxSourceCapabilities.lyric, LxSourceCapabilities.pic].contains($0) }
                let qualitys = (sourceValue["qualitys"]?.array ?? [])
                    .compactMap { LxMusicQuality.parse($0.stringValue) }
                // Online platforms require playback, but may also provide timed lyrics and artwork.
                guard !actions.isEmpty, sourceKey == .local ||
                        (actions.contains(LxSourceCapabilities.musicURL) && !qualitys.isEmpty) else { continue }
                capabilities[key] = LxSourceCapabilities(actions: actions, qualitys: qualitys)
            }
        }
        guard !capabilities.isEmpty else {
            initResult = .failure(LxMusicError.sourceInitFailed("脚本没有声明可用的音乐源"))
            return
        }
        initResult = .success(capabilities)
    }

    private func installNativeFunctions(on context: JSContext) {
        func expose(_ name: String, _ block: AnyObject) {
            context.setObject(block, forKeyedSubscript: name as NSString)
        }
        let inited: @convention(block) (JSValue) -> Void = { [weak self] value in
            self?.handleInited(json: value.toString() ?? "{}")
        }
        let updateAlert: @convention(block) (JSValue) -> Void = { [weak self] value in
            guard let self, let json = LxJSON.parse(value.toString() ?? "{}") else { return }
            let log = String((json["log"]?.stringValue ?? "").prefix(1024))
            let updateURL = json["updateUrl"]?.stringValue
            guard !log.isEmpty else { return }
            self.onUpdateAlert(LxScriptUpdateAlert(scriptID: self.scriptID, scriptName: self.scriptMetadata.name,
                                                   log: log, updateURL: updateURL))
        }
        let log: @convention(block) (JSValue, JSValue) -> Void = { [weak self] level, message in
            let line = "[\(level.toString() ?? "info")] \(String((message.toString() ?? "").prefix(2048)))"
            self?.onLog(line)
        }
        let resolve: @convention(block) (JSValue, JSValue) -> Void = { [weak self] key, valueJSON in
            guard let self, let keyText = key.toString(), let pending = self.pending.removeValue(forKey: keyText) else { return }
            guard let value = LxJSON.parse(valueJSON.toString() ?? "") else {
                pending.continuation.resume(throwing: LxMusicError.invalidResponse)
                return
            }
            pending.continuation.resume(returning: value)
        }
        let reject: @convention(block) (JSValue, JSValue) -> Void = { [weak self] key, message in
            guard let self, let keyText = key.toString(), let pending = self.pending.removeValue(forKey: keyText) else { return }
            pending.continuation.resume(throwing: LxMusicError.requestFailed(message.toString() ?? "脚本返回错误"))
        }
        let httpRequest: @convention(block) (JSValue, JSValue) -> Void = { [weak self] key, payloadJSON in
            guard let self, let keyText = key.toString() else { return }
            self.performHTTP(key: keyText, payloadJSON: payloadJSON.toString() ?? "{}")
        }
        let cancelHTTP: @convention(block) (JSValue) -> Void = { [weak self] key in
            guard let self, let keyText = key.toString() else { return }
            self.httpTasks.removeValue(forKey: keyText)?.cancel()
        }
        let setTimeout: @convention(block) (JSValue, JSValue) -> Void = { [weak self] idValue, delayValue in
            guard let self, let id = idValue.toString() else { return }
            let delay = min(max(Double(delayValue.toString() ?? "0") ?? 0, 0), 60_000)
            let item = DispatchWorkItem { [weak self] in
                guard let self, let context = self.context else { return }
                self.timerTasks.removeValue(forKey: id)
                context.evaluateScript("globalThis.__lxFireTimeout(\(Self.jsString(id)));")
                if context.exception != nil { context.exception = nil }
            }
            self.timerTasks[id] = item
            self.queue.asyncAfter(deadline: .now() + delay / 1000, execute: item)
        }
        let clearTimeout: @convention(block) (JSValue) -> Void = { [weak self] idValue in
            guard let self, let id = idValue.toString() else { return }
            self.timerTasks.removeValue(forKey: id)?.cancel()
        }
        let md5: @convention(block) (JSValue) -> Void = { [weak self] input in
            guard let self, let context = self.context else { return }
            let text = input.toString() ?? ""
            let digest = Insecure.MD5.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
            self.storeNativeValue(LxJSON.string(digest), in: context)
        }
        let sha1: @convention(block) (JSValue) -> Void = { [weak self] input in
            guard let self, let context = self.context else { return }
            let text = input.toString() ?? ""
            let digest = Insecure.SHA1.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
            self.storeNativeValue(LxJSON.string(digest), in: context)
        }
        let aes: @convention(block) (JSValue, JSValue, JSValue, JSValue) -> Void = { [weak self] dataValue, modeValue, keyValue, ivValue in
            guard let self, let context = self.context else { return }
            let data = Data(base64Encoded: dataValue.toString() ?? "") ?? Data()
            let key = Data(base64Encoded: keyValue.toString() ?? "") ?? Data()
            let iv = Data(base64Encoded: ivValue.toString() ?? "") ?? Data()
            let mode = modeValue.toString() ?? "cbc"
            let output = Self.aesEncrypt(data: data, key: key, iv: iv, mode: mode)
            self.storeNativeValue(.string(output?.base64EncodedString() ?? ""), in: context)
        }
        let rsa: @convention(block) (JSValue, JSValue) -> Void = { [weak self] dataValue, keyValue in
            guard let self, let context = self.context else { return }
            let data = Data(base64Encoded: dataValue.toString() ?? "") ?? Data()
            let key = keyValue.toString() ?? ""
            let output = Self.rsaEncrypt(data: data, publicKeyBase64: key)
            self.storeNativeValue(.string(output?.base64EncodedString() ?? ""), in: context)
        }
        let base64Encode: @convention(block) (JSValue) -> Void = { [weak self] input in
            guard let self, let context = self.context else { return }
            let data = Data((input.toString() ?? "").utf8)
            self.storeNativeValue(.string(data.base64EncodedString()), in: context)
        }
        expose("__lxNativeInited", unsafeBitCast(inited, to: AnyObject.self))
        expose("__lxNativeUpdateAlert", unsafeBitCast(updateAlert, to: AnyObject.self))
        expose("__lxNativeLog", unsafeBitCast(log, to: AnyObject.self))
        expose("__lxNativeResolve", unsafeBitCast(resolve, to: AnyObject.self))
        expose("__lxNativeReject", unsafeBitCast(reject, to: AnyObject.self))
        expose("__lxNativeHttpRequest", unsafeBitCast(httpRequest, to: AnyObject.self))
        expose("__lxNativeCancelHttp", unsafeBitCast(cancelHTTP, to: AnyObject.self))
        expose("__lxNativeSetTimeout", unsafeBitCast(setTimeout, to: AnyObject.self))
        expose("__lxNativeClearTimeout", unsafeBitCast(clearTimeout, to: AnyObject.self))
        expose("__lxNativeMD5", unsafeBitCast(md5, to: AnyObject.self))
        expose("__lxNativeSHA1", unsafeBitCast(sha1, to: AnyObject.self))
        expose("__lxNativeAES", unsafeBitCast(aes, to: AnyObject.self))
        expose("__lxNativeRSA", unsafeBitCast(rsa, to: AnyObject.self))
        expose("__lxNativeBase64Encode", unsafeBitCast(base64Encode, to: AnyObject.self))
    }

    private func storeNativeValue(_ value: LxJSON, in context: JSContext) {
        let literal = value.jsonString() ?? "\"\""
        context.evaluateScript("globalThis.__lxNativeValue = \(literal);")
        if context.exception != nil { context.exception = nil }
    }

    private static func jsString(_ value: String) -> String {
        if let text = LxJSON.string(value).jsonString() { return text }
        let escaped = value.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }

    // MARK: - HTTP bridge

    private struct HTTPRequestOptions {
        let url: URL
        let method: String
        let headers: [String: String]
        let body: Data?
        let timeout: TimeInterval
        let binary: Bool
    }

    private func performHTTP(key: String, payloadJSON: String) {
        guard let payload = LxJSON.parse(payloadJSON) else {
            deliverHTTP(key: key, response: .object(["error": .string("请求参数格式错误")]))
            return
        }
        do {
            let options = try Self.makeRequestOptions(payload)
            let request = Self.makeURLRequest(options)
            let task = Task.detached(priority: .userInitiated) { [weak self] in
                guard let self else { return }
                do {
                    let (data, response) = try await URLSession.shared.data(for: request)
                    try Task.checkCancellation()
                    let http = response as? HTTPURLResponse
                    var headers: [String: String] = [:]
                    for (name, value) in http?.allHeaderFields ?? [:] {
                        headers[String(describing: name)] = String(describing: value)
                    }
                    var body: LxJSON = .object([:])
                    if options.binary {
                        body = .object(["body": .string(""), "bodyBase64": .string(data.base64EncodedString()), "binary": .bool(true)])
                    } else {
                        let text = String(data: data, encoding: .utf8)
                            ?? String(data: data, encoding: .isoLatin1)
                            ?? ""
                        body = .object(["body": .string(text), "binary": .bool(false)])
                    }
                    let status = http?.statusCode ?? 0
                    let statusMessage = http.map { HTTPURLResponse.localizedString(forStatusCode: $0.statusCode) } ?? ""
                    var merged = body.dictionary ?? [:]
                    merged["statusCode"] = .number(Double(status))
                    merged["statusMessage"] = .string(statusMessage)
                    merged["headers"] = .object(headers.mapValues { .string($0) })
                    merged["url"] = .string(http?.url?.absoluteString ?? options.url.absoluteString)
                    let finalResponse = LxJSON.object(merged)
                    self.queue.async {
                        self.httpTasks.removeValue(forKey: key)
                        self.deliverHTTP(key: key, response: finalResponse)
                    }
                } catch is CancellationError {
                    self.queue.async { self.httpTasks.removeValue(forKey: key) }
                } catch {
                    self.queue.async {
                        self.httpTasks.removeValue(forKey: key)
                        self.deliverHTTP(key: key, response: .object(["error": .string(error.localizedDescription)]))
                    }
                }
            }
            httpTasks[key] = task
        } catch {
            deliverHTTP(key: key, response: .object(["error": .string(error.localizedDescription)]))
        }
    }

    private func deliverHTTP(key: String, response: LxJSON) {
        guard let context, let responseJSON = response.jsonString() else { return }
        context.evaluateScript("globalThis.__lxOnHttpResponse(\(Self.jsString(key)), \(Self.jsString(responseJSON)));")
        if context.exception != nil { context.exception = nil }
    }

    private static func makeRequestOptions(_ payload: LxJSON) throws -> HTTPRequestOptions {
        guard let urlText = payload["url"]?.stringValue, let url = URL(string: urlText) else {
            throw LxMusicError.requestFailed("无效的请求地址")
        }
        let raw = payload["options"] ?? .object([:])
        let method = (raw["method"]?.stringValue ?? "GET").uppercased()
        var headers: [String: String] = [:]
        if let given = raw["headers"]?.dictionary {
            for (key, value) in given {
                if let text = value.stringValue { headers[key] = text }
            }
        }
        if headers["User-Agent"] == nil, headers["user-agent"] == nil {
            headers["User-Agent"] = "Mozilla/5.0 (Windows NT 10.0; WOW64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/69.0.3497.100 Safari/537.36"
        }
        if headers["Accept"] == nil, headers["accept"] == nil {
            headers["Accept"] = "application/json"
        }
        var body: Data?
        if ["POST", "PUT", "PATCH", "DELETE"].contains(method) {
            let hasContentType = headers.keys.contains { $0.lowercased() == "content-type" }
            if let form = raw["form"]?.dictionary {
                if !hasContentType { headers["Content-Type"] = "application/x-www-form-urlencoded" }
                body = Data(Self.encodeForm(form).utf8)
            } else if let formData = raw["formData"]?.dictionary {
                let boundary = "NeoMusic-\(UUID().uuidString)"
                headers = headers.filter { $0.key.lowercased() != "content-type" }
                headers["Content-Type"] = "multipart/form-data; boundary=\(boundary)"
                var parts = ""
                for key in formData.keys.sorted() {
                    guard !key.contains(where: { $0.isNewline || $0 == "\"" || $0 == "\\" }),
                          let field = formData[key] else { throw LxMusicError.invalidScript }
                    parts += "--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n"
                    parts += (field.stringValue ?? field.jsonString() ?? "") + "\r\n"
                }
                body = Data((parts + "--\(boundary)--\r\n").utf8)
            } else if let value = raw["body"] {
                if !hasContentType { headers["Content-Type"] = "application/json" }
                if case .string(let text) = value {
                    body = Data(text.utf8)
                } else {
                    body = Data((value.jsonString() ?? "").utf8)
                }
            } else if !hasContentType {
                headers["Content-Type"] = "application/json"
            }
        } else if let value = raw["body"] {
            if case .string(let text) = value { body = Data(text.utf8) }
            else { body = Data((value.jsonString() ?? "").utf8) }
        }
        let timeoutMilliseconds = raw["timeout"]?.doubleValue ?? 13_000
        let timeout = min(max(timeoutMilliseconds / 1000, 1), 60)
        let binary = raw["binary"]?.boolValue == true
        return HTTPRequestOptions(url: url, method: method, headers: headers, body: body, timeout: timeout, binary: binary)
    }

    private static func makeURLRequest(_ options: HTTPRequestOptions) -> URLRequest {
        var request = URLRequest(url: options.url, timeoutInterval: options.timeout)
        request.httpMethod = options.method
        for (key, value) in options.headers { request.setValue(value, forHTTPHeaderField: key) }
        request.httpBody = options.body
        return request
    }

    private static func encodeForm(_ form: [String: LxJSON]) -> String {
        form.keys.sorted().compactMap { key -> String? in
            guard let value = form[key]?.stringValue else { return nil }
            return "\(encodeComponent(key))=\(encodeComponent(value))"
        }.joined(separator: "&")
    }

    private static func encodeComponent(_ value: String) -> String {
        var allowed = CharacterSet()
        allowed.insert(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: - Crypto helpers

    private static func aesEncrypt(data: Data, key: Data, iv: Data, mode: String) -> Data? {
        guard !data.isEmpty else { return Data() }
        var keyBytes = [UInt8](key.prefix(kCCKeySizeAES128))
        if keyBytes.count < kCCKeySizeAES128 { keyBytes += Array(repeating: 0, count: kCCKeySizeAES128 - keyBytes.count) }
        var ivBytes = [UInt8](iv.prefix(kCCBlockSizeAES128))
        if ivBytes.count < kCCBlockSizeAES128 { ivBytes += Array(repeating: 0, count: kCCBlockSizeAES128 - ivBytes.count) }
        let isECB = mode.lowercased() == "ecb"
        let options = CCOptions(isECB ? kCCOptionECBMode : kCCOptionPKCS7Padding)
        var output = [UInt8](repeating: 0, count: data.count + kCCBlockSizeAES128)
        var outputLength = 0
        let input = [UInt8](data)
        let status = CCCrypt(CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithmAES), options,
                             keyBytes, kCCKeySizeAES128, isECB ? nil : ivBytes,
                             input, input.count, &output, output.count, &outputLength)
        guard status == kCCSuccess else { return nil }
        return Data(output.prefix(outputLength))
    }

    private static func rsaEncrypt(data: Data, publicKeyBase64: String) -> Data? {
        guard !data.isEmpty,
              let der = Data(base64Encoded: publicKeyBase64, options: [.ignoreUnknownCharacters]) else { return nil }
        let attributes: [CFString: Any] = [
            kSecAttrKeyType: kSecAttrKeyTypeRSA,
            kSecAttrKeyClass: kSecAttrKeyClassPublic
        ]
        var error: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(der as CFData, attributes as CFDictionary, &error) else { return nil }
        let blockSize = SecKeyGetBlockSize(key)
        guard data.count <= blockSize else { return nil }
        let input = data.count < blockSize ? Data(count: blockSize - data.count) + data : data
        guard let encrypted = SecKeyCreateEncryptedData(key, .rsaEncryptionRaw, input as CFData, &error) else { return nil }
        return encrypted as Data
    }

    // MARK: - JavaScript glue

    private static let glueScript = #"""
    (function () {
      'use strict';
      function nativeString(fn) {
        var args = Array.prototype.slice.call(arguments, 1);
        globalThis.__lxNativeValue = '';
        fn.apply(null, args);
        return globalThis.__lxNativeValue;
      }
      var BASE64_CHARS = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/';
      function bytesToBase64(bytes) {
        var result = '';
        var length = bytes.length;
        var i = 0;
        while (i < length) {
          var a = bytes[i++];
          var b = i < length ? bytes[i++] : -1;
          var c = i < length ? bytes[i++] : -1;
          result += BASE64_CHARS.charAt(a >> 2);
          result += BASE64_CHARS.charAt(((a & 3) << 4) | (b < 0 ? 0 : b >> 4));
          result += b < 0 ? '=' : BASE64_CHARS.charAt(((b & 15) << 2) | (c < 0 ? 0 : c >> 6));
          result += c < 0 ? '=' : BASE64_CHARS.charAt(c & 63);
        }
        return result;
      }
      function base64ToBytes(base64) {
        var str = String(base64 || '').replace(/[\s=]/g, '');
        var bytes = [];
        var buffer = 0;
        var bits = 0;
        for (var i = 0; i < str.length; i++) {
          var value = BASE64_CHARS.indexOf(str.charAt(i));
          if (value < 0) continue;
          buffer = (buffer << 6) | value;
          bits += 6;
          if (bits >= 8) {
            bits -= 8;
            bytes.push((buffer >> bits) & 255);
          }
        }
        return new Uint8Array(bytes);
      }
      function stringToBytes(str) {
        var bytes = [];
        for (var i = 0; i < str.length; i++) {
          var code = str.charCodeAt(i);
          if (code >= 0xD800 && code <= 0xDBFF && i + 1 < str.length) {
            var next = str.charCodeAt(i + 1);
            if (next >= 0xDC00 && next <= 0xDFFF) {
              code = 0x10000 + ((code - 0xD800) << 10) + (next - 0xDC00);
              i++;
            }
          }
          if (code < 0x80) {
            bytes.push(code);
          } else if (code < 0x800) {
            bytes.push(0xC0 | (code >> 6), 0x80 | (code & 0x3F));
          } else if (code < 0x10000) {
            bytes.push(0xE0 | (code >> 12), 0x80 | ((code >> 6) & 0x3F), 0x80 | (code & 0x3F));
          } else {
            bytes.push(0xF0 | (code >> 18), 0x80 | ((code >> 12) & 0x3F), 0x80 | ((code >> 6) & 0x3F), 0x80 | (code & 0x3F));
          }
        }
        return new Uint8Array(bytes);
      }
      function bytesToString(bytes) {
        var out = '';
        var i = 0;
        while (i < bytes.length) {
          var first = bytes[i++];
          if (first < 0x80) { out += String.fromCharCode(first); continue; }
          var code;
          var extra;
          if ((first & 0xE0) === 0xC0) { code = first & 0x1F; extra = 1; }
          else if ((first & 0xF0) === 0xE0) { code = first & 0x0F; extra = 2; }
          else if ((first & 0xF8) === 0xF0) { code = first & 0x07; extra = 3; }
          else { out += String.fromCharCode(first); continue; }
          if (i + extra > bytes.length) { out += String.fromCharCode(first); break; }
          for (var j = 0; j < extra; j++) { code = (code << 6) | (bytes[i++] & 0x3F); }
          if (code > 0xFFFF) {
            code -= 0x10000;
            out += String.fromCharCode(0xD800 + (code >> 10), 0xDC00 + (code & 0x3FF));
          } else {
            out += String.fromCharCode(code);
          }
        }
        return out;
      }
      function normalizeBytes(value) {
        if (!value) return null;
        if (Array.isArray(value)) return value;
        if (value instanceof Uint8Array) return value;
        if (ArrayBuffer.isView(value)) return new Uint8Array(value.buffer, value.byteOffset, value.byteLength);
        return null;
      }
      function toBase64(value) {
        if (typeof value === 'string') return bytesToBase64(stringToBytes(value));
        var bytes = normalizeBytes(value);
        if (bytes) return bytesToBase64(bytes);
        throw new Error('Unsupported data type: ' + typeof value);
      }
      var utils = {
        buffer: {
          from: function (input, encoding) {
            if (typeof input === 'string') {
              if (encoding === 'base64') return base64ToBytes(input);
              if (encoding === 'hex') {
                var bytes = [];
                var hex = input.replace(/[^0-9a-fA-F]/g, '');
                for (var i = 0; i < hex.length; i += 2) bytes.push(parseInt(hex.slice(i, i + 2), 16));
                return new Uint8Array(bytes);
              }
              return stringToBytes(input);
            }
            var normalized = normalizeBytes(input);
            if (normalized) return new Uint8Array(normalized);
            throw new Error('Unsupported input type for buffer.from');
          },
          bufToString: function (buf, format) {
            var bytes = normalizeBytes(buf);
            if (!bytes) throw new Error('Input is not a valid buffer');
            if (format === 'hex') {
              var hex = '';
              for (var i = 0; i < bytes.length; i++) {
                var part = Number(bytes[i]).toString(16);
                hex += part.length < 2 ? '0' + part : part;
              }
              return hex;
            }
            if (format === 'base64') return bytesToBase64(bytes);
            if (format === 'binary') {
              var binary = '';
              for (var j = 0; j < bytes.length; j++) binary += String.fromCharCode(bytes[j]);
              return binary;
            }
            return bytesToString(bytes);
          }
        },
        crypto: {
          md5: function (str) {
            if (typeof str !== 'string') throw new Error('param required a string');
            return nativeString(__lxNativeMD5, str);
          },
          sha1: function (str) {
            if (typeof str !== 'string') throw new Error('param required a string');
            return nativeString(__lxNativeSHA1, str);
          },
          randomBytes: function (size) {
            var count = Number(size) || 0;
            var bytes = new Uint8Array(count);
            for (var i = 0; i < count; i++) bytes[i] = Math.floor(Math.random() * 256);
            return bytes;
          },
          aesEncrypt: function (buffer, mode, key, iv) {
            var data = toBase64(buffer);
            var keyData = toBase64(key);
            var ivData = (iv === undefined || iv === null) ? '' : toBase64(iv);
            var normalizedMode = String(mode || '').toLowerCase();
            if (normalizedMode !== 'aes-128-cbc' && normalizedMode !== 'aes-128-ecb') {
              throw new Error('Unsupported AES mode: ' + mode);
            }
            var result = nativeString(__lxNativeAES, data, normalizedMode === 'aes-128-cbc' ? 'cbc' : 'ecb', keyData, ivData);
            if (!result) throw new Error('AES encrypt failed');
            return base64ToBytes(result);
          },
          rsaEncrypt: function (buffer, key) {
            if (typeof key !== 'string') throw new Error('Invalid RSA key');
            var clean = key.replace(/-----BEGIN PUBLIC KEY-----/g, '').replace(/-----END PUBLIC KEY-----/g, '').replace(/\s+/g, '');
            var result = nativeString(__lxNativeRSA, toBase64(buffer), clean);
            if (!result) throw new Error('RSA encrypt failed');
            return base64ToBytes(result);
          }
        },
        zlib: {
          inflate: function () { return Promise.reject(new Error('zlib.inflate is not available')); },
          deflate: function () { return Promise.reject(new Error('zlib.deflate is not available')); }
        }
      };
      var globalEvents = {};
      var httpCallbacks = {};
      var httpCounter = 0;
      var timeoutCallbacks = {};
      var timeoutCounter = 0;
      var lx = {
        version: '2.0.0',
        env: 'mobile',
        EVENT_NAMES: { request: 'request', inited: 'inited', updateAlert: 'updateAlert' },
        currentScriptInfo: { name: '', description: '', version: '', author: '', homepage: '', rawScript: '' },
        on: function (eventName, handler) {
          if (eventName === 'request') {
            globalEvents.request = handler;
            return Promise.resolve();
          }
          return Promise.reject(new Error('The event is not supported: ' + eventName));
        },
        send: function (eventName, data) {
          if (eventName === 'inited') {
            __lxNativeInited(JSON.stringify(data || {}));
            return Promise.resolve();
          }
          if (eventName === 'updateAlert') {
            __lxNativeUpdateAlert(JSON.stringify(data || {}));
            return Promise.resolve();
          }
          return Promise.reject(new Error('The event is not supported: ' + eventName));
        },
        request: function (url, options, callback) {
          var key = 'http_' + (++httpCounter);
          var cb = typeof callback === 'function' ? callback : null;
          if (cb) httpCallbacks[key] = cb;
          try {
            __lxNativeHttpRequest(key, JSON.stringify({ url: String(url), options: options || {} }));
          } catch (err) {
            delete httpCallbacks[key];
            if (cb) cb(err, null, null);
          }
          return function () {
            delete httpCallbacks[key];
            __lxNativeCancelHttp(key);
          };
        },
        utils: utils
      };
      globalThis.lx = lx;
      globalThis.console = {
        log: function () { __lxNativeLog('info', Array.prototype.map.call(arguments, String).join(' ')); },
        info: function () { __lxNativeLog('info', Array.prototype.map.call(arguments, String).join(' ')); },
        debug: function () { __lxNativeLog('info', Array.prototype.map.call(arguments, String).join(' ')); },
        warn: function () { __lxNativeLog('warn', Array.prototype.map.call(arguments, String).join(' ')); },
        error: function () { __lxNativeLog('error', Array.prototype.map.call(arguments, String).join(' ')); }
      };
      globalThis.setTimeout = function (callback, timeout) {
        if (typeof callback !== 'function') throw new Error('callback required a function');
        var params = Array.prototype.slice.call(arguments, 2);
        var id = ++timeoutCounter;
        timeoutCallbacks[id] = function () { callback.apply(globalThis, params); };
        var delay = typeof timeout === 'number' && timeout > 0 ? timeout : 0;
        __lxNativeSetTimeout(String(id), String(delay));
        return id;
      };
      globalThis.clearTimeout = function (id) {
        delete timeoutCallbacks[id];
        __lxNativeClearTimeout(String(id));
      };
      globalThis.__lxFireTimeout = function (id) {
        var callback = timeoutCallbacks[id];
        delete timeoutCallbacks[id];
        if (typeof callback === 'function') callback();
      };
      globalThis.__lxOnHttpResponse = function (key, responseJSON) {
        var callback = httpCallbacks[key];
        delete httpCallbacks[key];
        if (typeof callback !== 'function') return;
        var resp;
        try { resp = JSON.parse(responseJSON); } catch (err) { callback(new Error('Invalid response'), null, null); return; }
        if (resp.error) { callback(new Error(String(resp.error)), null, null); return; }
        var body = resp.body;
        if (resp.bodyBase64) {
          body = base64ToBytes(resp.bodyBase64);
        } else if (!resp.binary) {
          try { body = JSON.parse(resp.body); } catch (err) {}
        }
        var response = {
          statusCode: resp.statusCode,
          statusMessage: resp.statusMessage || '',
          headers: resp.headers || {},
          body: body,
          url: resp.url || ''
        };
        callback(null, response, response.body);
      };
      globalThis.__lxDispatchRequest = function (key, payloadJSON) {
        var payload;
        try { payload = JSON.parse(payloadJSON); } catch (err) { __lxNativeReject(key, 'Invalid request'); return; }
        var handler = globalEvents.request;
        if (typeof handler !== 'function') { __lxNativeReject(key, 'Request event is not defined'); return; }
        function fail(error) {
          var message = error && error.message ? String(error.message) : String(error);
          __lxNativeReject(key, message);
        }
        var result;
        try {
          result = handler.call(lx, payload);
        } catch (err) { fail(err); return; }
        Promise.resolve(result).then(function (value) {
          var text;
          try { text = JSON.stringify(value === undefined ? null : value); } catch (err) { fail(err); return; }
          if (typeof text !== 'string') { __lxNativeReject(key, 'Invalid result'); return; }
          __lxNativeResolve(key, text);
        }, function (err) { fail(err); });
      };
    })();
    """#
}
