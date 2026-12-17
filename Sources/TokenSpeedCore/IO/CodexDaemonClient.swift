import Foundation
import Network

/// Listens to the terminal sessions CodeX's background service is running, to see replies as they stream.
/// Only while its counters aren't switched on: `CodexMeter` tells more, and never hears a word of the reply.
///
/// The app-server protocol is documented, but its WebSocket transport is marked experimental, so any
/// surprise here just ends the live numbers: `CodexSource` still reports every finished request.
///
/// It only ever listens. The server also asks its clients questions, such as whether a command may run;
/// those belong to the person in the terminal and are never answered here.
final class CodexDaemonClient: @unchecked Sendable {
    enum Event: Sendable {
        /// One more piece of visible text; CodeX streams token by token.
        case delta(thread: String)
        case thinking(thread: String)
        case attention(thread: String, waiting: Bool)
    }

    // Everything mutable is confined to `queue`.
    private let queue = DispatchQueue(label: "app.tokenspeed.codex")
    private let socketPath: String
    private let onEvent: @Sendable (Event) -> Void
    private var connection: NWConnection?
    private var buffer = Data()
    private var message = Data()
    private var isReady = false
    private var isInitialized = false
    private var nextID = 0
    private var pending: [Int: (JSONObject) -> Void] = [:]
    private var wanted: Set<String> = []
    private var attached: Set<String> = []
    private var lastAttempt = Date.distantPast

    init(socketPath: String, onEvent: @escaping @Sendable (Event) -> Void) {
        self.socketPath = socketPath
        self.onEvent = onEvent
    }

    /// The threads worth listening to right now. Called again and again; does nothing when nothing changed.
    func follow(_ threads: Set<String>) {
        queue.async { [self] in
            wanted = threads
            for thread in attached.subtracting(threads) {
                attached.remove(thread)
                call("thread/unsubscribe", ["threadId": thread])
            }
            if threads.isEmpty { return }
            if connection == nil { connect() } else if isInitialized { attach() }
        }
    }

    func stop() { queue.async { self.disconnect() } }

    private func connect() {
        guard Date().timeIntervalSince(lastAttempt) > 5, FileManager.default.fileExists(atPath: socketPath) else { return }
        lastAttempt = Date()
        let connection = NWConnection(to: .unix(path: socketPath), using: .tcp)
        self.connection = connection
        connection.stateUpdateHandler = { [weak self] state in
            switch state {
            case .ready: self?.handshake()
            case .failed, .waiting, .cancelled: self?.disconnect()
            default: break
            }
        }
        connection.start(queue: queue)
        receive(from: connection)
    }

    private func disconnect() {
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        (buffer, message) = (Data(), Data())
        (isReady, isInitialized) = (false, false)
        pending = [:]
        attached = []
    }

