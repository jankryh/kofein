// Kofein — keep your Mac awake from the menu bar.
// Native IOKit power assertions + optional "closed lid" mode (pmset disablesleep).
// Build: ./build.sh   (produces build/Kofein.app)

import AppKit
import IOKit.pwr_mgt
import Security
import ServiceManagement

// MARK: - Localization

/// Looks up a key in Localizable.strings (en / cs). Falls back to the key itself.
func L(_ key: String, _ args: CVarArg...) -> String {
    let format = NSLocalizedString(key, comment: "")
    return args.isEmpty ? format : String(format: format, arguments: args)
}

// MARK: - Model

enum Duration: CaseIterable {
    case indefinite, m15, h1, h2, h4, h8

    var seconds: Int? {
        switch self {
        case .indefinite: return nil
        case .m15: return 15 * 60
        case .h1: return 3600
        case .h2: return 2 * 3600
        case .h4: return 4 * 3600
        case .h8: return 8 * 3600
        }
    }

    var title: String {
        switch self {
        case .indefinite: return L("duration.indefinite")
        case .m15: return L("duration.15m")
        case .h1: return L("duration.1h")
        case .h2: return L("duration.2h")
        case .h4: return L("duration.4h")
        case .h8: return L("duration.8h")
        }
    }
}

struct Flags {
    var display = false   // keep display on        (PreventUserIdleDisplaySleep)
    var system = true     // keep system awake      (PreventSystemSleep — on AC power only)
    var disk = false      // keep disk spinning     (PreventDiskIdle)
    // idle system sleep is always prevented      (PreventUserIdleSystemSleep)

    /// IOKit assertion types, equivalent to `caffeinate -i/-s/-d/-m`.
    var assertionTypes: [String] {
        var a = [kIOPMAssertionTypePreventUserIdleSystemSleep as String]
        if system { a.append(kIOPMAssertionTypePreventSystemSleep as String) }
        if display { a.append(kIOPMAssertionTypePreventUserIdleDisplaySleep as String) }
        if disk { a.append(kIOPMAssertPreventDiskIdle as String) }
        return a
    }

    static func load() -> Flags {
        let d = UserDefaults.standard
        guard d.object(forKey: "flags.system") != nil else { return Flags() }
        return Flags(display: d.bool(forKey: "flags.display"),
                     system: d.bool(forKey: "flags.system"),
                     disk: d.bool(forKey: "flags.disk"))
    }

    func save() {
        let d = UserDefaults.standard
        d.set(display, forKey: "flags.display")
        d.set(system, forKey: "flags.system")
        d.set(disk, forKey: "flags.disk")
    }
}

func showAlert(_ title: String, _ text: String) {
    let a = NSAlert()
    a.messageText = title
    a.informativeText = text
    NSApp.activate(ignoringOtherApps: true)
    a.runModal()
}

// MARK: - Updater (GitHub Releases)
//
// Checks https://api.github.com/repos/<KofeinRepo>/releases/latest, compares the tag (vX.Y.Z)
// with CFBundleShortVersionString, downloads the first .zip asset, verifies it and replaces
// the running app in place, then relaunches.

struct GHRelease: Decodable {
    struct Asset: Decodable { let name: String; let browser_download_url: String }
    let tag_name: String
    let html_url: String
    let body: String?
    let assets: [Asset]
}

enum UpdateError: LocalizedError {
    case invalidBundle, teamMismatch, command(String, Int32), notWritable(String)
    var errorDescription: String? {
        switch self {
        case .invalidBundle: return "The downloaded archive does not contain a valid Kofein.app."
        case .teamMismatch: return "The update is not signed by the same Developer ID team — refusing to install."
        case .command(let c, let s): return "\(c) failed (exit \(s))."
        case .notWritable(let p): return L("update.error.notWritable", p)
        }
    }
}

final class Updater {
    static let shared = Updater()
    private var checking = false
    private var timer: Timer?

