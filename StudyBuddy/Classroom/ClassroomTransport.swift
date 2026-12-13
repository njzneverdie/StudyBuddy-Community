import Foundation
import Network

private struct ClassroomTransportError: LocalizedError {
  var message: String
  var errorDescription: String? { message }
}

final class ClassroomNoRedirects: NSObject, URLSessionTaskDelegate {
  func urlSession(_ session: URLSession, task: URLSessionTask,
                  willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                  completionHandler: @escaping (URLRequest?) -> Void) {
    completionHandler(nil)
  }
}

@MainActor
final class ClassroomTransport {
  private let remote: URLSession
  private var endpoint: (String, NWEndpoint)?
  private let rules = ClassroomRules.shared

  private let localOnly: Bool

  init(localOnly: Bool = false) {
    self.localOnly = localOnly
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    configuration.urlCache = nil
    remote = URLSession(configuration: configuration, delegate: ClassroomNoRedirects(), delegateQueue: nil)
  }

  static func remoteRequest(_ request: ClassroomRequest, to room: ClassroomAddress, enrollment: ClassroomWidgetEnrollment?) throws -> URLRequest {
    let rules = ClassroomRules.shared
    guard room.isReachableByConfiguration else {
      throw ClassroomTransportError(message: "尚未設定教室服務，請貼上房主提供的完整直連邀請網址。")
    }
    let origin = room.remoteURL ?? rules.directoryURL
    let url = origin.appendingPathComponent(rules.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")))
    var query = URLRequest(url: url, timeoutInterval: TimeInterval(rules.heartbeatSeconds * 2))
    query.httpMethod = "POST"
    query.setValue("application/json", forHTTPHeaderField: "Content-Type")
    query.httpBody = try JSONEncoder().encode(request)
    // Older directories forward the JSON body verbatim, but never forward client headers.
    if let enrollment, room.remoteURL == nil, origin.scheme == "https", request.action == .join || request.action == .poll {
      query.setValue(enrollment.headerToken, forHTTPHeaderField: "X-StudyBuddy-Widget-Token")
      query.setValue(String(enrollment.version), forHTTPHeaderField: "X-StudyBuddy-Widget-Version")
    }
    return query
  }

  func send(_ request: ClassroomRequest, to room: ClassroomAddress, enrollment: ClassroomWidgetEnrollment? = nil) async throws -> ClassroomResponse {
    if !localOnly || room.remoteURL != nil {
      let query = try Self.remoteRequest(request, to: room, enrollment: enrollment)
      let (bytes, response) = try await remote.bytes(for: query)
      guard let http = response as? HTTPURLResponse, !(300..<400).contains(http.statusCode),
            http.expectedContentLength <= Int64(rules.maxBodyBytes) else { throw Self.badReply }
      var data = Data()
      for try await byte in bytes {
        guard data.count < rules.maxBodyBytes else { throw Self.badReply }
        data.append(byte)
      }
      return try Self.decode(data, status: http.statusCode)
    }

    let body = try JSONEncoder().encode(request)
    let name = ClassroomCode.discoveryName(room.code)
    let local = ClassroomLocalRequest(name: name, endpoint: endpoint?.0 == name ? endpoint?.1 : nil,
                                      path: rules.path, body: body)
    do {
      let result = try await local.run()
      endpoint = (name, result.endpoint)
      return try Self.decode(result.body, status: result.status)
    } catch {
      endpoint = nil
      throw error
    }
  }

  private static var badReply: ClassroomTransportError {
    ClassroomTransportError(message: "教室沒有傳回有效回覆，請確認 Mac 上的教室仍開著。")
  }

  private static func decode(_ data: Data, status: Int) throws -> ClassroomResponse {
    guard let response = try? JSONDecoder().decode(ClassroomResponse.self, from: data),
          (200..<300).contains(status) || response.error != nil else { throw badReply }
    if status >= 500 { throw URLError(.cannotConnectToHost) }
    return response.withLocalDeadlines()
  }
}

private final class ClassroomLocalRequest: @unchecked Sendable {
  struct Reply {
    let endpoint: NWEndpoint
    let status: Int
    let body: Data
  }
  private let queue = DispatchQueue(label: "StudyBuddy.classroom.localRequest")
  private let name: String
  private var endpoint: NWEndpoint?
  private let path: String
  private let body: Data
  private let rules = ClassroomRules.shared
  private var completion: CheckedContinuation<Reply, Error>?
  private var cancelled = false
  private var browser: NWBrowser?
  private var connection: NWConnection?
  private var timeout: DispatchWorkItem?
  private var received = Data()

  init(name: String, endpoint: NWEndpoint?, path: String, body: Data) {
    self.name = name
    self.endpoint = endpoint
    self.path = path
    self.body = body
  }