    private func receive(from connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, isComplete, error in
            guard let self, self.connection === connection else { return }
            if let data {
                self.buffer.append(data)
                self.parse()
            }
            if isComplete || error != nil { return self.disconnect() }
            self.receive(from: connection)
        }
    }

    // MARK: WebSocket

    private func handshake() {
        let key = Data((0..<16).map { _ in UInt8.random(in: 0...255) }).base64EncodedString()
        let request = "GET / HTTP/1.1\r\nHost: localhost\r\nUpgrade: websocket\r\nConnection: Upgrade\r\n"
            + "Sec-WebSocket-Key: \(key)\r\nSec-WebSocket-Version: 13\r\n\r\n"
        connection?.send(content: Data(request.utf8), completion: .idempotent)
    }

    private func parse() {
        if !isReady {
            guard let end = buffer.range(of: Data("\r\n\r\n".utf8)) else { return }
            let status = String(decoding: buffer[..<end.lowerBound], as: UTF8.self)
            guard status.hasPrefix("HTTP/1.1 101") else { return disconnect() }
            buffer = Data(buffer[end.upperBound...])
            isReady = true
            initialize()
        }
        while let frame = WebSocketFrame(consuming: &buffer) {
            switch frame.opcode {
            case 0, 1:
                message.append(frame.payload)
                guard frame.isFinal else { continue }
                if let object = JSONObject(message) { receive(object) }
                message = Data()
            case 8: return disconnect()
            case 9: send(opcode: 10, frame.payload)
            default: continue
            }
        }
    }

    private func send(opcode: UInt8 = 1, _ payload: Data) {
        connection?.send(content: WebSocketFrame.masked(opcode: opcode, payload: payload), completion: .idempotent)
    }

    // MARK: Protocol

    private func call(_ method: String, _ params: [String: Any], then: ((JSONObject) -> Void)? = nil) {
        nextID += 1
        if let then { pending[nextID] = then }
        guard let data = try? JSONSerialization.data(withJSONObject: ["id": nextID, "method": method, "params": params]) else { return }
        send(data)
    }

    private func initialize() {
        let client = ["name": "tokenspeed", "title": "TokenSpeed", "version": "1.0.0"]
        call("initialize", ["clientInfo": client, "capabilities": ["experimentalApi": true]]) { [weak self] _ in
            guard let self else { return }
            self.send(Data(#"{"method":"initialized"}"#.utf8))
            self.isInitialized = true
            self.attach()
        }
    }

    /// Joins wanted threads, but only ones already loaded: resuming any other would make the service
    /// load it from disk.
    private func attach() {
        guard !wanted.subtracting(attached).isEmpty else { return }
        call("thread/loaded/list", [:]) { [weak self] result in
            guard let self, let loaded = result.raw["data"] as? [String] else { return }
            for thread in self.wanted.subtracting(self.attached).intersection(loaded) {
                self.attached.insert(thread)
                self.call("thread/resume", ["threadId": thread, "excludeTurns": true])
            }
        }
    }

    private func receive(_ object: JSONObject) {
        guard let method = object.string("method") else {
            guard let id = object.int("id") else { return }
            let handler = pending.removeValue(forKey: id)
            if let result = object.object("result") { handler?(result) }
            return
        }
        guard let params = object.object("params"), let thread = params.string("threadId") else { return }
        if object.raw["id"] != nil {
            // A question for the person. Note that it is open; never answer it.
            if method.hasSuffix("requestApproval") || method.hasSuffix("requestUserInput") {
                onEvent(.attention(thread: thread, waiting: true))
            }
            return
        }
        switch method {
        case "item/agentMessage/delta": onEvent(.delta(thread: thread))
        case "item/started" where params.object("item")?.string("type") == "reasoning": onEvent(.thinking(thread: thread))
        case "serverRequest/resolved": onEvent(.attention(thread: thread, waiting: false))
        default: break
        }
    }
}

struct WebSocketFrame {
    var isFinal: Bool
    var opcode: UInt8
    var payload: Data

    /// Takes one complete server frame off the front of the buffer, or returns nil until there is one.
    init?(consuming buffer: inout Data) {
        let bytes = buffer
        guard bytes.count >= 2 else { return nil }
        let start = bytes.startIndex
        let (first, second) = (bytes[start], bytes[start + 1])
        var length = Int(second & 0x7F)
        var header = 2
        if length >= 126 {
            let size = length == 126 ? 2 : 8
            guard bytes.count >= 2 + size else { return nil }
            let value = bytes[(start + 2)..<(start + 2 + size)].reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            guard value < 1 << 31 else { buffer = Data(); return nil }
            (length, header) = (Int(value), 2 + size)
        }
        // Servers never mask.
        guard second & 0x80 == 0, bytes.count >= header + length else { return nil }
        isFinal = first & 0x80 != 0
        opcode = first & 0x0F
        payload = Data(bytes[(start + header)..<(start + header + length)])
        buffer = Data(bytes[(start + header + length)...])
    }

    static func masked(opcode: UInt8, payload: Data) -> Data {
        var frame = Data([0x80 | opcode])
        switch payload.count {
        case ..<126: frame.append(0x80 | UInt8(payload.count))
        case ..<65536: frame.append(0xFE); withUnsafeBytes(of: UInt16(payload.count).bigEndian) { frame.append(contentsOf: $0) }
        default: frame.append(0xFF); withUnsafeBytes(of: UInt64(payload.count).bigEndian) { frame.append(contentsOf: $0) }
        }
        let mask = (0..<4).map { _ in UInt8.random(in: 0...255) }
        frame.append(contentsOf: mask)
        frame.append(contentsOf: payload.enumerated().map { $1 ^ mask[$0 & 3] })
        return frame
    }
}