    var repo: String { Bundle.main.infoDictionary?["KofeinRepo"] as? String ?? "jankryh/kofein" }
    var currentVersion: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }

    var autoCheck: Bool {
        get { UserDefaults.standard.object(forKey: "update.auto") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "update.auto") }
    }

    /// Semantic-ish comparison: "1.10.0" > "1.9.3".
    static func isNewer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }
        let pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Quiet background checks: shortly after launch, then every 6 h (at most once a day).
    func startAutomaticChecks() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 15) { [weak self] in self?.autoCheckIfDue() }
        timer = Timer.scheduledTimer(withTimeInterval: 6 * 3600, repeats: true) { [weak self] _ in
            self?.autoCheckIfDue()
        }
    }

    private func autoCheckIfDue() {
        guard autoCheck else { return }
        let last = UserDefaults.standard.object(forKey: "update.lastCheck") as? Date ?? .distantPast
        if Date().timeIntervalSince(last) > 24 * 3600 { check(userInitiated: false) }
    }

    func check(userInitiated: Bool) {
        guard !checking else { return }
        checking = true
        UserDefaults.standard.set(Date(), forKey: "update.lastCheck")
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Kofein/\(currentVersion)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 20
        URLSession.shared.dataTask(with: req) { data, resp, err in
            DispatchQueue.main.async {
                self.checking = false
                self.handle(data: data, resp: resp, err: err, userInitiated: userInitiated)
            }
        }.resume()
    }

    private func handle(data: Data?, resp: URLResponse?, err: Error?, userInitiated: Bool) {
        if let err {
            if userInitiated { showAlert(L("update.error.title"), err.localizedDescription) }
            return
        }
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let data, let rel = try? JSONDecoder().decode(GHRelease.self, from: data) else {
            if userInitiated {
                showAlert(L("update.error.title"), code == 404 ? L("update.error.noRelease") : "HTTP \(code)")
            }
            return
        }
        let latest = rel.tag_name.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
        guard Self.isNewer(latest, than: currentVersion) else {
            if userInitiated { showAlert(L("update.upToDate.title"), L("update.upToDate.text", currentVersion)) }
            return
        }
        if !userInitiated, UserDefaults.standard.string(forKey: "update.skipped") == latest { return }
        guard let asset = rel.assets.first(where: { $0.name.lowercased().hasSuffix(".zip") }),
              let url = URL(string: asset.browser_download_url) else {
            if userInitiated { showAlert(L("update.error.title"), L("update.error.noAsset")) }
            return
        }

        var text = L("update.available.text", currentVersion)
        if let notes = rel.body?.trimmingCharacters(in: .whitespacesAndNewlines), !notes.isEmpty {
            text += "\n\n" + String(notes.prefix(800))
        }
        let a = NSAlert()
        a.messageText = L("update.available.title", latest)
        a.informativeText = text
        a.addButton(withTitle: L("update.install"))
        a.addButton(withTitle: L("update.later"))
        a.addButton(withTitle: L("update.skip"))
        NSApp.activate(ignoringOtherApps: true)
        switch a.runModal() {
        case .alertFirstButtonReturn: download(url)
        case .alertThirdButtonReturn: UserDefaults.standard.set(latest, forKey: "update.skipped")
        default: break
        }
    }

    private func download(_ url: URL) {
        let target = Bundle.main.bundlePath
        let parent = (target as NSString).deletingLastPathComponent
        guard FileManager.default.isWritableFile(atPath: parent) else {
            showAlert(L("update.error.title"), L("update.error.notWritable", parent))
            return
        }
        URLSession.shared.downloadTask(with: url) { tmp, resp, err in
            do {
                if let err { throw err }
                guard let tmp, (resp as? HTTPURLResponse)?.statusCode == 200 else {
                    throw UpdateError.command("download", Int32((resp as? HTTPURLResponse)?.statusCode ?? 0))
                }
                let work = FileManager.default.temporaryDirectory
                    .appendingPathComponent("kofein-update-\(UUID().uuidString)")
                try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
                let zip = work.appendingPathComponent("Kofein.zip")
                try FileManager.default.moveItem(at: tmp, to: zip)   // must happen before this closure returns
                try self.install(zip: zip, work: work, target: target)
            } catch {
                DispatchQueue.main.async {
                    showAlert(L("update.error.title"), L("update.error.install", error.localizedDescription))
                }
            }
        }.resume()
    }

    private func run(_ tool: String, _ args: [String]) throws {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try p.run()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw UpdateError.command((tool as NSString).lastPathComponent, p.terminationStatus) }
    }

    /// Team identifier from the code signature (nil for ad-hoc / unsigned bundles).
    static func teamID(of url: URL) -> String? {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess, let code else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dict = info as? [String: Any] else { return nil }
        return dict[kSecCodeInfoTeamIdentifier as String] as? String
    }

    /// Unzips, verifies and hands over to a tiny shell helper that swaps the bundle once we have quit.
    private func install(zip: URL, work: URL, target: String) throws {
        try run("/usr/bin/ditto", ["-x", "-k", zip.path, work.path])
        let newApp = work.appendingPathComponent("Kofein.app")
        guard FileManager.default.fileExists(atPath: newApp.path),
              Bundle(url: newApp)?.bundleIdentifier == Bundle.main.bundleIdentifier else {
            throw UpdateError.invalidBundle
        }
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
        // If this build is Developer ID signed, the update must come from the same team.
        if let myTeam = Self.teamID(of: Bundle.main.bundleURL) {
            guard Self.teamID(of: newApp) == myTeam else { throw UpdateError.teamMismatch }
        }
        try? run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", newApp.path])

        // Swap atomically-ish: keep the old bundle until the new one is fully copied, roll back on failure.
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        T="$2"; N="$3"
        mv "$T" "$T.old" || exit 1
        if /usr/bin/ditto "$N" "$T"; then rm -rf "$T.old"; else rm -rf "$T"; mv "$T.old" "$T"; fi
        /usr/bin/open "$T"
        rm -rf "$4"
        """
        let helper = Process()
        helper.executableURL = URL(fileURLWithPath: "/bin/sh")
        helper.arguments = ["-c", script, "kofein-updater",
                            String(ProcessInfo.processInfo.processIdentifier), target, newApp.path, work.path]
        try helper.run()
        DispatchQueue.main.async { NSApp.terminate(nil) }
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var assertions: [IOPMAssertionID] = []
    private var endDate: Date?
    private var expiryTimer: Timer?
    private var ticker: Timer?
    private var flags = Flags.load()
    private var lidModeOn = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
        refreshIcon()
        refreshLidStateAsync()

        if UserDefaults.standard.bool(forKey: "autoStart") {
            start(.indefinite)
        }
        Updater.shared.startAutomaticChecks()
    }

    func applicationWillTerminate(_ notification: Notification) {
        stop()
        // Never leave closed-lid mode enabled after the app quits.
        if lidModeOn { setLidMode(false) }
    }

    // MARK: Power assertions (IOKit)
    // Assertions belong to this process: if Kofein quits or crashes, the kernel releases them,
    // so nothing can be left behind.

    private var isActive: Bool { !assertions.isEmpty }

    private func start(_ duration: Duration) { start(seconds: duration.seconds) }

    private func start(seconds: Int?) {
        stop()
        let reason = "Kofein" as CFString
        var created: [IOPMAssertionID] = []
        for type in flags.assertionTypes {
            var id = IOPMAssertionID(0)
            let rc = IOPMAssertionCreateWithName(type as CFString,
                                                 IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                                 reason, &id)
            if rc == kIOReturnSuccess {
                created.append(id)
            } else {
                created.forEach { IOPMAssertionRelease($0) }
                alert(L("error.start.title"), L("error.start.text", type, String(rc, radix: 16)))
                refreshIcon()
                return
            }
        }
        assertions = created

        if let s = seconds {
            endDate = Date().addingTimeInterval(TimeInterval(s))
            expiryTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(s), repeats: false) { [weak self] _ in
                self?.stop()
            }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            self?.refreshIcon()
        }
        refreshIcon()
    }

    private func stop() {
        assertions.forEach { IOPMAssertionRelease($0) }
        assertions = []
        expiryTimer?.invalidate(); expiryTimer = nil
        ticker?.invalidate(); ticker = nil
        endDate = nil
        refreshIcon()
    }

    // MARK: Closed-lid mode (pmset disablesleep)

    /// Reads `pmset -g` (blocking) — call off the main thread.
    static func readSleepDisabled() -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["-g"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        let out = String(data: data, encoding: .utf8) ?? ""
        return out.split(separator: "\n").contains {
            $0.contains("SleepDisabled") && $0.trimmingCharacters(in: .whitespaces).hasSuffix("1")
        }
    }

    /// `sudo -n` never prompts for a password; it only succeeds with the NOPASSWD rule
    /// installed by install-sudoers.sh (scoped to exactly this command).
    static func runSudoPmset(_ arg: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/sudo")
        p.arguments = ["-n", "/usr/bin/pmset", "-a", "disablesleep", arg]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    private func refreshLidStateAsync() {
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let on = Self.readSleepDisabled()
            DispatchQueue.main.async {
                guard let self, self.lidModeOn != on else { return }
                self.lidModeOn = on
                self.refreshIcon()
            }
        }
    }

    @discardableResult
    private func setLidMode(_ on: Bool) -> Bool {
        let arg = on ? "1" : "0"
        // 1) Passwordless, via the sudoers rule (/etc/sudoers.d/kofein) if installed.
        if Self.runSudoPmset(arg) {
            lidModeOn = on
            refreshIcon()
            refreshLidStateAsync()
            return true
        }
        // 2) Fallback: standard admin password prompt (NSAppleScript must run on the main thread).
        let cmd = "/usr/bin/pmset -a disablesleep \(arg)"
        let script = "do shell script \"\(cmd)\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if err == nil { lidModeOn = on }
        refreshIcon()
        refreshLidStateAsync()   // verify the real state in the background
        if let err, (err[NSAppleScript.errorNumber] as? Int) != -128 {   // -128 = user cancelled
            alert(L("error.pmset.title"), "\(err[NSAppleScript.errorMessage] ?? err)")
        }
        return err == nil
    }

    // MARK: UI

    private func remainingText() -> String? {
        guard let end = endDate else { return nil }
        let s = max(0, Int(end.timeIntervalSinceNow))
        let h = s / 3600, m = (s % 3600 + 59) / 60
        return h > 0 ? L("remaining.hm", h, m) : L("remaining.m", m)
    }

    private func shortRemaining() -> String? {
        guard let end = endDate else { return nil }
        let s = max(0, Int(end.timeIntervalSinceNow))
        let h = s / 3600, m = (s % 3600 + 59) / 60
        return h > 0 ? "\(h)h \(m)m" : "\(m)m"
    }

    private func refreshIcon() {
        guard let button = statusItem?.button else { return }
        let name: String
        if lidModeOn { name = "laptopcomputer.and.arrow.down" }
        else if isActive { name = "cup.and.saucer.fill" }
        else { name = "cup.and.saucer" }
        let img = NSImage(systemSymbolName: name, accessibilityDescription: "Kofein")
        img?.isTemplate = true
        button.image = img
        button.imagePosition = .imageLeading
        button.title = (isActive ? shortRemaining().map { " " + $0 } : nil) ?? ""
        button.toolTip = (isActive ? L("tooltip.active") : L("tooltip.inactive")) + " — \(Self.versionString)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshLidStateAsync()   // pmset in the background, never blocks the menu
        refreshIcon()
        menu.removeAllItems()

        let status: String
        if isActive {
            status = remainingText().map { L("status.active.remaining", $0) } ?? L("status.active.indefinite")
        } else {
            status = L("status.inactive")
        }
        menu.addItem(disabledItem(status))
        menu.addItem(.separator())

        if isActive {
            menu.addItem(item(L("menu.stop"), #selector(stopAction), key: "s"))
            menu.addItem(.separator())
        }

        menu.addItem(disabledItem(L("menu.startFor")))
        for (i, d) in Duration.allCases.enumerated() {
            let it = item("   " + d.title, #selector(startAction(_:)), key: i == 0 ? "k" : "")
            it.tag = i
            menu.addItem(it)
        }

        menu.addItem(.separator())
        menu.addItem(disabledItem(L("menu.mode")))
        menu.addItem(toggle("   " + L("menu.mode.system"), flags.system, #selector(toggleSystem)))
        menu.addItem(toggle("   " + L("menu.mode.display"), flags.display, #selector(toggleDisplay)))
        menu.addItem(toggle("   " + L("menu.mode.disk"), flags.disk, #selector(toggleDisk)))

        menu.addItem(.separator())
        let lid = toggle(L("menu.lid"), lidModeOn, #selector(toggleLid))
        lid.toolTip = L("menu.lid.tooltip")
        menu.addItem(lid)

        menu.addItem(.separator())
        menu.addItem(toggle(L("menu.autoStart"), UserDefaults.standard.bool(forKey: "autoStart"), #selector(toggleAutoStart)))
        menu.addItem(toggle(L("menu.loginItem"), SMAppService.mainApp.status == .enabled, #selector(toggleLoginItem)))
        menu.addItem(.separator())
        menu.addItem(item(L("menu.checkUpdates"), #selector(checkUpdatesAction)))
        menu.addItem(toggle(L("menu.autoUpdate"), Updater.shared.autoCheck, #selector(toggleAutoUpdate)))
        menu.addItem(item(L("menu.about"), #selector(aboutAction)))
        menu.addItem(item(L("menu.quit"), #selector(quitAction), key: "q"))
    }

    private func item(_ title: String, _ sel: Selector, key: String = "") -> NSMenuItem {
        let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        it.target = self
        return it
    }

    private func toggle(_ title: String, _ on: Bool, _ sel: Selector) -> NSMenuItem {
        let it = item(title, sel)
        it.state = on ? .on : .off
        return it
    }

    private func disabledItem(_ title: String) -> NSMenuItem {
        let it = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        it.isEnabled = false
        return it
    }

    // MARK: Actions

    @objc private func startAction(_ sender: NSMenuItem) { start(Duration.allCases[sender.tag]) }
    @objc private func stopAction() { stop() }

    private func restartIfActive() {
        guard isActive else { return }
        // keep the remaining time
        if let end = endDate {
            start(seconds: max(Int(end.timeIntervalSinceNow), 1))
        } else {
            start(seconds: nil)
        }
    }

    @objc private func toggleSystem() { flags.system.toggle(); flags.save(); restartIfActive() }
    @objc private func toggleDisplay() { flags.display.toggle(); flags.save(); restartIfActive() }
    @objc private func toggleDisk() { flags.disk.toggle(); flags.save(); restartIfActive() }

    @objc private func toggleLid() {
        if !lidModeOn {
            let a = NSAlert()
            a.messageText = L("lid.confirm.title")
            a.informativeText = L("lid.confirm.text")
            a.addButton(withTitle: L("lid.confirm.ok"))
            a.addButton(withTitle: L("lid.confirm.cancel"))
            NSApp.activate(ignoringOtherApps: true)
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }
        setLidMode(!lidModeOn)
    }

    @objc private func toggleAutoStart() {
        let d = UserDefaults.standard
        d.set(!d.bool(forKey: "autoStart"), forKey: "autoStart")
    }

    @objc private func toggleLoginItem() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch {
            alert(L("error.loginItem.title"), error.localizedDescription)
        }
    }

    @objc private func quitAction() { NSApp.terminate(nil) }
    @objc private func checkUpdatesAction() { Updater.shared.check(userInitiated: true) }
    @objc private func toggleAutoUpdate() { Updater.shared.autoCheck.toggle() }

    // MARK: About

    static var versionString: String {
        let info = Bundle.main.infoDictionary ?? [:]
        let v = info["CFBundleShortVersionString"] as? String ?? "?"
        let b = info["CFBundleVersion"] as? String ?? "?"
        return "\(v) (build \(b))"
    }

    @objc private func aboutAction() {
        let info = Bundle.main.infoDictionary ?? [:]
        let date = info["KofeinBuildDate"] as? String ?? ""
        let commit = (info["KofeinCommit"] as? String).flatMap { $0.isEmpty ? nil : $0 }

        let body = NSMutableAttributedString()
        let p = NSMutableParagraphStyle(); p.alignment = .center; p.paragraphSpacing = 4
        let small: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .foregroundColor: NSColor.secondaryLabelColor, .paragraphStyle: p]
        let normal: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: NSFont.systemFontSize),
            .foregroundColor: NSColor.labelColor, .paragraphStyle: p]

        body.append(NSAttributedString(string: L("about.tagline") + "\n", attributes: normal))
        body.append(NSAttributedString(string: L("about.features") + "\n\n", attributes: small))
        var meta = L("about.built", date)
        if let commit { meta += " · \(commit)" }
        meta += "\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        meta += "\ngithub.com/\(Updater.shared.repo)"
        body.append(NSAttributedString(string: meta, attributes: small))

        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Kofein",
            .applicationVersion: info["CFBundleShortVersionString"] as? String ?? "",
            .version: "build \(info["CFBundleVersion"] as? String ?? "?")",
            .credits: body,
        ])
    }

    private func alert(_ title: String, _ text: String) { showAlert(title, text) }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
