import Foundation
import Combine
import SwiftUI
import UIKit
import AVFoundation

enum KRWExploitState: Equatable {
    case idle
    case running
    case ready
    case failed

    var title: String {
        switch self {
        case .idle: return "Idle"
        case .running: return "Running"
        case .ready: return "Ready"
        case .failed: return "Failed"
        }
    }
}

enum KRWExploitPhase: Int, Equatable {
    case idle = 0
    case kaslr = 1
    case ane = 2
    case carrier = 3
    case layout = 4
    case ready = 5

    var title: String {
        switch self {
        case .idle: return "Idle"
        case .kaslr: return "KASLR"
        case .ane: return "ANE"
        case .carrier: return "Carrier"
        case .layout: return "Layout / Self-test"
        case .ready: return "Ready"
        }
    }

    /// Index into the four displayed stages: KASLR, ANE, Carrier, Ready.
    var stepIndex: Int {
        switch self {
        case .idle: return 0
        case .kaslr: return 0
        case .ane: return 1
        case .carrier: return 2
        case .layout, .ready: return 3
        }
    }
}

struct KRWProcessRow: Identifiable, Equatable {
    let pid: Int32
    let name: String
    let uid: UInt32
    let gid: UInt32
    let ppid: UInt32
    let kaddr: UInt64
    let path: String
    let pathSource: String
    let bundleIdentifier: String
    let displayName: String
    let nameSource: String
    var id: Int32 { pid }
    var kaddrHex: String { "0x" + String(kaddr, radix: 16) }
    var credentialsLabel: String {
        ppid > 0 ? "pid \(pid) · ppid \(ppid) · uid \(uid) · gid \(gid)"
                 : "pid \(pid) · uid \(uid) · gid \(gid)"
    }
    var hasBundleInfo: Bool { !bundleIdentifier.isEmpty || !displayName.isEmpty }
    var displayTitle: String {
        if !displayName.isEmpty && !bundleIdentifier.isEmpty &&
            displayName.caseInsensitiveCompare(bundleIdentifier) != .orderedSame {
            return "\(displayName) — \(bundleIdentifier)"
        }
        if !displayName.isEmpty { return displayName }
        if !bundleIdentifier.isEmpty { return bundleIdentifier }
        return name
    }
    func withDetails(_ details: KRWProcessDetails) -> KRWProcessRow {
        KRWProcessRow(pid: pid, name: name, uid: uid, gid: gid,
                      ppid: details.ppid, kaddr: kaddr, path: details.path,
                      pathSource: details.pathSource,
                      bundleIdentifier: details.bundleIdentifier,
                      displayName: details.displayName,
                      nameSource: nameSource)
    }
}

struct KRWProcessDetails: Equatable {
    let ppid: UInt32
    let path: String
    let pathSource: String
    let bundleIdentifier: String
    let displayName: String
}

struct KRWScriptRow: Identifiable, Equatable {
    let name: String
    let size: UInt64
    let modified: Date
    var id: String { name }
}

final class EngineModel: ObservableObject {
    // MARK: Exploit state

    @Published var exploitState: KRWExploitState = .idle
    @Published var phase: KRWExploitPhase = .idle
    @Published var phaseDetail = ""
    @Published var failureStage = ""
    @Published var failureText = ""
    @Published var exploitSummary = ""
    @Published var deviceSummary = ""
    @Published var stopping = false

    // MARK: Kernel / target status

    @Published var kernelSlide = "-"
    @Published var kernelBase = "-"
    @Published var carrier = "-"
    @Published private(set) var attachedPid: Int32 = 0
    @Published private(set) var attachedName = ""
    @Published private(set) var attachedUid: UInt32 = 0
    @Published private(set) var attachedGid: UInt32 = 0
    @Published private(set) var attachedKaddr: UInt64 = 0

    // MARK: Target process

    @Published var processes: [KRWProcessRow] = []
    @Published var processError = ""
    @Published private(set) var lastAttachPid: Int32 = 0
    @Published private(set) var lastAttachName = ""
    @Published var processDetailsEnabled = true

    // MARK: Memory write gate

    @Published var writeEnabled = false
    @Published var writeStatus = "Read-only (default)"
    @Published var writeBusy = false

    // MARK: Keep-alive

