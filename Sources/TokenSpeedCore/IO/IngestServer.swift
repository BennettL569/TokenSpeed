import Foundation
import Network

/// What a plugin reports: counts, a model name and ids. Never text.
struct PluginEvent: Decodable, Sendable {
    enum Kind: String, Decodable, Sendable {
        /// A request went out / streams / finished.
        case start, progress, end
        /// The session began or finished a turn, or waits for the person.
        case busy, idle, ask, answered
    }

    var tool: String
    var session: String
    var event: Kind
    var stream: String?
    var model: String?
    var latin: Int?
    var cjk: Int?
    var tools: Int?
    /// True while only thinking has arrived.
    var thinking: Bool?
    /// The part of a reply whose text and exact token count are both known. Thinking is mostly shown
    /// as a summary, or not at all, while its tokens are counted in full, so it is left out.
    struct Sample: Decodable, Sendable {
        var tokens: Int
        var latin: Int
        var cjk: Int
        var tools: Int
    }

    var output: Int?
    var sample: Sample?
    /// Milliseconds since 1970, by the reporting process's clock.
    var started: Double?
    var first: Double?
    var at: Double
    var surface: String?
    /// The reporting process, when nothing else tells that a session died with it.
    var pid: Int32?
    /// Only for a session that isn't registered anywhere the app can look up a name.
    var folder: String?

    var units: TextUnits { TextUnits(latin: latin ?? 0, cjk: cjk ?? 0, toolCalls: tools ?? 0) }
}

/// A tiny HTTP endpoint for the plugins and CodeX's counters, reachable from this Mac only and only with
/// the token that was written into their settings when they were installed.
final class IngestServer: Sendable {
    enum Report: Sendable {
        case plugin(PluginEvent)
        case codex([CodexCount])
    }

    /// CodeX's first report of a session lists everything it measured while starting: about 80 KB.
    static let maximumBody = 1 << 20

    private let listener: NWListener
    private let token: String
    private let queue = DispatchQueue(label: "app.tokenspeed.ingest")
    private let onReport: @Sendable (Report) -> Void

    init(port: UInt16, token: String, onReport: @escaping @Sendable (Report) -> Void, onState: @escaping @Sendable (Bool) -> Void) throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        listener = try NWListener(using: parameters)
        self.token = token
        self.onReport = onReport
        listener.stateUpdateHandler = { state in
            switch state {
            case .ready: onState(true)
            case .failed, .waiting: onState(false)
            default: break
            }
        }
        listener.newConnectionHandler = { [weak self] connection in self?.accept(connection) }
        listener.start(queue: queue)
    }

    func stop() { listener.cancel() }

    private func accept(_ connection: NWConnection) {
        connection.stateUpdateHandler = { state in
            if case .failed = state { connection.cancel() }
        }
        connection.start(queue: queue)
        receive(on: connection, buffer: Data())
    }

    private func receive(on connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, isComplete, error in
            guard let self else { return connection.cancel() }
            var buffer = buffer
            if let data { buffer.append(data) }
            // Keep-alive connections carry several requests.
            while let request = HTTPRequest(consuming: &buffer) {
                let status = self.handle(request)
                let reply = "HTTP/1.1 \(status)\r\nContent-Length: 0\r\n\r\n"
                connection.send(content: Data(reply.utf8), completion: .idempotent)
                if status.hasPrefix("4") { return connection.send(content: nil, isComplete: true, completion: .contentProcessed { _ in connection.cancel() }) }
            }
            if isComplete || error != nil || buffer.count > Self.maximumBody * 2 { return connection.cancel() }
            self.receive(on: connection, buffer: buffer)
        }
    }

    private func handle(_ request: HTTPRequest) -> String {
        guard request.method == "POST", ["/v1/events", "/v1/metrics"].contains(request.path) else { return "404 Not Found" }
        // Web pages send an Origin header; plugins don't.
        guard request.headers["origin"] == nil, request.headers["x-tokenspeed-token"] == token else { return "403 Forbidden" }
        if request.path == "/v1/metrics" {
            guard let counts = CodexMeter.counts(in: request.body) else { return "400 Bad Request" }
            if !counts.isEmpty { onReport(.codex(counts)) }
            return "200 OK"
        }
        guard let event = try? JSONDecoder().decode(PluginEvent.self, from: request.body) else { return "400 Bad Request" }
        onReport(.plugin(event))
        return "204 No Content"
    }
}

struct HTTPRequest {
    var method: String
    var path: String
    var headers: [String: String]
    var body: Data

    /// Takes one complete request off the front of the buffer, or returns nil until there is one.
    init?(consuming buffer: inout Data) {
        guard let headerEnd = buffer.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let lines = String(decoding: buffer[..<headerEnd.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
        let start = lines[0].split(separator: " ")
        guard start.count >= 2 else { buffer = Data(); return nil }
        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            headers[line[..<colon].lowercased()] = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
        }
        let length = Int(headers["content-length"] ?? "0") ?? 0
        guard (0...IngestServer.maximumBody).contains(length) else { buffer = Data(); return nil }
        guard buffer.distance(from: headerEnd.upperBound, to: buffer.endIndex) >= length else { return nil }
        let bodyEnd = buffer.index(headerEnd.upperBound, offsetBy: length)
        (method, path, self.headers) = (String(start[0]), String(start[1]), headers)
        body = Data(buffer[headerEnd.upperBound..<bodyEnd])
        buffer = Data(buffer[bodyEnd...])
    }
}