  func run() async throws -> Reply {
    try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        queue.async {
          self.completion = continuation
          if self.cancelled { self.finish(.failure(CancellationError())); return }
          let timeout = DispatchWorkItem {
            self.finish(.failure(ClassroomTransportError(message: "找不到教室。請確認房間碼、Mac 與手機連著同一個 Wi-Fi，並已允許區域網路；跨網路請使用完整邀請碼。")))
          }
          self.timeout = timeout
          self.queue.asyncAfter(deadline: .now() + .seconds(self.rules.heartbeatSeconds * 2), execute: timeout)
          if let endpoint = self.endpoint { self.connect(endpoint) } else { self.browse() }
        }
      }
    } onCancel: {
      self.queue.async {
        self.cancelled = true
        self.finish(.failure(CancellationError()))
      }
    }
  }

  private func browse() {
    let browser = NWBrowser(for: .bonjour(type: rules.serviceType, domain: nil), using: .tcp)
    self.browser = browser
    browser.stateUpdateHandler = { [weak self] state in
      if case .failed(let error) = state { self?.finish(.failure(error)) }
    }
    browser.browseResultsChangedHandler = { [weak self] results, _ in
      guard let self, self.completion != nil, self.connection == nil else { return }
      if let match = results.first(where: {
        if case .service(let instance, _, _, _) = $0.endpoint { return instance == self.name }
        return false
      }) {
        self.browser?.cancel()
        self.browser = nil
        self.connect(match.endpoint)
      }
    }
    browser.start(queue: queue)
  }

  private func connect(_ endpoint: NWEndpoint) {
    self.endpoint = endpoint
    let connection = NWConnection(to: endpoint, using: .tcp)
    self.connection = connection
    connection.stateUpdateHandler = { [weak self] state in
      guard let self, self.completion != nil else { return }
      switch state {
      case .ready:
        let header = "POST " + self.path + " HTTP/1.1\r\nHost: localhost\r\nContent-Type: application/json\r\nContent-Length: " + String(self.body.count) + "\r\nConnection: close\r\n\r\n"
        connection.send(content: Data(header.utf8) + self.body, completion: .contentProcessed { [weak self] error in
          if let error { self?.finish(.failure(error)) } else { self?.receive() }
        })
      case .failed(let error): self.finish(.failure(error))
      default: break
      }
    }
    connection.start(queue: queue)
  }

  private func receive() {
    connection?.receive(minimumIncompleteLength: 1, maximumLength: rules.maxBodyBytes) { [weak self] data, _, closed, error in
      guard let self, self.completion != nil else { return }
      if let error { self.finish(.failure(error)); return }
      if let data { self.received.append(data) }
      do {
        if let reply = try self.parseResponse() { self.finish(.success(reply)); return }
        guard !closed else { throw URLError(.cannotParseResponse) }
        self.receive()
      } catch { self.finish(.failure(error)) }
    }
  }

  private func parseResponse() throws -> Reply? {
    let boundary = Data("\r\n\r\n".utf8)
    guard let range = received.range(of: boundary) else {
      guard received.count <= rules.maxBodyBytes else { throw URLError(.cannotParseResponse) }
      return nil
    }
    guard range.lowerBound <= rules.maxBodyBytes, received.count - range.upperBound <= rules.maxBodyBytes,
          let endpoint, let header = String(data: received[..<range.lowerBound], encoding: .utf8) else {
      throw URLError(.cannotParseResponse)
    }
    let lines = header.components(separatedBy: "\r\n")
    let parts = (lines.first ?? "").split(separator: " ")
    guard parts.count >= 2, parts[0] == "HTTP/1.1", let status = Int(parts[1]),
          let sizeLine = lines.dropFirst().first(where: { $0.lowercased().hasPrefix("content-length:") }),
          let size = Int(sizeLine.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)),
          (0...rules.maxBodyBytes).contains(size) else { throw URLError(.cannotParseResponse) }
    guard received.count >= range.upperBound + size else { return nil }
    return Reply(endpoint: endpoint, status: status, body: received.subdata(in: range.upperBound..<(range.upperBound + size)))
  }

  private func finish(_ result: Result<Reply, Error>) {
    guard let completion else { return }
    self.completion = nil
    timeout?.cancel()
    timeout = nil
    browser?.cancel()
    browser = nil
    connection?.stateUpdateHandler = nil
    connection?.cancel()
    connection = nil
    completion.resume(with: result)
  }
}

@MainActor
final class ClassroomRegistration {
  struct Acknowledgement: Decodable {
    let ok: Bool
    let widgetPush: Bool?
  }

  private struct RegistrationBody: Encodable {
    let action: String
    let code: String
    let secret: String
    let origin: String?
    let resumable: Bool?
  }

  private let session: URLSession

  init(session: URLSession? = nil) {
    self.session = session ?? URLSession(configuration: .ephemeral, delegate: ClassroomNoRedirects(), delegateQueue: nil)
  }

  func update(action: String, code: String, secret: String, origin: URL?, resumable: Bool = false) async -> Acknowledgement? {
    let rules = ClassroomRules.shared
    guard rules.hasDirectory else { return nil }
    let endpoint = rules.directoryURL.appendingPathComponent("v1/directory")
    var request = URLRequest(url: endpoint, timeoutInterval: Double(rules.directoryRequestSeconds * 2))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let payload = RegistrationBody(action: action, code: code, secret: secret,
                                   origin: origin?.absoluteString, resumable: resumable ? true : nil)
    request.httpBody = try? JSONEncoder().encode(payload)
    guard let (bytes, response) = try? await session.data(for: request),
          let http = response as? HTTPURLResponse, http.statusCode == 200,
          let result = try? JSONDecoder().decode(Acknowledgement.self, from: bytes), result.ok else { return nil }
    return result
  }
}
