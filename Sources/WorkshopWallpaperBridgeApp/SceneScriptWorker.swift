import Darwin
import Foundation
import JavaScriptCore

/// Never evaluate creator code on the app's main actor. This class is used by
/// the worker entry point and by tests containing only trusted fixture scripts.
final class SceneScriptWorkerRuntime {
    private let context: JSContext
    private let handler: JSValue
    private let textMetrics = SceneTextMetrics()
    /// Room for the fonts and descriptions of large scenes.
    static let maximumMessageBytes = 32 * 1_048_576

    init() throws {
        guard let context = JSContext() else { throw SceneScriptProcessError.unavailable }
        context.exceptionHandler = { _, _ in }
        func load(_ name: String) throws -> JSValue {
            guard let url = Bundle.module.url(forResource: name, withExtension: "js"),
                  let value = context.evaluateScript(try String(contentsOf: url, encoding: .utf8)), !value.isUndefined, context.exception == nil else {
                throw SceneScriptProcessError.unavailable
            }
            return value
        }
        let metrics = textMetrics
        let measure: @convention(block) (Int, String) -> [Double]? = { id, values in metrics.measure(id: id, json: values) }
        let prepare: @convention(block) (Int) -> Void = { id in metrics.prepare(id: id) }
        let encode: @convention(block) (JSValue) -> String = { Self.bytes($0).base64EncodedString() }
        guard let native = JSValue(newObjectIn: context) else { throw SceneScriptProcessError.unavailable }
        native.setObject(measure, forKeyedSubscript: "measure" as NSString)
        native.setObject(prepare, forKeyedSubscript: "prepare" as NSString)
        native.setObject(encode, forKeyedSubscript: "encode" as NSString)
        let runtime = try load("SceneScriptRuntime")
        guard let handler = runtime.call(withArguments: [try load("SceneScriptMath"), try load("SceneScriptObjects"), native]), !handler.isUndefined, context.exception == nil else {
            throw SceneScriptProcessError.invalidResponse
        }
        self.context = context
        self.handler = handler
    }

    /// The memory of a list of numbers a script filled.
    private static func bytes(_ value: JSValue) -> Data {
        guard let context = value.context?.jsGlobalContextRef, let object = JSValueToObject(context, value.jsValueRef, nil) else { return Data() }
        if let start = JSObjectGetTypedArrayBytesPtr(context, object, nil) {
            return Data(bytes: start + JSObjectGetTypedArrayByteOffset(context, object, nil), count: JSObjectGetTypedArrayByteLength(context, object, nil))
        }
        guard let start = JSObjectGetArrayBufferBytesPtr(context, object, nil) else { return Data() }
        return Data(bytes: start, count: JSObjectGetArrayBufferByteLength(context, object, nil))
    }

    func respond(to data: Data) throws -> Data {
        guard data.count <= Self.maximumMessageBytes, var input = String(data: data, encoding: .utf8) else { throw SceneScriptProcessError.invalidResponse }
        context.exception = nil
        if input.contains("\"configure\""), var request = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           var configuration = request["configure"] as? [String: Any] {
            textMetrics.configure(configuration)
            // Scripts have no use for the fonts themselves.
            if configuration.removeValue(forKey: "fonts") != nil {
                request["configure"] = configuration
                input = String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
            }
        }
        guard let result = handler.call(withArguments: [input]), !result.isUndefined, context.exception == nil,
              let output = result.toString()?.data(using: .utf8), output.count <= Self.maximumMessageBytes else {
            throw SceneScriptProcessError.invalidResponse
        }
        return output
    }

    static func run() {
        // An independent watchdog still runs if JavaScript is allocating or looping.
        let watchdog = DispatchSource.makeTimerSource(queue: .global(qos: .utility))
        watchdog.schedule(deadline: .now(), repeating: .milliseconds(50))
        watchdog.setEventHandler {
            var info = mach_task_basic_info()
            var count = mach_msg_type_number_t(MemoryLayout<mach_task_basic_info>.size / MemoryLayout<integer_t>.size)
            let result = withUnsafeMutablePointer(to: &info) { pointer in
                pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                    task_info(mach_task_self_, task_flavor_t(MACH_TASK_BASIC_INFO), $0, &count)
                }
            }
            if result == KERN_SUCCESS, info.resident_size > 256 * 1024 * 1024 { _exit(70) }
        }
        watchdog.resume()
        defer { watchdog.cancel() }
        do {
            let runtime = try SceneScriptWorkerRuntime()
            var pending = Data(), searched = 0
            while true {
                let bytes = FileHandle.standardInput.availableData
                guard !bytes.isEmpty else { return }
                pending.append(bytes)
                guard pending.count <= maximumMessageBytes + 1 else { return }
                while let newline = pending[(pending.startIndex + searched)...].firstIndex(of: 10) {
                    let request = Data(pending[..<newline])
                    pending.removeSubrange(...newline)
                    searched = 0
                    let response = try autoreleasepool { try runtime.respond(to: request) }
                    try FileHandle.standardOutput.write(contentsOf: response + Data([10]))
                }
                searched = pending.count
            }
        } catch { _exit(65) }
    }
}

