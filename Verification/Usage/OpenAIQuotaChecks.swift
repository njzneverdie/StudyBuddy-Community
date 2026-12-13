import Foundation

enum OpenAIQuotaChecks {
    struct Mismatch: Error { let check: String }

    static func run() throws {
        let fields = #"{"usedPercent":12.5,"windowDurationMins":10080,"resetsAt":1800000000}"#
        let fixture = """
        {"result":{"rateLimits":{"primary":\(fields)},"rateLimitsByLimitId":{
            "codex_other":{"primary":{"usedPercent":90}},
            "codex":{"primary":null,"secondary":\(fields)}}}}
        """
        let windows = try OpenAIQuota.windows(from: Data(fixture.utf8))
        guard windows.count == 1, let week = windows.first, week.title == "每週",
              week.usedPercent == 12.5, week.resetsAt == Date(timeIntervalSince1970: 1_800_000_000)
        else { throw Mismatch(check: "multi-bucket coexistence") }
        let legacy = #"{"result":{"rateLimits":{"primary":{"usedPercent":0,"windowDurationMins":300},"secondary":{"usedPercent":100,"windowDurationMins":15}}}}"#
        let older = try OpenAIQuota.windows(from: Data(legacy.utf8))
        guard older.map(\.title) == ["5 小時", "15 分鐘"], older.allSatisfy({ $0.resetsAt == nil })
        else { throw Mismatch(check: "legacy dynamic windows") }
        for text in [
            #"{"result":{}}"#,
            #"{"result":{"rateLimits":{"primary":{"usedPercent":101}}}}"#,
            #"{"result":{"rateLimits":{"limitId":"codex_other","primary":{"usedPercent":2}}}}"#
        ] {
            try expect(.noWindows) { _ = try OpenAIQuota.windows(from: Data(text.utf8)) }
        }
        try expect(.unreadable) { _ = try OpenAIQuota.windows(from: Data("{}".utf8)) }

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fakeCLI = directory.appendingPathComponent("codex")
        func simulate(_ commands: String, timeout: TimeInterval = 2) throws -> [UsageWindow] {
            try ("#!/bin/sh\n" + commands).write(to: fakeCLI, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCLI.path)
            return try OpenAIQuota.query(executable: fakeCLI, timeout: timeout)
        }
        let handshake = """
        read -r initialize
        echo '{"id":1,"method":"ignore-foreign-request"}'
        echo '{"method":"notification"}'
        echo '{"id":1,"result":{}}'
        read -r initialized
        read -r query
        case "$query" in *account/rateLimits/read*) ;; *) exit 2 ;; esac

        """
        let response = #"{"id":2,"result":{"rateLimits":{"primary":{"usedPercent":50}}}}"#
        let verified = try simulate(handshake + "echo '" + response + "'")
        guard verified.first?.usedPercent == 50 else { throw Mismatch(check: "stdio read") }
        try expect(.loginRequired) {
            _ = try simulate(handshake + #"echo '{"id":2,"error":{"message":"401 Unauthorized"}}'"#)
        }
        try expect(.unavailable) { _ = try simulate("exit 1") }
        try expect(.timedOut) { _ = try simulate("exec /bin/sleep 30", timeout: 0.15) }
        try expect(.unreadable) { _ = try simulate("exec /usr/bin/head -c 550000 /dev/zero") }
    }

    private static func expect(_ failure: OpenAIQuota.Failure, operation: () throws -> Void) throws {
        do {
            try operation()
            throw Mismatch(check: "missing expected failure: \(failure)")
        } catch let error as OpenAIQuota.Failure {
            guard error == failure else { throw Mismatch(check: "unexpected failure: \(error)") }
        }
    }
}
