import Foundation
import Network

/// One bounded JSON request per TCP connection. Both Bonjour and the optional HTTPS relay use it.
@MainActor
final class ClassroomHTTP {
  typealias Handler = (ClassroomRequest) -> (Int, ClassroomResponse)

  private let listener: NWListener
  private let rules: ClassroomRules
  private let landingPage: Data?
  private let handler: Handler
  private var connections: [ObjectIdentifier: NWConnection] = [:]
  private var deadlines: [ObjectIdentifier: DispatchWorkItem] = [:]
  var onReady: ((UInt16) -> Void)?
  var onFailure: ((String) -> Void)?

  init(advertise: Bool, code: String, rules: ClassroomRules, handler: @escaping Handler) throws {
    self.rules = rules
    let dogImage = Bundle.main.url(forResource: "dog_1_idle", withExtension: "png")
      .flatMap { try? Data(contentsOf: $0) }.map { "data:image/png;base64," + $0.base64EncodedString() }
    self.handler = handler
    if let page = Bundle.main.url(forResource: "classroom-phone", withExtension: "html"),
       let bytes = try? Data(contentsOf: page), bytes.count <= 128 * 1024,
       let template = String(data: bytes, encoding: .utf8),
       let settings = try? JSONSerialization.data(withJSONObject: [
         "path": rules.path, "codeLength": rules.codeLength, "alphabet": rules.alphabet, "maxNameLength": rules.maxNameLength,
         "heartbeatSeconds": rules.heartbeatSeconds, "maxGoalLength": rules.maxGoalLength,
         "furOptions": rules.furOptions, "outfitOptions": rules.outfitOptions,
         "dogImage": dogImage ?? ""
       ]) {
      let json = String(decoding: settings, as: UTF8.self).replacingOccurrences(of: "<", with: "\\u003c")
      landingPage = Data(template.replacingOccurrences(of: "__CLASSROOM_RULES__", with: json).utf8)
    } else {
      landingPage = nil
    }
    let parameters = NWParameters.tcp
    if !advertise {
      parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)
    }
    parameters.includePeerToPeer = true
    listener = try NWListener(using: parameters)
    if advertise {
      listener.service = .init(name: ClassroomCode.discoveryName(code), type: rules.serviceType)
    }
  }

  func start() {
    // All Network.framework handlers below are delivered on the specified main dispatch queue.
    listener.stateUpdateHandler = { [weak self] state in
      MainActor.assumeIsolated { self?.listenerChanged(state) }
    }
    listener.newConnectionHandler = { [weak self] connection in
      MainActor.assumeIsolated { self?.accept(connection) }
    }
    listener.start(queue: .main)
  }

  private func listenerChanged(_ state: NWListener.State) {
    switch state {
    case .ready:
      if let port = listener.port { onReady?(port.rawValue) }
    case .failed(let error):
      onFailure?(error.localizedDescription)
    default: break
    }
  }

  func stop() {
    listener.newConnectionHandler = nil
    listener.stateUpdateHandler = nil
    listener.cancel()
    for deadline in deadlines.values { deadline.cancel() }
    for connection in connections.values {
      connection.stateUpdateHandler = nil
      connection.cancel()
    }
    connections.removeAll()
    deadlines.removeAll()
  }

  private func accept(_ connection: NWConnection) {
    // Each seat can share this listener with its Mac display, a pending action, and Safari.
    // Reserve additional slots for initial joins while all existing participants refresh.
    guard connections.count < rules.maxSeats * 4 + 8 else { connection.cancel(); return }
    let id = ObjectIdentifier(connection)
    connections[id] = connection
    let deadline = DispatchWorkItem { [weak self] in self?.close(id) }
    deadlines[id] = deadline
    DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: deadline)
    connection.stateUpdateHandler = { [weak self] state in
      switch state {
      case .failed, .cancelled: MainActor.assumeIsolated { self?.close(id) }
      default: break
      }
    }
    connection.start(queue: .main)
    read(id, buffered: Data())
  }

  private func close(_ id: ObjectIdentifier) {
    deadlines.removeValue(forKey: id)?.cancel()
    guard let connection = connections.removeValue(forKey: id) else { return }
    connection.stateUpdateHandler = nil
    connection.cancel()
  }

  private func read(_ id: ObjectIdentifier, buffered: Data) {
    guard let connection = connections[id] else { return }
    connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] bytes, _, complete, error in
      MainActor.assumeIsolated { self?.received(bytes, complete: complete, error: error, id: id, buffered: buffered) }
    }
  }

  private func received(_ bytes: Data?, complete: Bool, error: NWError?, id: ObjectIdentifier, buffered: Data) {
    guard connections[id] != nil else { return }
    guard error == nil, let bytes, !bytes.isEmpty else { close(id); return }
    var buffer = buffered
    buffer.append(bytes)
    switch request(in: buffer) {
    case .page:
      if let page = landingPage {
        send(id, 200, "text/html; charset=utf-8", page)
      } else {
        reply(id, 404)
      }
    case .incomplete:
      if complete { reply(id, 400) } else { read(id, buffered: buffer) }
    case .failed(let status):
      reply(id, status)
    case .body(let data):
      guard let request = try? JSONDecoder().decode(ClassroomRequest.self, from: data) else {
        reply(id, 400); return
      }
      let (status, response) = handler(request)
      reply(id, status, response)
    }
  }

  private enum ParseResult { case page, incomplete, failed(Int), body(Data) }

  private func request(in data: Data) -> ParseResult {
    let headerLimit = 8192
    guard data.count <= headerLimit + rules.maxBodyBytes else { return .failed(413) }
    guard let split = data.range(of: Data("\r\n\r\n".utf8)) else {
      return data.count >= headerLimit ? .failed(431) : .incomplete
    }
    guard split.upperBound <= headerLimit,
          let raw = String(data: data[..<split.lowerBound], encoding: .utf8) else { return .failed(400) }
    let lines = raw.components(separatedBy: "\r\n")
    let requestLine = lines[0].split(separator: " ", omittingEmptySubsequences: false)
    guard requestLine.count == 3, requestLine[2] == "HTTP/1.1" || requestLine[2] == "HTTP/1.0" else { return .failed(400) }
    if requestLine[0] == "GET", requestLine[1] == "/", data.count == split.upperBound {
      return .page
    }
    guard requestLine[1] == rules.path else { return .failed(404) }
    guard requestLine[0] == "POST" else { return .failed(405) }
    var length: Int?
    var json = false
    for line in lines.dropFirst() {
      guard let colon = line.firstIndex(of: ":"), colon != line.startIndex else { return .failed(400) }
      let key = line[..<colon].lowercased()
      let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
      switch key {
      case "content-length":
        guard length == nil, !value.isEmpty, value.utf8.allSatisfy({ (48...57).contains($0) }),
              let count = Int(value) else { return .failed(400) }
        length = count
      case "content-type":
        json = value.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces).lowercased() == "application/json"
      case "transfer-encoding":
        return .failed(400)
      default: break
      }
    }
    guard json else { return .failed(415) }
    guard let length, length > 0 else { return .failed(400) }
    guard length <= rules.maxBodyBytes else { return .failed(413) }
    let available = data.count - split.upperBound
    guard available >= length else { return .incomplete }
    guard available == length else { return .failed(400) }
    return .body(Data(data[split.upperBound...]))
  }

  private func reply(_ id: ObjectIdentifier, _ status: Int, _ response: ClassroomResponse? = nil) {
    let payload = response ?? ClassroomResponse(seats: [], error: "invalidRequest")
    guard let body = try? JSONEncoder().encode(payload) else { close(id); return }
    send(id, status, "application/json", body)
  }

  private func send(_ id: ObjectIdentifier, _ status: Int, _ contentType: String, _ body: Data) {
    guard let connection = connections[id] else { return }
    let reason = status == 200 ? "OK" : "Error"
    var packet = Data("HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(contentType)\r\nX-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nContent-Length: \(body.count)\r\nCache-Control: no-store\r\nConnection: close\r\n\r\n".utf8)
    packet.append(body)
    connection.send(content: packet, completion: .contentProcessed { [weak self] _ in
      MainActor.assumeIsolated { self?.close(id) }
    })
  }
}
