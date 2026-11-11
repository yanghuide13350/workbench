import Foundation

struct GitError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// git 进程边界：不弹凭据框、不拿可选锁，输出写临时文件避免管道塞满卡死。
enum Git {
    static let executable: String = {
        let candidates = ["/opt/homebrew/bin/git", "/usr/local/bin/git", "/usr/bin/git"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) } ?? "/usr/bin/git"
    }()

    /// 同时最多跑 8 个 git 进程：启动时当量、报工、需求、分支扫描一起跑，不限制会互相抢资源拖到超时。
    private static let gate = DispatchSemaphore(value: 8)

    struct Result {
        let status: Int32
        let output: String
        let error: String
        var ok: Bool { status == 0 }
    }

    static func run(_ repo: String, _ args: [String], timeout: TimeInterval = 20) -> Result {
        gate.wait()
        defer { gate.signal() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = ["-C", repo] + args
        var environment = ProcessInfo.processInfo.environment
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["LC_ALL"] = "en_US.UTF-8"
        // Finder 启动的应用 PATH 很短，补上常见位置，git 调用的 ssh / 凭据助手才能找到。
        let path = environment["PATH"] ?? "/usr/bin:/bin"
        environment["PATH"] = "/opt/homebrew/bin:/usr/local/bin:" + path
        process.environment = environment

        let temp = FileManager.default.temporaryDirectory
        let outURL = temp.appendingPathComponent("wb-git-\(UUID().uuidString).out")
        let errURL = temp.appendingPathComponent("wb-git-\(UUID().uuidString).err")
        FileManager.default.createFile(atPath: outURL.path, contents: nil)
        FileManager.default.createFile(atPath: errURL.path, contents: nil)
        defer {
            try? FileManager.default.removeItem(at: outURL)
            try? FileManager.default.removeItem(at: errURL)
        }
        guard let out = try? FileHandle(forWritingTo: outURL), let err = try? FileHandle(forWritingTo: errURL) else {
            return Result(status: -1, output: "", error: "无法创建临时文件")
        }
        process.standardOutput = out
        process.standardError = err
        process.standardInput = FileHandle.nullDevice

        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch {
            return Result(status: -1, output: "", error: "启动 git 失败：\(error.localizedDescription)")
        }
        if done.wait(timeout: .now() + timeout) == .timedOut {
            process.terminate()
            _ = done.wait(timeout: .now() + 2)
            try? out.close(); try? err.close()
            return Result(status: -2, output: "", error: "git 超时（\(Int(timeout)) 秒）")
        }
        try? out.close(); try? err.close()
        let output = (try? Data(contentsOf: outURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        let error = (try? Data(contentsOf: errURL)).map { String(decoding: $0, as: UTF8.self) } ?? ""
        return Result(status: process.terminationStatus, output: output, error: error)
    }

    @discardableResult
    static func output(_ repo: String, _ args: [String], timeout: TimeInterval = 20) throws -> String {
        var result = run(repo, args, timeout: timeout)
        // 只读命令超时再给一次机会，时间翻倍（偶尔被别的进程拖慢）
        if result.status == -2 { result = run(repo, args, timeout: timeout * 2) }
        guard result.ok else {
            let message = result.error.trimmingCharacters(in: .whitespacesAndNewlines)
            throw GitError(message: String((message.isEmpty ? "Git 读取失败" : message).prefix(300)))
        }
        return result.output
    }

    static func isAncestor(_ repo: String, _ candidate: String, _ target: String) -> Bool {
        run(repo, ["merge-base", "--is-ancestor", candidate, target]).ok
    }

    /// 校验仓库根目录，返回规范化路径。
    static func checkedRepo(_ raw: String) throws -> String {
        let trimmed = (raw.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        guard trimmed.hasPrefix("/") else { throw GitError(message: "请填写本机仓库的绝对路径") }
        let resolved = URL(fileURLWithPath: trimmed).resolvingSymlinksInPath().path
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: resolved, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw GitError(message: "仓库目录不存在：\(resolved)")
        }
        let root = try output(resolved, ["rev-parse", "--show-toplevel"]).trimmingCharacters(in: .whitespacesAndNewlines)
        let rootResolved = URL(fileURLWithPath: root).resolvingSymlinksInPath().path
        guard rootResolved == resolved else { throw GitError(message: "请选择 Git 仓库根目录：\(rootResolved)") }
        return resolved
    }

    static func validBranchName(_ name: String) -> Bool {
        !name.isEmpty && !name.hasPrefix("-") && run("/", ["check-ref-format", "refs/heads/" + name]).ok
    }
}