    @Published var keepAliveEnabled = true
    @Published var keepAliveActive = false
    @Published var keepAliveStatus = "ON (armed)"

    // MARK: Overlay placeholder settings (applied in Phase 2)

    @Published var floatingIconEnabled = true
    @Published var overlayIconPosition = "right-center"
    @Published var overlayMenuSize = "370x420"

    // MARK: MCP server

    @Published var mcpRunning = false
    @Published var mcpDesiredEnabled = false
    @Published var mcpBusy = false
    @Published var mcpPortText = "8765"
    @Published var mcpEndpoint = ""
    @Published var mcpToken = ""
    @Published var mcpError = ""

    // MARK: Scripts

    @Published var scripts: [KRWScriptRow] = []
    @Published var scriptError = ""

    // MARK: Log

    @Published var logSaveEnabled = true
    @Published var logLines: [String] = []

    // MARK: Derived

    var ready: Bool { exploitState == .ready }
    var busy: Bool { exploitState == .running || stopping || writeBusy || mcpBusy }
    var attachedLabel: String {
        attachedPid > 0 ? "\(attachedName.isEmpty ? "?" : attachedName) (pid \(attachedPid))" : "None"
    }
    var attachedKaddrHex: String {
        attachedPid > 0 ? "0x" + String(attachedKaddr, radix: 16) : "-"
    }
    var attachedCredentialsLabel: String {
        attachedPid > 0 ? "uid \(attachedUid) · gid \(attachedGid)" : "-"
    }
    var logText: String {
        let tail = logLines.suffix(60).joined(separator: "\n")
        return tail.isEmpty ? "(no log lines)" : tail
    }
    var logShareText: String {
        let tail = logLines.suffix(200).joined(separator: "\n")
        return tail.isEmpty ? "(no log lines)" : tail
    }
    var logFileNote: String {
        let state = logSaveEnabled ? "" : " (file saving off)"
        return "Latest \(min(logLines.count, 60)) of \(logLines.count) lines · \(KRELogFilePath())\(state)"
    }

    private let workQueue = DispatchQueue(
        label: "com.shafuneko.krwengine.work", qos: .userInitiated)
    private var logObserver: NSObjectProtocol?
    private var attachObserver: NSObjectProtocol?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private var audioPlayer: AVAudioPlayer?
    private var pendingRestart = false
    private var scenePhaseIsBackground = false

    // MARK: Init / deinit

    init() {
        let defaults = UserDefaults.standard
        deviceSummary = KREDeviceSummary()
        exploitSummary = KREExploitSummary()

        lastAttachPid = Int32(defaults.integer(forKey: "KRWLastAttachPid"))
        lastAttachName = defaults.string(forKey: "KRWLastAttachName") ?? ""
        if defaults.object(forKey: "KRWProcessDetailsEnabled") != nil {
            processDetailsEnabled = defaults.bool(forKey: "KRWProcessDetailsEnabled")
        }
        if defaults.object(forKey: "KRWKeepAlive") != nil {
            keepAliveEnabled = defaults.bool(forKey: "KRWKeepAlive")
        }
        if defaults.object(forKey: "KRWFloatingIcon") != nil {
            floatingIconEnabled = defaults.bool(forKey: "KRWFloatingIcon")
        }
        overlayIconPosition = defaults.string(forKey: "KRWOverlayIconPosition")
            ?? "right-center"
        overlayMenuSize = defaults.string(forKey: "KRWOverlayMenuSize")
            ?? "370x420"
        if defaults.object(forKey: "KRWLogSaveEnabled") != nil {
            logSaveEnabled = defaults.bool(forKey: "KRWLogSaveEnabled")
        }
        KRELogSetFileSaveEnabled(logSaveEnabled)

        let savedPort = defaults.integer(forKey: "KRWMCPPort")
        let port = (savedPort >= 1024 && savedPort <= 65535) ? savedPort : 8765
        mcpPortText = String(port)
        mcpEndpoint = KREMCPEndpointURLForPort(UInt16(port))
        if defaults.object(forKey: "KRWMCPEnabled") != nil {
            mcpDesiredEnabled = defaults.bool(forKey: "KRWMCPEnabled")
        } else {
            // MCP is ON by default (token-authenticated, read-only by default)
            // so the owner/agent can connect immediately after launch.
            mcpDesiredEnabled = true
        }
        let server = KREMCPServer.shared()
        mcpToken = server.token
        if server.isRunning {
            mcpRunning = true
            mcpEndpoint = server.endpointURL
            mcpPortText = String(server.port)
        }

        keepAliveStatus = keepAliveEnabled ? "ON (armed)" : "OFF"
        refreshLogs()
        refreshAttach()
        refreshScripts()

        logObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.KRELogDidChange, object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshLogs()
        }
        attachObserver = NotificationCenter.default.addObserver(
            forName: NSNotification.Name.KREAttachDidChange, object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshAttach()
        }

