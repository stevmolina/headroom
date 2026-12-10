import Foundation

/// Runs the tokscale CLI and decodes its JSON. Every call runs on a background
/// thread; nothing here touches the main actor.
struct Tokscale: Sendable {
    enum Failure: LocalizedError {
        case notFound
        case timedOut(String)
        case crashed(String)
        case exit(Int32, String)
        case decode(String, String)

        var errorDescription: String? {
            switch self {
            case .notFound:
                return "tokscale not found. Install it to ~/.local/bin or set HEADROOM_TOKSCALE."
            case .timedOut(let cmd):
                return "tokscale \(cmd) timed out"
            case .crashed(let cmd):
                return "tokscale \(cmd) crashed"
            case .exit(let code, let err):
                return "tokscale exited \(code): \(err.prefix(160))"
            case .decode(let cmd, let detail):
                return "Could not read tokscale \(cmd): \(detail)"
            }
        }
    }

    let executable: URL

    /// Finds the binary: an explicit setting first, then the usual install places.
    static func locate(override: String?, bundle: Bundle = .main) -> Tokscale? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser.path
        var candidates: [String] = []
        if let override, !override.isEmpty { candidates.append((override as NSString).expandingTildeInPath) }
        if let env = ProcessInfo.processInfo.environment["HEADROOM_TOKSCALE"] { candidates.append(env) }
        candidates += bundledPaths(in: bundle)
        candidates += [
            "\(home)/.local/bin/tokscale",
            "/opt/homebrew/bin/tokscale",
            "/usr/local/bin/tokscale",
            "\(home)/.cargo/bin/tokscale",
            "\(home)/.bun/bin/tokscale",
            "\(home)/.npm-global/bin/tokscale",
        ]
        for path in candidates where fm.isExecutableFile(atPath: path) {
            return Tokscale(executable: URL(fileURLWithPath: path))
        }
        return nil
    }

    /// A tokscale shipped inside the app. Release builds carry one in
    /// Contents/Resources; builds from scripts/bundle.sh carry none.
    static func bundledPaths(in bundle: Bundle) -> [String] {
        var paths: [String] = []
        if let resources = bundle.resourceURL { paths.append(resources.appendingPathComponent("tokscale").path) }
        if let macOS = bundle.executableURL?.deletingLastPathComponent() {
            paths.append(macOS.appendingPathComponent("tokscale").path)
        }
        return paths
    }

    /// The providers' limits, plus the providers that failed and why. Only a
    /// tokscale with opt-in diagnostics reports failures; older ones give none.
    func usage() async throws -> (cards: [ProviderUsage], problems: [ProviderProblem]) {
        let args = ["usage", "--json"]
        let (out, err) = try await runCapturing(args, timeout: 75, env: ["TOKSCALE_DIAGNOSTICS_JSON": "1"])
        let cards: [ProviderUsage]
        do {
            cards = try Self.decoder.decode([ProviderUsage].self, from: out)
        } catch {
            throw Failure.decode("usage", String(describing: error).prefix(200).description)
        }
        return (cards, ProviderProblem.parse(stderr: err))
    }

    /// Syncs Antigravity IDE usage from any running language server into
    /// tokscale's cache, which is the only source its `antigravity` client
    /// reads. Never throws: a failed sync just leaves the last result.
    func antigravitySync() async -> AntigravitySync? {
        guard let (out, err) = try? await runCapturing(["antigravity", "sync"], timeout: 90) else { return nil }
        return AntigravitySync.parse(String(decoding: out + err, as: UTF8.self))
    }

    func sessionsToday() async throws -> SessionsReport {
        try await sessions(["sessions", "--json", "--today", "--no-spinner"])
    }

    func sessionsWeek() async throws -> SessionsReport {
        try await sessions(["sessions", "--json", "--week", "--no-spinner"])
    }

    func week() async throws -> GraphReport {
        try await graph(["graph", "--week", "--no-spinner"])
    }

    func month(now: Date = Date()) async throws -> GraphReport {
        let cal = Calendar.current
        let end = cal.startOfDay(for: now)
        let start = cal.date(byAdding: .day, value: -29, to: end) ?? end
        let f = DateFormatter()
        f.calendar = Calendar(identifier: .gregorian)
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        return try await graph(["graph", "--since", f.string(from: start), "--until", f.string(from: end), "--no-spinner"])
    }

    // MARK: - Antigravity run by T3 Code

    /// T3 Code runs Antigravity with its own home folder, so those chats land
    /// under ~/.t3/userdata/providers/antigravity/<id>/antigravity-acp, which
    /// tokscale never reads. Each such folder gets a stand-in home whose
    /// .gemini/antigravity-cli links to it; tokscale reads that with --home.
    static func t3AntigravityHomes(fm: FileManager = .default) -> [String] {
        let home = fm.homeDirectoryForCurrentUser.path
        let providers = "\(home)/.t3/userdata/providers/antigravity"
        guard let ids = try? fm.contentsOfDirectory(atPath: providers) else { return [] }
        let support = (fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.path
            ?? "\(home)/Library/Application Support") + "/Headroom/antigravity-homes"
        var homes: [String] = []
        for id in ids.sorted() {
            let source = "\(providers)/\(id)/antigravity-acp"
            guard fm.fileExists(atPath: "\(source)/conversations") else { continue }
            let shadow = "\(support)/\(id)"
            let gemini = "\(shadow)/.gemini"
            let link = "\(gemini)/antigravity-cli"
            if (try? fm.destinationOfSymbolicLink(atPath: link)) != source {
                try? fm.removeItem(atPath: link)
                try? fm.createDirectory(atPath: gemini, withIntermediateDirectories: true)
                guard (try? fm.createSymbolicLink(atPath: link, withDestinationPath: source)) != nil else { continue }
            }
            homes.append(shadow)
        }
        return homes
    }

    /// The same report for each T3 Antigravity home, Antigravity CLI rows only.
    /// A failed extra read is skipped: it must never hide the main report.
    private func t3Antigravity<T: Decodable>(_ type: T.Type, args: [String]) async -> [T] {
        var out: [T] = []
        for home in Self.t3AntigravityHomes() {
            if let r = try? await decode(T.self, args: args + ["--home", home, "--client", "antigravity-cli"], timeout: 120) {
                out.append(r)
            }
        }
        return out
    }

    private func graph(_ args: [String]) async throws -> GraphReport {
        async let extra = t3Antigravity(GraphReport.self, args: args)
        let main = try await decode(GraphReport.self, args: args, timeout: 120)
        return await extra.reduce(main) { $0.merging($1) }
    }

    private func sessions(_ args: [String]) async throws -> SessionsReport {
        async let extra = t3Antigravity(SessionsReport.self, args: args)
        let main = try await decode(SessionsReport.self, args: args, timeout: 120)
        return await extra.reduce(main) { $0.merging($1) }
    }

    // MARK: - Process plumbing

    private func decode<T: Decodable>(_ type: T.Type, args: [String], timeout: TimeInterval) async throws -> T {
        let data = try await run(args, timeout: timeout)
        do {
            return try Self.decoder.decode(T.self, from: data)
        } catch {
            throw Failure.decode(args.first ?? "", String(describing: error).prefix(200).description)
        }
    }

    func run(_ args: [String], timeout: TimeInterval) async throws -> Data {
        try await runCapturing(args, timeout: timeout).out
    }

    /// One tokscale process at a time: a history scan takes 10 to 20 s of a full core.
    /// Waiting here does not count toward a command's timeout.
    private static let processGate = NSLock()

    /// Runs and returns both stdout and stderr.
    func runCapturing(_ args: [String], timeout: TimeInterval,
                      env: [String: String] = [:]) async throws -> (out: Data, err: Data) {
        let executable = self.executable
        return try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global(qos: .utility).async {
                Self.processGate.lock()
                defer { Self.processGate.unlock() }
                continuation.resume(with: Self.runBlocking(executable, args, timeout: timeout, extraEnv: env))
            }
        }
    }

    /// Runs one process to completion or to its deadline. Always returns, even
    /// when the process ignores SIGTERM or a grandchild keeps a pipe open.
    static func runBlocking(_ executable: URL, _ args: [String], timeout: TimeInterval,
                            extraEnv: [String: String] = [:], directory: URL? = nil) -> Result<(out: Data, err: Data), Error> {
        let command = args.first ?? ""
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.currentDirectoryURL = directory
        var env = ProcessInfo.processInfo.environment
        env["NO_COLOR"] = "1"
        // A menu bar app starts with a bare PATH; tools tokscale runs (agy) live here.
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        env["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", env["PATH"] ?? "/usr/bin:/bin"]
            .joined(separator: ":")
        for (k, v) in extraEnv { env[k] = v }
        process.environment = env
        let out = Pipe()
        let err = Pipe()
        process.standardOutput = out
        process.standardError = err
        // Set before run() so a process that exits at once still signals.
        let exited = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in exited.signal() }

        do {
            try process.run()
        } catch {
            try? out.fileHandleForWriting.close()
            try? err.fileHandleForWriting.close()
            return .failure(error)
        }

        // Drain both pipes while the process runs so a large report never
        // blocks on a full pipe buffer.
        let buffers = Buffers()
        let readers = DispatchGroup()
        readers.enter()
        DispatchQueue.global().async {
            buffers.setOut(out.fileHandleForReading.readDataToEndOfFile())
            try? out.fileHandleForReading.close()
            readers.leave()
        }
        readers.enter()
        DispatchQueue.global().async {
            buffers.setErr(err.fileHandleForReading.readDataToEndOfFile())
            try? err.fileHandleForReading.close()
            readers.leave()
        }

        var timedOut = false
        if exited.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            process.terminate()
            if exited.wait(timeout: .now() + 3) == .timedOut {
                kill(process.processIdentifier, SIGKILL)
                _ = exited.wait(timeout: .now() + 2)
            }
        }
        // A grandchild can hold the pipes open after tokscale exits. Give the
        // readers a moment, then stop waiting; each reader closes its own
        // handle when its read returns, so nothing is closed under it.
        if readers.wait(timeout: .now() + 3) == .timedOut, !timedOut {
            return .failure(Failure.timedOut(command))
        }

        if timedOut { return .failure(Failure.timedOut(command)) }
        if process.isRunning { return .failure(Failure.timedOut(command)) }
        if process.terminationReason == .uncaughtSignal { return .failure(Failure.crashed(command)) }
        if process.terminationStatus != 0 {
            return .failure(Failure.exit(process.terminationStatus, String(decoding: buffers.err, as: UTF8.self)))
        }
        return .success((buffers.out, buffers.err))
    }

    /// Output collected by the reader threads.
    private final class Buffers: @unchecked Sendable {
        private let lock = NSLock()
        private var _out = Data()
        private var _err = Data()
        var out: Data { lock.withLock { _out } }
        var err: Data { lock.withLock { _err } }
        func setOut(_ d: Data) { lock.withLock { _out = d } }
        func setErr(_ d: Data) { lock.withLock { _err = d } }
    }

    static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            guard let date = parseISODate(raw) else {
                throw DecodingError.dataCorruptedError(in: container, debugDescription: "Bad date \(raw)")
            }
            return date
        }
        return d
    }()
}

