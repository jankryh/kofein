// Kofein — keep your Mac awake from the menu bar.
// Native IOKit power assertions + optional "closed lid" mode (pmset disablesleep).
// Build: ./build.sh   (produces build/Kofein.app)

import AppKit
import Carbon.HIToolbox
import UserNotifications
import CryptoKit
import IOKit.ps
import IOKit.pwr_mgt
import Security
import ServiceManagement

// MARK: - Localization

/// UI language: "system" (follow macOS), "en" or "cs". Switches live — no restart needed.
enum AppLanguage {
    static let supported = ["en", "cs"]
    static var choice: String {
        get { UserDefaults.standard.string(forKey: "ui.language") ?? "system" }
        set { UserDefaults.standard.set(newValue, forKey: "ui.language"); cachedBundle = nil }
    }
    /// The effective language code.
    static var code: String {
        if supported.contains(choice) { return choice }
        return Bundle.main.preferredLocalizations.first.flatMap { supported.contains($0) ? $0 : nil } ?? "en"
    }
    private static var cachedBundle: Bundle?
    static var bundle: Bundle {
        if let b = cachedBundle { return b }
        let b = Bundle.main.path(forResource: code, ofType: "lproj").flatMap(Bundle.init(path:)) ?? .main
        cachedBundle = b
        return b
    }
}

/// Looks up a key in Localizable.strings of the chosen language (en / cs). Falls back to the key itself.
func L(_ key: String, _ args: CVarArg...) -> String {
    let format = AppLanguage.bundle.localizedString(forKey: key, value: key, table: nil)
    return args.isEmpty ? format : String(format: format, locale: Fmt.locale, arguments: args)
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

/// Small user preferences for automation (1.5).
enum Prefs {
    static let d = UserDefaults.standard
    static func bool(_ k: String, _ def: Bool) -> Bool { d.object(forKey: k) == nil ? def : d.bool(forKey: k) }
    static var startOnAC: Bool { get { bool("auto.startOnAC", false) } set { d.set(newValue, forKey: "auto.startOnAC") } }
    static var stopOnBattery: Bool { get { bool("auto.stopOnBattery", false) } set { d.set(newValue, forKey: "auto.stopOnBattery") } }
    static var stopOnLock: Bool { get { bool("auto.stopOnLock", false) } set { d.set(newValue, forKey: "auto.stopOnLock") } }
    static var hotkey: Bool { get { bool("hotkey.enabled", true) } set { d.set(newValue, forKey: "hotkey.enabled") } }
    static var showCountdown: Bool { get { bool("ui.countdown", true) } set { d.set(newValue, forKey: "ui.countdown") } }
    static var notifyBeforeEnd: Bool { get { bool("ui.notifyBeforeEnd", true) } set { d.set(newValue, forKey: "ui.notifyBeforeEnd") } }
    /// Left click toggles; right click / ⌥-click / ⌃-click opens the menu (KeepingYouAwake style).
    static var leftClickToggles: Bool { get { bool("ui.leftClickToggles", false) } set { d.set(newValue, forKey: "ui.leftClickToggles") } }
}

// MARK: - Settings window

/// Plain AppKit settings window built from checkbox rows bound to closures.
final class SettingsWindowController: NSWindowController {
    struct Row { let title: String; let get: () -> Bool; let set: (Bool) -> Void }
    /// A pop-up choice: (value, title) options; get/set work with the value.
    struct Choice { let title: String; let options: [(String, String)]; let get: () -> String; let set: (String) -> Void }
    struct Section {
        let title: String; let rows: [Row]; var choices: [Choice] = []
        init(title: String, rows: [Row] = [], choices: [Choice] = []) { self.title = title; self.rows = rows; self.choices = choices }
    }

    private var boxes: [(NSButton, Row)] = []
    private var popups: [(NSPopUpButton, Choice)] = []
    var onChange: (() -> Void)?

    init(sections: [Section]) {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 440, height: 10),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = L("settings.title")
        win.isReleasedWhenClosed = false
        super.init(window: win)

        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 20, left: 24, bottom: 20, right: 24)
        for (i, sec) in sections.enumerated() {
            if i > 0 { stack.setCustomSpacing(16, after: stack.arrangedSubviews.last!) }
            let header = NSTextField(labelWithString: sec.title)
            header.font = .boldSystemFont(ofSize: NSFont.systemFontSize)
            stack.addArrangedSubview(header)
            for ch in sec.choices {
                let label = NSTextField(labelWithString: ch.title)
                let pop = NSPopUpButton(frame: .zero, pullsDown: false)
                for (value, title) in ch.options {
                    pop.addItem(withTitle: title)
                    pop.lastItem?.representedObject = value
                }
                if let i = ch.options.firstIndex(where: { $0.0 == ch.get() }) { pop.selectItem(at: i) }
                pop.target = self
                pop.action = #selector(chose(_:))
                popups.append((pop, ch))
                let row = NSStackView(views: [label, pop])
                row.orientation = .horizontal
                row.spacing = 8
                stack.addArrangedSubview(row)
            }
            for row in sec.rows {
                let b = NSButton(checkboxWithTitle: row.title, target: self, action: #selector(toggled(_:)))
                b.state = row.get() ? .on : .off
                boxes.append((b, row))
                stack.addArrangedSubview(b)
            }
        }
        stack.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            stack.topAnchor.constraint(equalTo: content.topAnchor),
            stack.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            content.widthAnchor.constraint(greaterThanOrEqualToConstant: 420),
        ])
        win.contentView = content
        win.layoutIfNeeded()
        win.setContentSize(content.fittingSize)
        win.center()
    }

    required init?(coder: NSCoder) { fatalError() }

    func refresh() { boxes.forEach { $0.0.state = $0.1.get() ? .on : .off } }

    @objc private func chose(_ sender: NSPopUpButton) {
        guard let ch = popups.first(where: { $0.0 === sender })?.1,
              let value = sender.selectedItem?.representedObject as? String else { return }
        ch.set(value)
        onChange?()
    }

    @objc private func toggled(_ sender: NSButton) {
        guard let row = boxes.first(where: { $0.0 === sender })?.1 else { return }
        row.set(sender.state == .on)
        refresh()
        onChange?()
    }
}

