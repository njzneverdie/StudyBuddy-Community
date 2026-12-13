import Foundation

enum OpenAIQuota {
    enum Failure: LocalizedError {
        case missingCLI, unavailable, timedOut, unreadable, noWindows, loginRequired

        var errorDescription: String? {
            switch self {
            case .missingCLI: return "找不到 Codex。請先安裝 ChatGPT 桌面版或 Codex CLI。"
            case .unavailable: return "無法連線到 Codex 用量服務，請稍後再試。"
            case .timedOut: return "Codex 用量查詢逾時，請稍後再試。"
            case .unreadable: return "無法辨識 Codex 回傳的用量資料。"
            case .noWindows: return "Codex 目前沒有提供此帳戶的用量時段。"
            case .loginRequired: return "請先在 Codex CLI 使用 ChatGPT 帳戶登入，再重新整理。"
            }
        }
    }

    static func read() async throws -> [UsageWindow] {
        let work = Task.detached(priority: .utility) {
            guard let executable = executableURL() else { throw Failure.missingCLI }
            return try query(executable: executable)
        }
        return try await withTaskCancellationHandler {
            try await work.value
        } onCancel: {
            work.cancel()
        }
    }

    private static var binDirectories: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        let inherited = ProcessInfo.processInfo.environment["PATH"]?.components(separatedBy: ":") ?? []
        return [home + "/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]
            + inherited.filter { $0.hasPrefix("/") }
    }

    private static func executableURL() -> URL? {
        let bundled = [
            "/Applications/ChatGPT.app/Contents/Resources/codex-cli/bin/codex",
            "/Applications/Codex.app/Contents/Resources/codex"
        ]
        return (bundled + binDirectories.map { $0 + "/codex" })
            .first(where: FileManager.default.isExecutableFile(atPath:))
            .map { URL(fileURLWithPath: $0) }
    }

    // Use stdio only. The CLI manages its own login and never receives a model prompt.
    static func query(executable: URL, timeout: TimeInterval = 12) throws -> [UsageWindow] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = binDirectories.joined(separator: ":")
        do {
            return try QuotaCommand.run(executable: executable, arguments: ["app-server", "--listen", "stdio://"],
                                        environment: environment, directory: URL(fileURLWithPath: "/"), timeout: timeout) { command in
                try command.send(#"{"method":"initialize","id":1,"params":{"clientInfo":{"name":"studybuddy","version":"1.0"}}}"#)
                _ = try reply(id: 1, from: command)
                try command.send(#"{"method":"initialized"}"#)
                try command.send(#"{"method":"account/rateLimits/read","id":2}"#)
                return try windows(from: reply(id: 2, from: command))
            }
        } catch let failure as QuotaCommand.Failure {
            switch failure {
            case .timedOut: throw Failure.timedOut
            case .unavailable: throw Failure.unavailable
            case .oversized: throw Failure.unreadable
            }
        }
    }

    private struct Header: Decodable {
        let id: Int?
        let method: String?
        let error: ServerError?
        struct ServerError: Decodable { let message: String? }
    }

    private static func reply(id: Int, from command: QuotaCommand) throws -> Data {
        while true {
            let line = try command.nextLine()
            guard let header = try? JSONDecoder().decode(Header.self, from: line),
                  header.method == nil, header.id == id else { continue }
            if let error = header.error {
                let message = (error.message ?? "").lowercased()
                let authHints = ["unauthorized", "not logged in", "not authenticated",
                                 "chatgpt auth", "authentication required", "401"]
                if authHints.contains(where: message.contains) { throw Failure.loginRequired }
                throw Failure.unavailable
            }
            return line
        }
    }

    private struct Reply: Decodable {
        let result: Result
        struct Result: Decodable {
            let rateLimits: Bucket?
            let rateLimitsByLimitId: Buckets?
        }
        struct Buckets: Decodable { let codex: Bucket? }
        struct Bucket: Decodable {
            let limitId: String?
            let primary: Window?
            let secondary: Window?
        }
        struct Window: Decodable {
            let usedPercent: Double
            let windowDurationMins: Int?
            let resetsAt: Double?
        }
    }

    static func windows(from data: Data) throws -> [UsageWindow] {
        guard let result = try? JSONDecoder().decode(Reply.self, from: data).result else {
            throw Failure.unreadable
        }
        let bucket = result.rateLimitsByLimitId?.codex ?? result.rateLimits
        guard let bucket, bucket.limitId == nil || bucket.limitId == "codex" else {
            throw Failure.noWindows
        }
        let windows = [(bucket.primary, "主要時段"), (bucket.secondary, "次要時段")].compactMap {
            (item, fallback) -> UsageWindow? in
            guard let item, (0...100).contains(item.usedPercent) else { return nil }
            var title = fallback
            if let minutes = item.windowDurationMins, minutes > 0 {
                if minutes == 10_080 { title = "每週" }
                else if minutes.isMultiple(of: 1440) { title = "\(minutes / 1440) 天" }
                else if minutes.isMultiple(of: 60) { title = "\(minutes / 60) 小時" }
                else { title = "\(minutes) 分鐘" }
            }
            let reset = item.resetsAt.flatMap { $0 > 0 ? Date(timeIntervalSince1970: $0) : nil }
            return UsageWindow(title: title, usedPercent: item.usedPercent, resetsAt: reset)
        }
        guard !windows.isEmpty else { throw Failure.noWindows }
        return windows
    }
}