        if mcpDesiredEnabled {
            let initialPort = UInt16(port)
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.mcpRunning, !self.mcpBusy else { return }
                self.startMCP(port: initialPort)
            }
        } else {
            KRELogWrite("[mcp] server disabled in Settings (default is ON)")
        }
        KRELogFootprint("app-launch")
    }

    deinit {
        if let logObserver {
            NotificationCenter.default.removeObserver(logObserver)
        }
        if let attachObserver {
            NotificationCenter.default.removeObserver(attachObserver)
        }
        audioPlayer?.stop()
        audioPlayer = nil
        try? AVAudioSession.sharedInstance().setActive(
            false, options: [.notifyOthersOnDeactivation])
    }

    // MARK: Refresh helpers

    func refreshLogs() {
        logLines = KRELogRecentLines()
    }

    func refreshAttach() {
        let pid = KREAttachedPID()
        let name = KREAttachedName()
        attachedPid = pid
        attachedName = pid > 0 ? name : ""
        attachedUid = pid > 0 ? KREAttachedUID() : 0
        attachedGid = pid > 0 ? KREAttachedGID() : 0
        attachedKaddr = pid > 0 ? KREAttachedKaddr() : 0
    }

    func clearLog() {
        KRELogClear()
        refreshLogs()
    }

    func refreshScripts() {
        let directory = EngineModel.scriptsDirectory()
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys),
            options: [.skipsHiddenFiles])) ?? []
        var rows: [KRWScriptRow] = []
        for url in urls {
            let ext = url.pathExtension.lowercased()
            guard ext == "js" || ext == "html" else { continue }
            let values = try? url.resourceValues(forKeys: keys)
            rows.append(KRWScriptRow(
                name: url.lastPathComponent,
                size: UInt64(values?.fileSize ?? 0),
                modified: values?.contentModificationDate ?? Date.distantPast))
        }
        scripts = rows.sorted {
            $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
        }
    }

    // MARK: Exploit lifecycle

    func runExploit() {
        guard exploitState != .running, exploitState != .ready,
              !stopping, !writeBusy, !mcpBusy else { return }
        exploitState = .running
        phase = .kaslr
        phaseDetail = "Starting KASLR recovery…"
        failureStage = ""
        failureText = ""
        exploitSummary = ""
        resetWriteState()
        UIApplication.shared.isIdleTimerDisabled = true

        workQueue.async { [weak self] in
            let ok = KRERunExploit({ line in
                KRELogWrite(line)
            }, { stage, detail in
                let mapped = KRWExploitPhase(rawValue: stage) ?? .kaslr
                DispatchQueue.main.async {
                    guard let self, self.exploitState == .running else { return }
                    if mapped.rawValue >= self.phase.rawValue {
                        self.phase = mapped
                        self.phaseDetail = detail
                    }
                }
            })
            let failure = KREExploitFailureText() as String
            let summary = KREExploitSummary() as String
            let device = KREDeviceSummary() as String

            DispatchQueue.main.async {
                guard let self else { return }
                UIApplication.shared.isIdleTimerDisabled = false
                self.exploitSummary = summary
                self.deviceSummary = device
                if ok {
                    self.exploitState = .ready
                    self.phase = .ready
                    self.phaseDetail = "Kernel R/W ready"
                    self.failureStage = ""
                    self.failureText = ""
                    self.kernelSlide = KREKernelSlideText()
                    self.kernelBase = KREKernelBaseText()
                    self.carrier = KRECarrierText()
                    self.resetWriteState()
                    if self.keepAliveEnabled {
                        self.startAudioKeepAlive()
                    } else {
                        self.keepAliveActive = false
                        self.keepAliveStatus = "OFF"
                    }
                    if self.scenePhaseIsBackground && !self.keepAliveEnabled {
                        // Keep-alive is OFF: do not leave KRW active after the
                        // app has moved to the background during a run.
                        self.stopExploit()
                        return
                    }
                    KRELogWrite("[target] no automatic attach; select a process manually from the process list")
                } else {
                    self.failureStage = self.phase.title
                    self.failureText = failure.isEmpty
                        ? "Exploit failed. See the log for details."
                        : failure
                    self.exploitState = .failed
                    self.phase = .idle
                    self.phaseDetail = ""
                    self.kernelSlide = "-"
                    self.kernelBase = "-"
                    self.carrier = "-"
                    self.resetWriteState()
                    self.stopAudioKeepAlive(log: false)
                    self.refreshAttach()
                }
            }
        }
    }

    func stopExploit() {
        guard exploitState != .running, !stopping else { return }
        stopping = true
        UIApplication.shared.isIdleTimerDisabled = true
        workQueue.async { [weak self] in
            let ok = KREStopExploit { line in
                KRELogWrite(line)
            }
            let stillActive = KREExploitReady()
            let summary = KREExploitSummary() as String
            DispatchQueue.main.async {
                guard let self else { return }
                self.stopping = false
                UIApplication.shared.isIdleTimerDisabled = false
                self.exploitSummary = summary
                if stillActive {
                    self.exploitState = .ready
                    self.kernelSlide = KREKernelSlideText()
                    self.kernelBase = KREKernelBaseText()
                    self.carrier = KRECarrierText()
                } else {
                    self.exploitState = ok ? .idle : .failed
                    self.phase = .idle
                    self.phaseDetail = ""
                    self.kernelSlide = "-"
                    self.kernelBase = "-"
                    self.carrier = "-"
                    self.resetWriteState()
                    self.stopAudioKeepAlive(log: false)
                    self.mcpRunning = KREMCPServer.shared().isRunning
                    if !ok {
                        self.failureStage = "Cleanup"
                        self.failureText = "Stop / cleanup reported errors. See the log."
                    } else {
                        self.failureStage = ""
                        self.failureText = ""
                    }
                }
                self.refreshAttach()
                if self.pendingRestart {
                    self.pendingRestart = false
                    self.runExploit()
                }
            }
        }
    }

    func restartExploit() {
        guard exploitState != .running, !stopping, !writeBusy, !mcpBusy else { return }
        if exploitState == .ready {
            pendingRestart = true
            stopExploit()
        } else {
            runExploit()
        }
    }

    // MARK: Target process attach

    private static func parseKaddr(_ text: String?) -> UInt64 {
        guard var value = text?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return 0 }
        if value.hasPrefix("0x") || value.hasPrefix("0X") {
            value.removeFirst(2)
        }
        return UInt64(value, radix: 16) ?? 0
    }

    private static func processRow(from item: [String: Any]) -> KRWProcessRow? {
        guard let pid = (item["pid"] as? NSNumber)?.int32Value,
              let name = item["name"] as? String,
              pid > 0, !name.isEmpty else { return nil }
        let uid = (item["uid"] as? NSNumber)?.uint32Value ?? 0
        let gid = (item["gid"] as? NSNumber)?.uint32Value ?? 0
        let ppid = (item["ppid"] as? NSNumber)?.uint32Value ?? 0
        let kaddr = parseKaddr(item["proc"] as? String)
        let path = (item["path"] as? String) ?? ""
        let pathSource = (item["pathSource"] as? String) ?? ""
        let bundleIdentifier = (item["bundleIdentifier"] as? String) ?? ""
        let displayName = (item["displayName"] as? String) ?? ""
        let source = (item["nameSource"] as? String) ?? "unknown"
        return KRWProcessRow(pid: pid, name: name, uid: uid, gid: gid,
                             ppid: ppid, kaddr: kaddr, path: path,
                             pathSource: pathSource,
                             bundleIdentifier: bundleIdentifier,
                             displayName: displayName, nameSource: source)
    }

    func selectProcess(_ row: KRWProcessRow) {
        attach(row)
    }

    private func attach(_ row: KRWProcessRow) {
        guard row.pid > 0, !row.name.isEmpty else {
            processError = "Invalid process row ignored"
            KRELogWrite("[attach] ignored invalid row pid=\(row.pid) name=\(row.name)")
            return
        }
        KREH5GGClearResults()
        KRESetAttachedProcessInfo(row.pid, row.name, row.uid, row.gid, row.kaddr)
        let defaults = UserDefaults.standard
        defaults.set(Int(row.pid), forKey: "KRWLastAttachPid")
        defaults.set(row.name, forKey: "KRWLastAttachName")
        defaults.set(Int(row.uid), forKey: "KRWLastAttachUID")
        defaults.set(Int(row.gid), forKey: "KRWLastAttachGID")
        defaults.set(row.kaddrHex, forKey: "KRWLastAttachKaddr")
        defaults.set(row.path, forKey: "KRWLastAttachPath")
        defaults.set(row.bundleIdentifier, forKey: "KRWLastAttachBundleID")
        lastAttachPid = row.pid
        lastAttachName = row.name
        refreshAttach()
        processError = ""
        let appDetail = row.hasBundleInfo ?
            " app=\(row.displayName) bundle=\(row.bundleIdentifier)" : ""
        let detail = "uid \(row.uid) gid \(row.gid) ppid \(row.ppid) kaddr \(row.kaddrHex) nameSource \(row.nameSource) path \(row.path.isEmpty ? "-" : row.path)\(appDetail)"
        KRELogWrite("[attach] selected \(row.name) (pid \(row.pid)) \(detail)")
    }

    func loadProcesses() {
        guard ready else {
            processes = []
            processError = "Run Exploit first"
            return
        }
        processError = ""
        KRELogFootprint("process-list-request")
        workQueue.async { [weak self] in
            autoreleasepool {
                var error: NSString?
                let list = KREListProcesses(&error)
                var rows: [KRWProcessRow] = []
                if let list {
                    for item in list {
                        if let row = EngineModel.processRow(from: item) {
                            rows.append(row)
                        }
                    }
                }
                if rows.count > 2048 { rows = Array(rows.prefix(2048)) }
                rows.sort { $0.pid < $1.pid }
                let message = error.map { $0 as String }
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.processes = rows
                    if list == nil {
                        self.processError = message ?? "process list failed"
                    }
                    KRELogFootprint("process-list-updated")
                }
            }
        }
    }

    func setProcessDetailsEnabled(_ enabled: Bool) {
        processDetailsEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "KRWProcessDetailsEnabled")
        KRELogWrite("[process] lazy details on row tap \(enabled ? "ON" : "OFF (lightweight only)")")
    }

    /// Lazily fetches metadata for ONE tapped process row. No bulk metadata is
    /// ever requested for the picker list.
    func loadProcessDetails(for row: KRWProcessRow,
                            completion: @escaping (KRWProcessDetails?, String?) -> Void) {
        let includeAppInfo = processDetailsEnabled
        KRELogFootprint("detail-request-start")
        workQueue.async { [weak self] in
            autoreleasepool {
                var error: NSString?
                let dict = KREProcessDetailsForProcess(
                    row.pid, row.kaddr, row.name, includeAppInfo, &error)
                var details: KRWProcessDetails?
                if let dict {
                    details = KRWProcessDetails(
                        ppid: (dict["ppid"] as? NSNumber)?.uint32Value ?? 0,
                        path: (dict["path"] as? String) ?? "",
                        pathSource: (dict["pathSource"] as? String) ?? "",
                        bundleIdentifier: (dict["bundleIdentifier"] as? String) ?? "",
                        displayName: (dict["displayName"] as? String) ?? "")
                }
                let message = error.map { $0 as String } ??
                    (details == nil ? "detail lookup failed" : nil)
                DispatchQueue.main.async {
                    if let details, let self,
                       let index = self.processes.firstIndex(where: { $0.pid == row.pid }) {
                        self.processes[index] = self.processes[index].withDetails(details)
                    }
                    KRELogFootprint("detail-request-done")
                    completion(details, message)
                }
            }
        }
    }

    // MARK: Write gate

    private func resetWriteState() {
        KRESetWriteAccess(false)
        writeEnabled = false
        writeStatus = "Read-only (default)"
    }

    func setWriteAccess(_ enabled: Bool) {
        guard !busy else { return }
        if !enabled {
            KRESetWriteAccess(false)
            writeEnabled = false
            writeStatus = "Read-only (default)"
            KRELogWrite("[policy] write access disabled (read-only mode)")
            return
        }
        guard ready else {
            writeStatus = "Run Exploit first"
            return
        }
        writeBusy = true
        workQueue.async { [weak self] in
            KRESetWriteAccess(true)
            var error: NSString?
            let ok = KREPMWriteSelfTest(&error)
            if !ok {
                KRESetWriteAccess(false)
            }
            let message = error.map { $0 as String } ?? "unknown error"
            DispatchQueue.main.async {
                guard let self else { return }
                self.writeBusy = false
                self.writeEnabled = ok
                self.writeStatus = ok
                    ? "Write enabled — readback self-test PASS"
                    : "Self-test failed: \(message)"
                KRELogWrite(ok
                    ? "[policy] write access enabled (opt-in); readback self-test PASS"
                    : "[policy] write opt-in failed: \(message)")
            }
        }
    }

    // MARK: MCP server

    var mcpPort: UInt16 {
        if let port = UInt16(mcpPortText), port >= 1024 { return port }
        return 8765
    }

    func updateMCPPort(_ text: String) {
        guard !mcpRunning, !mcpBusy else { return }
        let digits = String(text.filter { $0.isNumber }.prefix(5))
        mcpPortText = digits
        if let port = UInt16(digits), port >= 1024 {
            UserDefaults.standard.set(Int(port), forKey: "KRWMCPPort")
            mcpEndpoint = KREMCPEndpointURLForPort(port)
            mcpError = ""
        }
    }

    private func refreshMCPPreview() {
        mcpEndpoint = KREMCPEndpointURLForPort(mcpPort)
    }

    func setMCPEnabled(_ enabled: Bool) {
        guard !mcpBusy else { return }
        if enabled {
            let text = mcpPortText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let port = UInt16(text), port >= 1024 else {
                mcpError = "Invalid port (1024–65535)"
                return
            }
            mcpError = ""
            mcpEndpoint = KREMCPEndpointURLForPort(port)
            startMCP(port: port)
        } else {
            KREMCPServer.shared().stop()
            mcpRunning = false
            mcpError = ""
            mcpDesiredEnabled = false
            UserDefaults.standard.set(false, forKey: "KRWMCPEnabled")
            refreshMCPPreview()
            refreshLogs()
        }
    }

    private func startMCP(port: UInt16) {
        guard !mcpBusy, !mcpRunning else { return }
        mcpBusy = true
        mcpError = ""
        workQueue.async { [weak self] in
            var error: NSString?
            let server = KREMCPServer.shared()
            let ok = server.start(onPort: port, error: &error)
            let message = error.map { $0 as String } ?? ""
            let running = server.isRunning
            let endpoint = server.endpointURL
            let token = server.token
            let actualPort = server.port
            DispatchQueue.main.async {
                guard let self else { return }
                self.mcpBusy = false
                self.mcpRunning = running
                self.mcpEndpoint = running ? endpoint : KREMCPEndpointURLForPort(port)
                self.mcpToken = token
                if running {
                    self.mcpPortText = String(actualPort)
                    self.mcpDesiredEnabled = true
                    self.mcpError = ""
                    UserDefaults.standard.set(true, forKey: "KRWMCPEnabled")
                    UserDefaults.standard.set(Int(actualPort), forKey: "KRWMCPPort")
                    _ = ok
                } else {
                    self.mcpDesiredEnabled = false
                    self.mcpError = message.isEmpty ? "MCP server failed to start" : message
                    UserDefaults.standard.set(false, forKey: "KRWMCPEnabled")
                }
            }
        }
    }

    // MARK: Keep-alive

    func setKeepAlivePreference(_ enabled: Bool) {
        keepAliveEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "KRWKeepAlive")
        if enabled {
            if ready {
                startAudioKeepAlive()
            } else {
                keepAliveActive = false
                keepAliveStatus = "ON (armed)"
            }
        } else {
            stopAudioKeepAlive(log: false)
            keepAliveStatus = "OFF"
            KRELogWrite("[keepalive] disabled by setting")
        }
    }

    private func startAudioKeepAlive() {
        if keepAliveActive, let player = audioPlayer, player.isPlaying {
            keepAliveStatus = "ON (active)"
            return
        }
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let data = EngineModel.silentWAVData(sampleRate: 44_100, seconds: 1)
            let player = try AVAudioPlayer(data: data)
            player.numberOfLoops = -1
            player.volume = 0.0
            player.prepareToPlay()
            guard player.play() else {
                throw NSError(domain: "KRWEngine", code: 1, userInfo: [
                    NSLocalizedDescriptionKey: "AVAudioPlayer.play() returned false",
                ])
            }
            audioPlayer = player
            keepAliveActive = true
            keepAliveStatus = "ON (active)"
            let state = AVAudioSession.sharedInstance()
            KRELogWrite("[keepalive] enabled: audio background mode, category=\(state.category.rawValue) options=mixWithOthers sampleRate=\(state.sampleRate) otherAudio=\(state.isOtherAudioPlaying ? 1 : 0) playerPlaying=\(player.isPlaying ? 1 : 0)")
        } catch {
            audioPlayer?.stop()
            audioPlayer = nil
            keepAliveActive = false
            keepAliveStatus = "ON (failed: \(error.localizedDescription))"
            KRELogWrite("[keepalive] enable failed: \(error.localizedDescription)")
        }
    }

    private func stopAudioKeepAlive(log: Bool) {
        audioPlayer?.stop()
        audioPlayer = nil
        try? AVAudioSession.sharedInstance().setActive(
            false, options: [.notifyOthersOnDeactivation])
        keepAliveActive = false
        if keepAliveEnabled {
            keepAliveStatus = "ON (armed)"
        } else {
            keepAliveStatus = "OFF"
        }
        if log {
            KRELogWrite("[keepalive] audio stopped")
        }
    }

    private static func silentWAVData(sampleRate: UInt32, seconds: UInt32) -> Data {
        let channels: UInt16 = 1
        let bitsPerSample: UInt16 = 16
        let byteRate = sampleRate * UInt32(channels) * UInt32(bitsPerSample / 8)
        let blockAlign = channels * (bitsPerSample / 8)
        let dataSize = byteRate * seconds
        var data = Data()
        func appendString(_ value: String) {
            data.append(contentsOf: Array(value.utf8))
        }
        func appendLE16(_ value: UInt16) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func appendLE32(_ value: UInt32) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        data.reserveCapacity(Int(44 + dataSize))
        appendString("RIFF")
        appendLE32(36 + dataSize)
        appendString("WAVE")
        appendString("fmt ")
        appendLE32(16)
        appendLE16(1)
        appendLE16(channels)
        appendLE32(sampleRate)
        appendLE32(byteRate)
        appendLE16(blockAlign)
        appendLE16(bitsPerSample)
        appendString("data")
        appendLE32(dataSize)
        data.append(Data(count: Int(dataSize)))
        return data
    }

    // MARK: Overlay preferences (Phase 2 placeholders)

    func setFloatingIconEnabled(_ enabled: Bool) {
        floatingIconEnabled = enabled
        UserDefaults.standard.set(enabled, forKey: "KRWFloatingIcon")
    }

    func setOverlayIconPosition(_ value: String) {
        overlayIconPosition = value
        UserDefaults.standard.set(value, forKey: "KRWOverlayIconPosition")
    }

    func setOverlayMenuSize(_ value: String) {
        overlayMenuSize = value
        UserDefaults.standard.set(value, forKey: "KRWOverlayMenuSize")
    }

    // MARK: Scripts

    static func scriptsDirectory() -> URL {
        let documents = FileManager.default.urls(
            for: .documentDirectory, in: .userDomainMask)[0]
        let directory = documents.appendingPathComponent(
            "scripts", isDirectory: true)
        try? FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true)
        return directory
    }

    func deleteScript(named name: String) {
        let url = EngineModel.scriptsDirectory().appendingPathComponent(name)
        do {
            try FileManager.default.removeItem(at: url)
            scriptError = ""
            KRELogWrite("[scripts] deleted \(name)")
        } catch {
            scriptError = "Delete failed: \(error.localizedDescription)"
        }
        refreshScripts()
    }

    func importScript(url: URL) {
        let scoped = url.startAccessingSecurityScopedResource()
        defer {
            if scoped { url.stopAccessingSecurityScopedResource() }
        }
        let name = url.lastPathComponent
        let ext = url.pathExtension.lowercased()
        guard ext == "js" || ext == "html" else {
            scriptError = "Only .js or .html files can be imported"
            return
        }
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/") else {
            scriptError = "Invalid script name"
            return
        }
        do {
            let destination = EngineModel.scriptsDirectory()
                .appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: url, to: destination)
            scriptError = ""
            refreshScripts()
            KRELogWrite("[scripts] imported \(name)")
        } catch {
            scriptError = "Import failed: \(error.localizedDescription)"
        }
    }

    // MARK: Log settings

    func setLogSaveEnabled(_ enabled: Bool) {
        logSaveEnabled = enabled
        KRELogSetFileSaveEnabled(enabled)
        UserDefaults.standard.set(enabled, forKey: "KRWLogSaveEnabled")
    }

    // MARK: Scene lifecycle

    func handleScenePhase(_ scenePhase: ScenePhase) {
        scenePhaseIsBackground = (scenePhase == .background)
        if scenePhase == .background {
            handleBackground()
        } else if scenePhase == .active {
            handleForeground()
        }
    }

    private func handleForeground() {
        KRELogFootprint("app-foreground")
        refreshLogs()
        refreshAttach()
        exploitSummary = KREExploitSummary()
        deviceSummary = KREDeviceSummary()
        if ready {
            kernelSlide = KREKernelSlideText()
            kernelBase = KREKernelBaseText()
            carrier = KRECarrierText()
        }
        if keepAliveActive, let player = audioPlayer, !player.isPlaying {
            _ = player.play()
        }
        let server = KREMCPServer.shared()
        if server.isRunning && !mcpRunning {
            mcpRunning = true
            mcpEndpoint = server.endpointURL
            mcpToken = server.token
            mcpPortText = String(server.port)
        }
        if mcpDesiredEnabled && !mcpRunning && !mcpBusy && exploitState != .running {
            startMCP(port: mcpPort)
        }
        if keepAliveActive {
            KRELogWrite("[keepalive] foreground: audioPlaying=\(audioPlayer?.isPlaying == true ? 1 : 0) mcp=\(server.isRunning ? 1 : 0) port=\(server.port) krw=\(KREExploitReady() ? 1 : 0)")
        }
    }

    private func handleBackground() {
        KRELogFootprint("app-background")
        if keepAliveActive {
            if let player = audioPlayer, !player.isPlaying {
                _ = player.play()
            }
            let server = KREMCPServer.shared()
            KRELogWrite("[keepalive] background: keeping KRW and MCP alive; audioPlaying=\(audioPlayer?.isPlaying == true ? 1 : 0) category=\(AVAudioSession.sharedInstance().category.rawValue) mcp=\(server.isRunning ? 1 : 0) port=\(server.port) krw=\(KREExploitReady() ? 1 : 0)")
            return
        }

        let server = KREMCPServer.shared()
        let wasRunning = server.isRunning
        if wasRunning {
            server.stop()
            mcpRunning = false
        }
        KRELogWrite("[background] keep-alive inactive (enabled=\(keepAliveEnabled ? 1 : 0)): stopping MCP and deinitializing KRW; mcpWasRunning=\(wasRunning ? 1 : 0)")
        guard ready else { return }
        guard backgroundTask == .invalid else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask(
            withName: "KRWEngine cleanup"
        ) { [weak self] in
            DispatchQueue.main.async { self?.endBackgroundTask() }
        }
        workQueue.async { [weak self] in
            let ok = KREStopExploit { line in
                KRELogWrite(line)
            }
            let stillActive = KREExploitReady()
            let summary = KREExploitSummary() as String
            DispatchQueue.main.async {
                guard let self else { return }
                self.exploitSummary = summary
                if !stillActive {
                    self.exploitState = .idle
                    self.phase = .idle
                    self.phaseDetail = ""
                    self.kernelSlide = "-"
                    self.kernelBase = "-"
                    self.carrier = "-"
                    self.resetWriteState()
                    self.stopAudioKeepAlive(log: false)
                } else {
                    self.exploitState = .ready
                }
                if !ok && !stillActive {
                    self.exploitState = .failed
                    self.failureStage = "Cleanup"
                    self.failureText = "Background cleanup reported errors. See the log."
                }
                self.refreshAttach()
                self.endBackgroundTask()
            }
        }
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}