/// Locale-correct durations with proper plurals (cs: 1 minuta / 2 minuty / 5 minut) in the app's UI language.
enum Fmt {
    static var locale: Locale { Locale(identifier: AppLanguage.code) }
    private static func make(_ style: DateComponentsFormatter.UnitsStyle) -> DateComponentsFormatter {
        let f = DateComponentsFormatter()
        var cal = Calendar.current; cal.locale = locale
        f.calendar = cal
        f.allowedUnits = [.hour, .minute]
        f.unitsStyle = style
        return f
    }
    static func duration(_ seconds: Int) -> String {
        let rounded = (seconds + 59) / 60 * 60
        return make(.full).string(from: TimeInterval(max(rounded, 60))) ?? "\(rounded / 60) min"
    }
    static func time(_ date: Date) -> String {
        let f = DateFormatter(); f.locale = locale; f.timeStyle = .short; f.dateStyle = .none
        return f.string(from: date)
    }
    static func compact(_ seconds: Int) -> String { compactCountdown(seconds) }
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
    case missingSignature, badSignature, notNewer(String), gatekeeper
    var errorDescription: String? {
        switch self {
        case .invalidBundle: return "The downloaded archive does not contain a valid Kofein.app."
        case .teamMismatch: return "The update is not signed by the same Developer ID team — refusing to install."
        case .command(let c, let s): return "\(c) failed (exit \(s))."
        case .notWritable(let p): return L("update.error.notWritable", p)
        case .missingSignature: return "The release has no Ed25519 signature (.sig) — refusing to install."
        case .badSignature: return "The update's Ed25519 signature is invalid — refusing to install."
        case .notNewer(let v): return "The downloaded build (\(v)) is not newer than the installed one — refusing to install."
        case .gatekeeper: return "Gatekeeper rejected the update (not notarized) — refusing to install."
        }
    }
}

/// Ed25519 update signatures. The public key ships inside the app (Resources/update_public_key.txt);
/// the private key lives only in the maintainer's keychain (see Tools/sign_update.swift).
enum UpdateSignature {
    static var publicKey: Curve25519.Signing.PublicKey? {
        guard let url = Bundle.main.url(forResource: "update_public_key", withExtension: "txt"),
              let b64 = try? String(contentsOf: url, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines),
              let raw = Data(base64Encoded: b64) else { return nil }
        return try? Curve25519.Signing.PublicKey(rawRepresentation: raw)
    }

