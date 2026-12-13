import Foundation

@main
@MainActor
struct Fixture {
  struct StartupFailed: Error {}
  static func main() async throws {
    let host = ClassroomHost()
    host.open(advertise: false)
    for _ in 0..<100 {
      if let code = host.code, let port = host.port {
        print("\(port) \(code)")
        fflush(stdout)
        // The test parent terminates this process after closing its isolated browser contexts.
        while !Task.isCancelled { try await Task.sleep(for: .seconds(60)) }
        host.close()
        return
      }
      if host.errorMessage != nil { throw StartupFailed() }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw StartupFailed()
  }
}