enum SceneScriptProcessError: Error, LocalizedError {
    case unavailable, stopped, invalidResponse
    var errorDescription: String? {
        switch self {
        case .unavailable: "SceneScript worker is unavailable."
        case .stopped: "SceneScript worker stopped or exceeded its execution limit."
        case .invalidResponse: "SceneScript worker returned invalid or excessive data."
        }
    }
}

/// One serial pipe exchange per scene. close() can interrupt a blocked read from
/// any thread. The lock protects lifetime; the queue owns all pipe I/O.
final class SceneScriptProcess: @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.3xhaust.scene-script-worker", qos: .userInitiated)
    private let lock = NSLock()
    private var process: Process?
    private var closed = false
    private var requestID = 0
    private var activeRequest: Int?
    private var input: FileHandle?
    private var output: FileHandle?

    static func executableURL(in appBundle: Bundle = .main) -> URL? {
        if let url = appBundle.executableURL,
           ["WorkshopWallpaperBridge", "Workshop Wallpaper Bridge"].contains(url.lastPathComponent)
            || appBundle.bundleIdentifier == "dev.3xhaust.WorkshopWallpaperBridge.dev" { return url }
        // XCTest executes in a bundle beside the SwiftPM executable.
        let executable = Bundle.module.bundleURL
        var directory = executable.deletingLastPathComponent()
        for _ in 0..<5 {
            let candidate = directory.appending(path: "WorkshopWallpaperBridge")
            if FileManager.default.isExecutableFile(atPath: candidate.path) { return candidate }
            directory.deleteLastPathComponent()
        }
        return nil
    }

    func exchange(_ data: Data, timeout: TimeInterval = 0.25) async throws -> Data {
        guard data.count <= SceneScriptWorkerRuntime.maximumMessageBytes else { throw SceneScriptProcessError.invalidResponse }
        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [self] in
                do { continuation.resume(returning: try exchangeBlocking(data, timeout: timeout)) }
                catch { close(); continuation.resume(throwing: error) }
            }
        }
    }

    private func exchangeBlocking(_ data: Data, timeout: TimeInterval) throws -> Data {
        lock.lock()
        guard !closed else { lock.unlock(); throw SceneScriptProcessError.stopped }
        if process == nil {
            guard let url = Self.executableURL() else { lock.unlock(); throw SceneScriptProcessError.unavailable }
            let child = Process(), stdinPipe = Pipe(), stdoutPipe = Pipe()
            child.executableURL = url
            child.arguments = ["--scene-script-worker"]
            child.standardInput = stdinPipe
            child.standardOutput = stdoutPipe
            child.standardError = FileHandle.nullDevice
            // The worker does not need the parent's credentials or environment overrides.
            child.environment = ["PATH": "/usr/bin:/bin", "LANG": "en_US.UTF-8"]
            do { try child.run() } catch { lock.unlock(); throw error }
            process = child
            input = stdinPipe.fileHandleForWriting
            output = stdoutPipe.fileHandleForReading
        }
        requestID += 1
        let id = requestID
        activeRequest = id
        let input = self.input!, output = self.output!
        lock.unlock()
        let deadline = DispatchWorkItem { [weak self] in self?.expire(request: id) }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
        defer {
            deadline.cancel()
            lock.lock(); activeRequest = nil; lock.unlock()
        }
        try input.write(contentsOf: data + Data([10]))
        var response = Data()
        while response.count <= SceneScriptWorkerRuntime.maximumMessageBytes {
            let bytes = output.availableData
            guard !bytes.isEmpty else { throw SceneScriptProcessError.stopped }
            response.append(bytes)
            if response.last == 10 {
                response.removeLast()
                guard response.count <= SceneScriptWorkerRuntime.maximumMessageBytes,
                      !response.contains(10) else { throw SceneScriptProcessError.invalidResponse }
                return response
            }
        }
        throw SceneScriptProcessError.invalidResponse
    }

    private func expire(request: Int) {
        lock.lock(); defer { lock.unlock() }
        guard activeRequest == request else { return }
        terminateLocked()
    }

    func close() {
        lock.lock(); defer { lock.unlock() }
        terminateLocked()
    }

    private func terminateLocked() {
        closed = true
        if let process, process.isRunning { kill(process.processIdentifier, SIGKILL) }
    }

    deinit {
        close()
        try? input?.close()
        try? output?.close()
    }
}