    static func verify(file: URL, signatureB64: String) -> Bool {
        guard let key = publicKey,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return false }
        return verifyEd25519(data: data, signatureB64: signatureB64,
                             publicKeyB64: key.rawRepresentation.base64EncodedString())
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
    static func isNewer(_ a: String, than b: String) -> Bool { versionIsNewer(a, than: b) }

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
        let sigAsset = rel.assets.first(where: { $0.name == asset.name + ".sig" })
        let sigURL = sigAsset.flatMap { URL(string: $0.browser_download_url) }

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
        case .alertFirstButtonReturn: download(url, signatureURL: sigURL)
        case .alertThirdButtonReturn: UserDefaults.standard.set(latest, forKey: "update.skipped")
        default: break
        }
    }

    private func download(_ url: URL, signatureURL: URL?) {
        let target = Bundle.main.bundlePath
        let parent = (target as NSString).deletingLastPathComponent
        guard FileManager.default.isWritableFile(atPath: parent) else {
            showAlert(L("update.error.title"), L("update.error.notWritable", parent))
            return
        }
        // Every release must carry an Ed25519 signature; without it we don't even download the archive.
        guard let signatureURL else {
            showAlert(L("update.error.title"), L("update.error.install", UpdateError.missingSignature.localizedDescription))
            return
        }
        URLSession.shared.dataTask(with: signatureURL) { sigData, sigResp, _ in
            guard (sigResp as? HTTPURLResponse)?.statusCode == 200, let sigData,
                  let signature = String(data: sigData, encoding: .utf8) else {
                DispatchQueue.main.async {
                    showAlert(L("update.error.title"), L("update.error.install", UpdateError.missingSignature.localizedDescription))
                }
                return
            }
            URLSession.shared.downloadTask(with: url) { tmp, resp, err in
                do {
                    if let err { throw err }
                    guard let tmp, (resp as? HTTPURLResponse)?.statusCode == 200 else {
                        throw UpdateError.command("download", Int32((resp as? HTTPURLResponse)?.statusCode ?? 0))
                    }
                    // Private 0700 work dir (mkdtemp) so nobody can swap files between verify and install.
                    var template = Array((NSTemporaryDirectory() + "kofein-update-XXXXXX").utf8CString)
                    guard mkdtemp(&template) != nil else { throw UpdateError.command("mkdtemp", errno) }
                    let work = URL(fileURLWithPath: String(cString: template), isDirectory: true)
                    let zip = work.appendingPathComponent("Kofein.zip")
                    try FileManager.default.moveItem(at: tmp, to: zip)   // must happen before this closure returns
                    guard UpdateSignature.verify(file: zip, signatureB64: signature) else { throw UpdateError.badSignature }
                    try self.install(zip: zip, work: work, target: target)
                } catch {
                    DispatchQueue.main.async {
                        showAlert(L("update.error.title"), L("update.error.install", error.localizedDescription))
                    }
                }
            }.resume()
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
              let newBundle = Bundle(url: newApp),
              newBundle.bundleIdentifier == Bundle.main.bundleIdentifier else {
            throw UpdateError.invalidBundle
        }
        // Anti-downgrade / replay: the downloaded bundle itself must be strictly newer.
        let newVersion = newBundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        let newBuild = Int(newBundle.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        let myBuild = Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0
        let newer = updateIsAcceptable(newVersion: newVersion, newBuild: newBuild,
                                       currentVersion: currentVersion, currentBuild: myBuild)
        guard newer else { throw UpdateError.notNewer("\(newVersion) (\(newBuild))") }

        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", newApp.path])
        // If this build is Developer ID signed, the update must come from the same team …
        if let myTeam = Self.teamID(of: Bundle.main.bundleURL) {
            guard Self.teamID(of: newApp) == myTeam else { throw UpdateError.teamMismatch }
            // … and must pass Gatekeeper (notarized). We keep the quarantine attribute — no bypass.
            do { try run("/usr/sbin/spctl", ["--assess", "--type", "execute", newApp.path]) }
            catch { throw UpdateError.gatekeeper }
        }

        // Swap: keep the old bundle until the new one is fully copied, roll back on failure,
        // and re-verify the code signature of what actually landed in place.
        let script = """
        while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
        T="$2"; N="$3"
        mv "$T" "$T.old" || exit 1
        if /usr/bin/ditto "$N" "$T" && /usr/bin/codesign --verify --deep --strict "$T"; then
          rm -rf "$T.old"
        else
          rm -rf "$T"; mv "$T.old" "$T"
        fi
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

// MARK: - Power state (IORegistry + IOPowerSources, no root, no pmset parsing)

enum PowerState {
    /// Reads a property of IOPMrootDomain (e.g. "SleepDisabled", "AppleClamshellState").
    static func rootDomainBool(_ key: String) -> Bool? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        guard let v = IORegistryEntryCreateCFProperty(service, key as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() else { return nil }
        return (v as? Bool) ?? (v as? NSNumber)?.boolValue
    }

    static var sleepDisabled: Bool { rootDomainBool("SleepDisabled") ?? false }
    static var lidClosed: Bool { rootDomainBool("AppleClamshellState") ?? false }
    /// False when an external display (or disablesleep) keeps the Mac running with the lid closed.
    static var clamshellCausesSleep: Bool { rootDomainBool("AppleClamshellCausesSleep") ?? true }

    /// (onBattery, percent) from IOPowerSources; percent is nil on desktops.
    static var battery: (onBattery: Bool, percent: Int?) {
        guard let blob = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(blob)?.takeRetainedValue() as? [CFTypeRef] else { return (false, nil) }
        let providing = IOPSGetProvidingPowerSourceType(blob)?.takeUnretainedValue() as String?
        let onBattery = providing == kIOPMBatteryPowerKey
        for ps in list {
            guard let d = IOPSGetPowerSourceDescription(blob, ps)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType,
                  let cur = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            return (onBattery, cur * 100 / max)
        }
        return (onBattery, nil)
    }
}

/// Fires `onChange` on power-source changes (plug/unplug, battery %) and thermal / Low Power Mode changes.
final class PowerMonitor {
    private var runLoopSource: CFRunLoopSource?
    private var observers: [NSObjectProtocol] = []
    var onChange: (() -> Void)?

    func start() {
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let src = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let me = Unmanaged<PowerMonitor>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { me.onChange?() }
        }, ctx)?.takeRetainedValue() {
            runLoopSource = src
            CFRunLoopAddSource(CFRunLoopGetMain(), src, .defaultMode)
        }
        let nc = NotificationCenter.default
        for name in [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            observers.append(nc.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.onChange?() })
        }
    }
}

/// Why closed-lid mode was switched off automatically (nil = it may stay on).
enum LidGuard {
    static let batteryFloor = 20   // %

    static var maxHours: Int {   // 0 = no limit
        get { UserDefaults.standard.object(forKey: "lid.maxHours") as? Int ?? 0 }
        set { UserDefaults.standard.set(newValue, forKey: "lid.maxHours") }
    }

    static func tripReason(since: Date?) -> String? {
        let b = PowerState.battery
        let thermal = ProcessInfo.processInfo.thermalState
        let trip = lidTrip(onBattery: b.onBattery, batteryPercent: b.percent, batteryFloor: batteryFloor,
                           thermalSerious: thermal == .serious || thermal == .critical,
                           lowPowerMode: ProcessInfo.processInfo.isLowPowerModeEnabled,
                           maxHours: maxHours, since: since)
        switch trip {
        case .battery(let p): return L("guard.battery", p)
        case .thermal: return L("guard.thermal")
        case .lowPower: return L("guard.lowPower")
        case .maxTime(let h): return L("guard.maxTime", h)
        case nil: return nil
        }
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
    private let powerMonitor = PowerMonitor()
    private var guardTimer: Timer?
    private var lastOnBattery: Bool?
    private var hotKeyRef: EventHotKeyRef?
    private var settingsWC: SettingsWindowController?
    private let statusMenu = NSMenu()
    private var lastStatusJSON = ""
    static let statusFile: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Kofein", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("status.json")
    }()

    /// Marker: Kofein itself turned disablesleep on (and when). Survives crashes so we can recover.
    private var lidOwnedSince: Date? {
        get { UserDefaults.standard.object(forKey: "lid.ownedSince") as? Date }
        set { UserDefaults.standard.set(newValue, forKey: "lid.ownedSince") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.autosaveName = "Kofein"
        statusMenu.delegate = self
        statusItem.button?.target = self
        statusItem.button?.action = #selector(statusClicked(_:))
        statusItem.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
        lidModeOn = PowerState.sleepDisabled
        refreshIcon()

        powerMonitor.onChange = { [weak self] in self?.powerChanged() }
        powerMonitor.start()
        guardTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in self?.powerChanged() }

        lastOnBattery = PowerState.battery.onBattery
        DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
            guard let self, Prefs.stopOnLock, self.isActive else { return }
            self.stop()
        }
        updateHotKey()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .provisional]) { _, _ in }

        recoverStuckSleepDisabled()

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

    /// Left click toggles (if enabled); right/⌥/⌃ click — or always, when disabled — opens the menu.
    @objc private func statusClicked(_ sender: NSStatusBarButton) {
        let ev = NSApp.currentEvent
        let wantsMenu = ev?.type == .rightMouseUp
            || ev?.modifierFlags.contains(.option) == true
            || ev?.modifierFlags.contains(.control) == true
        if Prefs.leftClickToggles && !wantsMenu {
            if isActive { stop() } else { start(.indefinite) }
            return
        }
        statusItem.menu = statusMenu          // attach just for this click, so the action keeps firing
        sender.performClick(nil)
        statusItem.menu = nil
    }

    // MARK: Settings

    @objc private func settingsAction() {
        if settingsWC == nil {
            typealias R = SettingsWindowController.Row
            let wc = SettingsWindowController(sections: [
                .init(title: L("settings.section.mode"), rows: [
                    R(title: L("menu.mode.system"), get: { [unowned self] in self.flags.system },
                      set: { [unowned self] v in self.flags.system = v; self.flags.save(); self.restartIfActive() }),
                    R(title: L("menu.mode.display"), get: { [unowned self] in self.flags.display },
                      set: { [unowned self] v in self.flags.display = v; self.flags.save(); self.restartIfActive() }),
                    R(title: L("menu.mode.disk"), get: { [unowned self] in self.flags.disk },
                      set: { [unowned self] v in self.flags.disk = v; self.flags.save(); self.restartIfActive() }),
                ]),
                .init(title: L("menu.automation"), rows: [
                    R(title: L("menu.auto.startOnAC"), get: { Prefs.startOnAC }, set: { Prefs.startOnAC = $0 }),
                    R(title: L("menu.auto.stopOnBattery"), get: { Prefs.stopOnBattery }, set: { Prefs.stopOnBattery = $0 }),
                    R(title: L("menu.auto.stopOnLock"), get: { Prefs.stopOnLock }, set: { Prefs.stopOnLock = $0 }),
                    R(title: L("menu.autoStart"), get: { UserDefaults.standard.bool(forKey: "autoStart") },
                      set: { UserDefaults.standard.set($0, forKey: "autoStart") }),
                ]),
                .init(title: L("settings.section.controls"), rows: [
                    R(title: L("menu.auto.hotkey"), get: { Prefs.hotkey },
                      set: { [unowned self] v in Prefs.hotkey = v; self.updateHotKey() }),
                    R(title: L("settings.leftClick"), get: { Prefs.leftClickToggles }, set: { Prefs.leftClickToggles = $0 }),
                    R(title: L("menu.auto.countdown"), get: { Prefs.showCountdown },
                      set: { [unowned self] v in Prefs.showCountdown = v; self.refreshIcon() }),
                    R(title: L("menu.auto.notify"), get: { Prefs.notifyBeforeEnd },
                      set: { [unowned self] v in Prefs.notifyBeforeEnd = v; self.scheduleEndingSoon() }),
                ]),
                .init(title: L("settings.section.language"), choices: [
                    SettingsWindowController.Choice(
                        title: L("settings.language"),
                        options: [("system", L("settings.language.system")), ("en", "English"), ("cs", "Čeština")],
                        get: { AppLanguage.choice },
                        set: { [unowned self] v in
                            AppLanguage.choice = v
                            self.languageChanged()
                        }),
                ]),
                .init(title: L("settings.section.general"), rows: [
                    R(title: L("menu.loginItem"), get: { SMAppService.mainApp.status == .enabled },
                      set: { [unowned self] _ in self.toggleLoginItem() }),
                    R(title: L("menu.autoUpdate"), get: { Updater.shared.autoCheck }, set: { Updater.shared.autoCheck = $0 }),
                ]),
            ])
            settingsWC = wc
        }
        settingsWC?.refresh()
        NSApp.activate(ignoringOtherApps: true)
        settingsWC?.showWindow(nil)
        settingsWC?.window?.makeKeyAndOrderFront(nil)
    }

    /// Re-creates everything that shows localized text: icon tooltip, VoiceOver label, the Settings
    /// window (menu is rebuilt on every open anyway) and the pending "ending soon" notification.
    private func languageChanged() {
        refreshIcon()
        scheduleEndingSoon()
        let frame = settingsWC?.window?.frame
        DispatchQueue.main.async { [weak self] in   // let the pop-up finish its action first
            guard let self else { return }
            self.settingsWC?.close()
            self.settingsWC = nil
            self.settingsAction()
            if let frame { self.settingsWC?.window?.setFrameTopLeftPoint(NSPoint(x: frame.minX, y: frame.maxY)) }
        }
    }

    // MARK: URL scheme  (kofein://activate?minutes=30 | ?hours=2 | ?until=17:30, deactivate, toggle, lid-off)

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls where url.scheme?.lowercased() == "kofein" { handle(url) }
    }

    private func handle(_ url: URL) {
        let cmd = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        let q = Dictionary(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .compactMap { i in i.value.map { (i.name.lowercased(), $0) } } ?? [], uniquingKeysWith: { $1 })
        switch cmd {
        case "activate", "start", "on":
            start(seconds: Self.seconds(from: q))          // idempotent: replaces any running session
        case "deactivate", "stop", "off":
            stop()
        case "toggle":
            if isActive { stop() } else { start(seconds: Self.seconds(from: q)) }
        case "lid-off":
            if lidModeOn { setLidMode(false) }              // turning closed-lid mode ON needs the menu (confirmation)
        case "settings", "preferences":
            settingsAction()
        default:
            NSLog("Kofein: unknown URL command %@", url.absoluteString)
        }
    }

    /// nil = indefinite. Accepts seconds / minutes / hours / until=HH:MM.
    static func seconds(from q: [String: String]) -> Int? { sessionSeconds(from: q) }

    // MARK: Global hotkey ⌃⌥⌘K (Carbon RegisterEventHotKey — needs no Accessibility permission)

    private static var handlerInstalled = false

    private func updateHotKey() {
        if let ref = hotKeyRef { UnregisterEventHotKey(ref); hotKeyRef = nil }
        guard Prefs.hotkey else { return }
        if !Self.handlerInstalled {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
                guard let userData else { return noErr }
                let me = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async { me.hotKeyPressed() }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), nil)
            Self.handlerInstalled = true
        }
        let id = EventHotKeyID(signature: OSType(0x4B4F_4649), id: 1)   // 'KOFI'
        let st = RegisterEventHotKey(UInt32(kVK_ANSI_K), UInt32(cmdKey | optionKey | controlKey), id,
                                     GetApplicationEventTarget(), 0, &hotKeyRef)
        if st != noErr { NSLog("Kofein: hotkey registration failed (%d)", st) }
    }

    private func hotKeyPressed() {
        if isActive { stop() } else { start(.indefinite) }
        NSSound(named: isActive ? "Tink" : "Pop")?.play()
    }

    // MARK: Notifications

    private func postNotification(_ title: String, _ body: String, id: String = UUID().uuidString, at date: Date? = nil) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        var trigger: UNNotificationTrigger?
        if let date {
            let dt = date.timeIntervalSinceNow
            guard dt > 1 else { return }
            trigger = UNTimeIntervalNotificationTrigger(timeInterval: dt, repeats: false)
        }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: c, trigger: trigger))
    }

    private func scheduleEndingSoon() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["ending-soon"])
        guard Prefs.notifyBeforeEnd, let end = endDate, end.timeIntervalSinceNow > 6 * 60 else { return }
        postNotification(L("notify.endingSoon.title"), L("notify.endingSoon.text", Fmt.time(end)),
                         id: "ending-soon", at: end.addingTimeInterval(-5 * 60))
    }

    // MARK: Power assertions (IOKit)
    // Assertions belong to this process: if Kofein quits or crashes, the kernel releases them,
    // so nothing can be left behind.

    private var isActive: Bool { !assertions.isEmpty }

    private func start(_ duration: Duration) { start(seconds: duration.seconds) }

    private func start(seconds: Int?) {
        stop()
        var created: [IOPMAssertionID] = []
        for type in flags.assertionTypes {
            // Timed sessions use the kernel-side timeout, so the assertion is released even if our
            // own timer never fires (sleep/wake glitch, hung main thread …).
            var props: [String: Any] = [
                kIOPMAssertionTypeKey: type,
                kIOPMAssertionLevelKey: kIOPMAssertionLevelOn,
                kIOPMAssertionNameKey: "Kofein",
            ]
            if let s = seconds {
                props[kIOPMAssertionTimeoutKey] = s
                props[kIOPMAssertionTimeoutActionKey] = kIOPMAssertionTimeoutActionRelease
            }
            var id = IOPMAssertionID(0)
            let rc = IOPMAssertionCreateWithProperties(props as CFDictionary, &id)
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
        scheduleEndingSoon()
        refreshIcon()
    }

    private func stop() {
        assertions.forEach { IOPMAssertionRelease($0) }
        assertions = []
        expiryTimer?.invalidate(); expiryTimer = nil
        ticker?.invalidate(); ticker = nil
        endDate = nil
        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["ending-soon"])
        refreshIcon()
    }

    // MARK: Closed-lid mode (pmset disablesleep)
    // State is read from IOPMrootDomain (SleepDisabled, AppleClamshellState) — no `pmset -g` parsing.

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

    /// Re-reads the real state and warns if it disagrees with what we think (Amphetamine-style silent drops).
    private func verifyLidState(expected: Bool? = nil) {
        let real = PowerState.sleepDisabled
        if let expected, real != expected {
            alert(L("lid.mismatch.title"), L(expected ? "lid.mismatch.notOn" : "lid.mismatch.notOff"))
        }
        if lidModeOn != real {
            lidModeOn = real
            if !real { lidOwnedSince = nil }
        }
        refreshIcon()
    }

    /// Power source / battery / thermal / Low Power Mode changed (or the 60 s safety tick).
    private func powerChanged() {
        verifyLidState()
        let onBattery = PowerState.battery.onBattery
        if let last = lastOnBattery, last != onBattery {
            if !onBattery, Prefs.startOnAC, !isActive { start(.indefinite) }
            if onBattery, Prefs.stopOnBattery, isActive { stop() }
        }
        lastOnBattery = onBattery
        guard lidModeOn, lidOwnedSince != nil else { return }
        if let reason = LidGuard.tripReason(since: lidOwnedSince) {
            setLidMode(false, interactive: false)
            notify(L("guard.title"), reason)
        }
    }

    /// After a crash/force-quit Kofein may have left SleepDisabled = 1 behind (it's persisted on disk).
    private func recoverStuckSleepDisabled() {
        guard PowerState.sleepDisabled else { lidOwnedSince = nil; return }
        let a = NSAlert()
        if lidOwnedSince != nil {
            a.messageText = L("recover.title")
            a.informativeText = L("recover.text.ours")
        } else {
            a.messageText = L("recover.title")
            a.informativeText = L("recover.text.foreign")
        }
        a.addButton(withTitle: L("recover.turnOff"))
        a.addButton(withTitle: L("recover.keep"))
        NSApp.activate(ignoringOtherApps: true)
        if a.runModal() == .alertFirstButtonReturn {
            setLidMode(false)
        } else if lidOwnedSince == nil {
            lidOwnedSince = Date()   // adopt it, so guards apply from now on
        }
    }

    /// When closed-lid mode ends while the lid is already shut (and no external display keeps it awake),
    /// resetting the flag alone won't put the Mac to sleep — the battery would drain overnight.
    private func sleepIfLidClosed() {
        guard PowerState.lidClosed else { return }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["sleepnow"]
        p.standardOutput = FileHandle.nullDevice
        p.standardError = FileHandle.nullDevice
        try? p.run()
    }

    private func notify(_ title: String, _ text: String) {
        NSLog("Kofein: %@ — %@", title, text)
        postNotification(title, text)
    }

    @discardableResult
    private func setLidMode(_ on: Bool, interactive: Bool = true) -> Bool {
        let arg = on ? "1" : "0"
        var ok = Self.runSudoPmset(arg)   // 1) passwordless via the sudoers rule, if installed
        if !ok, interactive {
            // 2) Fallback: standard admin password prompt (NSAppleScript must run on the main thread).
            //    The command is a hardcoded literal — nothing user-controlled is interpolated.
            let script = on
                ? "do shell script \"/usr/bin/pmset -a disablesleep 1\" with administrator privileges"
                : "do shell script \"/usr/bin/pmset -a disablesleep 0\" with administrator privileges"
            var err: NSDictionary?
            NSAppleScript(source: script)?.executeAndReturnError(&err)
            ok = err == nil
            if let err, (err[NSAppleScript.errorNumber] as? Int) != -128 {   // -128 = user cancelled
                alert(L("error.pmset.title"), "\(err[NSAppleScript.errorMessage] ?? err)")
            }
        }
        if ok {
            lidOwnedSince = on ? Date() : nil
            if !on { sleepIfLidClosed() }
        }
        verifyLidState(expected: ok ? on : nil)
        return ok
    }

    // MARK: UI

    private func remainingText() -> String? {
        guard let end = endDate else { return nil }
        return L("remaining.until", Fmt.duration(max(0, Int(end.timeIntervalSinceNow))), Fmt.time(end))
    }

    private func shortRemaining() -> String? {
        guard let end = endDate else { return nil }
        return Fmt.compact(max(0, Int(end.timeIntervalSinceNow)))
    }

    private var statusText: String {
        if isActive {
            return remainingText().map { L("status.active.remaining", $0) } ?? L("status.active.indefinite")
        }
        return L("status.inactive")
    }

    /// Machine-readable state for the `kofein status` CLI.
    private func writeStatus() {
        var d: [String: Any] = ["active": isActive, "closedLid": lidModeOn, "pid": ProcessInfo.processInfo.processIdentifier]
        if let end = endDate { d["endsAt"] = ISO8601DateFormatter().string(from: end) }
        guard let data = try? JSONSerialization.data(withJSONObject: d, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8), json != lastStatusJSON else { return }
        lastStatusJSON = json
        try? data.write(to: Self.statusFile, options: .atomic)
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
        button.title = (isActive && Prefs.showCountdown ? shortRemaining().map { " " + $0 } : nil) ?? ""
        button.toolTip = (isActive ? L("tooltip.active") : L("tooltip.inactive")) + " — \(Self.versionString)"
        // VoiceOver: describe state, not just "Kofein".
        var label = "Kofein, " + statusText
        if lidModeOn { label += ", " + L("menu.lid") }
        button.setAccessibilityLabel(label)
        writeStatus()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        verifyLidState()   // cheap IORegistry read, never blocks the menu
        refreshIcon()
        menu.removeAllItems()

        menu.addItem(disabledItem(statusText))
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
        menu.addItem(item("   " + L("menu.until"), #selector(untilAction)))
        menu.addItem(item("   " + L("menu.custom"), #selector(customAction)))

        menu.addItem(.separator())
        menu.addItem(disabledItem(L("menu.mode")))
        menu.addItem(toggle("   " + L("menu.mode.system"), flags.system, #selector(toggleSystem)))
        menu.addItem(toggle("   " + L("menu.mode.display"), flags.display, #selector(toggleDisplay)))
        menu.addItem(toggle("   " + L("menu.mode.disk"), flags.disk, #selector(toggleDisk)))

        menu.addItem(.separator())
        let lid = toggle(L("menu.lid"), lidModeOn, #selector(toggleLid))
        lid.toolTip = L("menu.lid.tooltip")
        menu.addItem(lid)
        let maxItem = NSMenuItem(title: "   " + L("menu.lid.max"), action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for h in [0, 2, 4, 8, 12] {
            let it = item(h == 0 ? L("menu.lid.max.none") : L("menu.lid.max.hours", h), #selector(setLidMax(_:)))
            it.tag = h
            it.state = LidGuard.maxHours == h ? .on : .off
            sub.addItem(it)
        }
        maxItem.submenu = sub
        menu.addItem(maxItem)
        menu.addItem(disabledItem("   " + L("menu.lid.guards", LidGuard.batteryFloor)))

        menu.addItem(.separator())
        let autoItem = NSMenuItem(title: L("menu.automation"), action: nil, keyEquivalent: "")
        let auto = NSMenu()
        auto.addItem(toggle(L("menu.auto.startOnAC"), Prefs.startOnAC, #selector(toggleStartOnAC)))
        auto.addItem(toggle(L("menu.auto.stopOnBattery"), Prefs.stopOnBattery, #selector(toggleStopOnBattery)))
        auto.addItem(toggle(L("menu.auto.stopOnLock"), Prefs.stopOnLock, #selector(toggleStopOnLock)))
        auto.addItem(.separator())
        auto.addItem(toggle(L("menu.auto.hotkey"), Prefs.hotkey, #selector(toggleHotkey)))
        auto.addItem(toggle(L("menu.auto.countdown"), Prefs.showCountdown, #selector(toggleCountdown)))
        auto.addItem(toggle(L("menu.auto.notify"), Prefs.notifyBeforeEnd, #selector(toggleNotify)))
        auto.addItem(.separator())
        auto.addItem(disabledItem(L("menu.auto.urlHint")))
        autoItem.submenu = auto
        menu.addItem(autoItem)
        menu.addItem(toggle(L("menu.autoStart"), UserDefaults.standard.bool(forKey: "autoStart"), #selector(toggleAutoStart)))
        menu.addItem(toggle(L("menu.loginItem"), SMAppService.mainApp.status == .enabled, #selector(toggleLoginItem)))
        menu.addItem(.separator())
        menu.addItem(item(L("menu.checkUpdates"), #selector(checkUpdatesAction)))
        menu.addItem(toggle(L("menu.autoUpdate"), Updater.shared.autoCheck, #selector(toggleAutoUpdate)))
        menu.addItem(item(L("menu.settings"), #selector(settingsAction), key: ","))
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
            if let reason = LidGuard.tripReason(since: nil) {   // don't even start if a guard would trip
                alert(L("guard.title"), reason)
                return
            }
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

    @objc private func toggleStartOnAC() { Prefs.startOnAC.toggle() }
    @objc private func toggleStopOnBattery() { Prefs.stopOnBattery.toggle() }
    @objc private func toggleStopOnLock() { Prefs.stopOnLock.toggle() }
    @objc private func toggleHotkey() { Prefs.hotkey.toggle(); updateHotKey() }
    @objc private func toggleCountdown() { Prefs.showCountdown.toggle(); refreshIcon() }
    @objc private func toggleNotify() { Prefs.notifyBeforeEnd.toggle(); scheduleEndingSoon() }

    /// Small input dialog; returns the trimmed text or nil when cancelled.
    private func ask(_ title: String, _ text: String, placeholder: String, initial: String = "") -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 220, height: 24))
        field.placeholderString = placeholder
        field.stringValue = initial
        a.accessoryView = field
        a.addButton(withTitle: L("button.start"))
        a.addButton(withTitle: L("lid.confirm.cancel"))
        NSApp.activate(ignoringOtherApps: true)
        a.window.initialFirstResponder = field
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        return field.stringValue.trimmingCharacters(in: .whitespaces)
    }

    @objc private func untilAction() {
        let suggestion = UserDefaults.standard.string(forKey: "last.until") ?? "17:30"
        guard let v = ask(L("until.title"), L("until.text"), placeholder: "17:30", initial: suggestion) else { return }
        guard let date = nextOccurrence(of: v) else { alert(L("until.title"), L("input.invalid")); return }
        UserDefaults.standard.set(v, forKey: "last.until")
        start(seconds: max(Int(date.timeIntervalSinceNow), 60))
    }

    @objc private func customAction() {
        let suggestion = UserDefaults.standard.string(forKey: "last.custom") ?? "90"
        guard let v = ask(L("custom.title"), L("custom.text"), placeholder: "90", initial: suggestion) else { return }
        guard let minutes = parseCustomMinutes(v) else { alert(L("custom.title"), L("input.invalid")); return }
        UserDefaults.standard.set(v, forKey: "last.custom")
        start(seconds: minutes * 60)
    }

    @objc private func setLidMax(_ sender: NSMenuItem) {
        LidGuard.maxHours = sender.tag
        powerChanged()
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