/// What one `tokscale antigravity sync` (or `status`) run found. Zero
/// connections and zero cached sessions means no language server answered,
/// so the IDE side of Antigravity spend is missing from every report.
struct AntigravitySync: Equatable {
    var cachedSessions: Int
    var detectedConnections: Int

    static func parse(_ output: String) -> AntigravitySync? {
        var cached: Int?
        var connections: Int?
        for line in output.split(separator: "\n") {
            let text = line.trimmingCharacters(in: .whitespaces).lowercased()
            func value(after label: String) -> Int? {
                guard text.hasPrefix(label) else { return nil }
                return Int(text.dropFirst(label.count).trimmingCharacters(in: .whitespaces))
            }
            if let v = value(after: "cached sessions after sync:") ?? value(after: "cached sessions:") { cached = v }
            if let v = value(after: "detected connections:") { connections = v }
        }
        guard let cached, let connections else { return nil }
        return AntigravitySync(cachedSessions: cached, detectedConnections: connections)
    }
}

/// Parses tokscale's timestamps, which mix `Z` and `+00:00` offsets and
/// carry zero to nine fractional digits. A timestamp with no zone is read as UTC.
func parseISODate(_ raw: String) -> Date? {
    var s = raw
    var fraction = 0.0
    if let dot = s.firstIndex(of: ".") {
        var end = s.index(after: dot)
        while end < s.endIndex, s[end].isNumber { end = s.index(after: end) }
        fraction = Double("0" + s[dot..<end]) ?? 0
        s.removeSubrange(dot..<end)
    }
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime]
    if let base = f.date(from: s) { return base.addingTimeInterval(fraction) }
    if let base = f.date(from: s + "Z") { return base.addingTimeInterval(fraction) }
    return nil
}
