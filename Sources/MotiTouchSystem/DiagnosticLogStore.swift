import Foundation
import os

/// 诊断日志级别
public enum DiagnosticLogLevel: String, Sendable {
    case info = "INFO"
    case warning = "WARN"
    case error = "ERROR"
}

/// 统一运行时排查日志中枢：
/// 1. 严禁在触控帧或 CGEventTap 热路径同步阻塞，所有格式化与文件落盘均在专用 utility 队列异步完成；
/// 2. 同步写入 os.Logger（INFO/ERROR 级，可用系统 log show 检索）与本地轮转日志文件（~/Library/Logs/MotiTouch/motitouch.log）；
/// 3. 内存保留最近 100 条日志供应用内触控雷达/设置页实时回溯，即使切到其他应用操作后再切回也可完整排查。
public final class DiagnosticLogStore: @unchecked Sendable {
    public static let shared = DiagnosticLogStore()

    public typealias LineHandler = @Sendable (String) -> Void

    private static let maxMemoryLines = 100
    private static let maxLogFileBytes: UInt64 = 1_048_576 // 1 MB

    private let ioQueue = DispatchQueue(label: "com.vincentchyu.motitouch.diagnostic-log", qos: .utility)
    private let stateLock = OSAllocatedUnfairLock(initialState: InternalState())
    private let fileManager = FileManager.default
    private let subsystem = "com.vincentchyu.motitouch"

    public let logDirectoryURL: URL
    public let logFileURL: URL

    private struct InternalState: @unchecked Sendable {
        var recentLines: [String] = []
        var lineHandler: LineHandler?
        var loggers: [String: Logger] = [:]
    }

    private static let timeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()

    private static let fileTimeFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    public init(logDirectoryURL: URL? = nil) {
        let baseDir: URL
        if let logDirectoryURL {
            baseDir = logDirectoryURL
        } else {
            let libraryDir = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library", isDirectory: true)
            baseDir = libraryDir
                .appendingPathComponent("Logs", isDirectory: true)
                .appendingPathComponent("MotiTouch", isDirectory: true)
        }
        self.logDirectoryURL = baseDir
        self.logFileURL = baseDir.appendingPathComponent("motitouch.log", isDirectory: false)
    }

    public func setLineHandler(_ handler: LineHandler?) {
        stateLock.withLock { $0.lineHandler = handler }
    }

    public func recentLines() -> [String] {
        stateLock.withLock { $0.recentLines }
    }

    public func clearMemoryLogs() {
        stateLock.withLock { $0.recentLines.removeAll() }
    }

    public func info(_ category: String, _ message: String) {
        record(level: .info, category: category, message: message)
    }

    public func warning(_ category: String, _ message: String) {
        record(level: .warning, category: category, message: message)
    }

    public func error(_ category: String, _ message: String) {
        record(level: .error, category: category, message: message)
    }

    public func record(level: DiagnosticLogLevel, category: String, message: String) {
        let now = Date()
        ioQueue.async { [weak self] in
            guard let self else { return }
            let shortTime = Self.timeFormatter.string(from: now)
            let fullTime = Self.fileTimeFormatter.string(from: now)
            let uiLine = "[\(shortTime)] [\(category)] \(message)"
            let fileLine = "[\(fullTime)] [\(level.rawValue)] [\(category)] \(message)"

            let logger = self.logger(for: category)
            switch level {
            case .info:
                logger.info("\(message, privacy: .public)")
            case .warning:
                logger.warning("\(message, privacy: .public)")
            case .error:
                logger.error("\(message, privacy: .public)")
            }

            self.appendToFile(fileLine)

            let handler = self.stateLock.withLock { state -> LineHandler? in
                state.recentLines.insert(uiLine, at: 0)
                if state.recentLines.count > Self.maxMemoryLines {
                    state.recentLines.removeLast(state.recentLines.count - Self.maxMemoryLines)
                }
                return state.lineHandler
            }
            handler?(uiLine)
        }
    }

    private func logger(for category: String) -> Logger {
        stateLock.withLock { state in
            if let existing = state.loggers[category] {
                return existing
            }
            let created = Logger(subsystem: subsystem, category: category)
            state.loggers[category] = created
            return created
        }
    }

    private func appendToFile(_ line: String) {
        do {
            try fileManager.createDirectory(at: logDirectoryURL, withIntermediateDirectories: true)
            rotateIfNeeded()

            guard let data = (line + "\n").data(using: .utf8) else { return }
            if fileManager.fileExists(atPath: logFileURL.path) {
                let handle = try FileHandle(forWritingTo: logFileURL)
                defer { try? handle.close() }
                try handle.seekToEnd()
                try handle.write(contentsOf: data)
            } else {
                try data.write(to: logFileURL, options: .atomic)
            }
        } catch {
            // 避免日志文件写入异常递归触发日志
        }
    }

    private func rotateIfNeeded() {
        guard let attrs = try? fileManager.attributesOfItem(atPath: logFileURL.path),
              let fileSize = attrs[.size] as? UInt64,
              fileSize >= Self.maxLogFileBytes else {
            return
        }
        let backupURL = logDirectoryURL.appendingPathComponent("motitouch.log.1", isDirectory: false)
        try? fileManager.removeItem(at: backupURL)
        try? fileManager.moveItem(at: logFileURL, to: backupURL)
    }
}
