// Kofein — menu bar sleep controller (native IOKit power assertions)
// Build: ./build.sh   (produces build/Kofein.app)

import AppKit
import IOKit.pwr_mgt
import ServiceManagement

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
        case .indefinite: return "Bez omezení"
        case .m15: return "15 minut"
        case .h1: return "1 hodina"
        case .h2: return "2 hodiny"
        case .h4: return "4 hodiny"
        case .h8: return "8 hodin"
        }
    }
}

struct Flags {
    var display = false   // displej nezhasne      (PreventUserIdleDisplaySleep)
    var system = true     // systém neusne         (PreventSystemSleep — jen na adaptéru)
    var disk = false      // disk neusne           (PreventDiskIdle)
    // idle sleep je blokovaný vždy               (PreventUserIdleSystemSleep)

    /// IOKit assertion typy odpovídající caffeinate -i/-s/-d/-m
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
    }

    func applicationWillTerminate(_ notification: Notification) {
        stop()
        // Lid mód nikdy nenecháváme zapnutý po ukončení appky.
        if lidModeOn { setLidMode(false) }
    }

    // MARK: power assertions (IOKit)
    // Assertions patří procesu: při pádu/ukončení Kofeinu je kernel automaticky uvolní,
    // takže nic nemůže zůstat viset (dřív to řešil caffeinate -w PID).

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
                alert("Nepodařilo se zapnout Kofein",
                      "IOPMAssertionCreateWithName(\(type)) vrátil chybu 0x\(String(rc, radix: 16)).")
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

    // MARK: lid mode (pmset disablesleep)

    /// Čte `pmset -g` (blokující) — volat mimo main thread.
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

    /// `sudo -n` = nikdy se neptá na heslo; uspěje jen s NOPASSWD pravidlem pro přesně tento příkaz.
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
        // 1) Bez hesla přes sudoers pravidlo (/etc/sudoers.d/kofein), pokud existuje.
        if Self.runSudoPmset(arg) {
            lidModeOn = on
            refreshIcon()
            refreshLidStateAsync()
            return true
        }
        // 2) Fallback: admin dialog (NSAppleScript, musí běžet na main threadu).
        let cmd = "/usr/bin/pmset -a disablesleep \(arg)"
        let script = "do shell script \"\(cmd)\" with administrator privileges"
        var err: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&err)
        if err == nil { lidModeOn = on }
        refreshIcon()
        refreshLidStateAsync()   // ověř skutečný stav na pozadí
        if let err, (err[NSAppleScript.errorNumber] as? Int) != -128 {
            alert("pmset selhal", "\(err[NSAppleScript.errorMessage] ?? err)")
        }
        return err == nil
    }

    // MARK: UI

    private func remainingText() -> String? {
        guard let end = endDate else { return nil }
        let s = max(0, Int(end.timeIntervalSinceNow))
        let h = s / 3600, m = (s % 3600 + 59) / 60
        return h > 0 ? "\(h) h \(m) min" : "\(m) min"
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
        if let r = remainingText(), isActive {
            button.title = " " + r.replacingOccurrences(of: " min", with: "m").replacingOccurrences(of: " h ", with: "h ")
        } else {
            button.title = ""
        }
        button.toolTip = (isActive ? "Kofein: aktivní" : "Kofein: neaktivní") + " — \(Self.versionString)"
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        refreshLidStateAsync()   // pmset na pozadí, menu se neblokuje
        refreshIcon()
        menu.removeAllItems()

        let status: String
        if isActive {
            status = remainingText().map { "Aktivní — zbývá \($0)" } ?? "Aktivní — bez omezení"
        } else {
            status = "Neaktivní"
        }
        menu.addItem(disabledItem(status))
        menu.addItem(.separator())

        if isActive {
            menu.addItem(item("Vypnout", #selector(stopAction), key: "s"))
            menu.addItem(.separator())
        }

        menu.addItem(disabledItem("Spustit na:"))
        for (i, d) in Duration.allCases.enumerated() {
            let it = item("   " + d.title, #selector(startAction(_:)), key: i == 0 ? "k" : "")
            it.tag = i
            menu.addItem(it)
        }

        menu.addItem(.separator())
        menu.addItem(disabledItem("Režim (platí pro další spuštění):"))
        menu.addItem(toggle("   Systém neusne (jen na adaptéru)", flags.system, #selector(toggleSystem)))
        menu.addItem(toggle("   Displej nezhasne", flags.display, #selector(toggleDisplay)))
        menu.addItem(toggle("   Disk neusne", flags.disk, #selector(toggleDisk)))

        menu.addItem(.separator())
        let lid = toggle("Běžet i se zavřeným víkem (pmset, admin)", lidModeOn, #selector(toggleLid))
        lid.toolTip = "sudo pmset -a disablesleep 1 — vypne spánek úplně, i na baterii. Při ukončení Kofeinu se vrací zpět."
        menu.addItem(lid)

        menu.addItem(.separator())
        menu.addItem(toggle("Zapnout při startu Kofeinu", UserDefaults.standard.bool(forKey: "autoStart"), #selector(toggleAutoStart)))
        menu.addItem(toggle("Spouštět po přihlášení", SMAppService.mainApp.status == .enabled, #selector(toggleLoginItem)))
        menu.addItem(.separator())
        menu.addItem(item("O aplikaci Kofein…", #selector(aboutAction)))
        menu.addItem(item("Ukončit Kofein", #selector(quitAction), key: "q"))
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

    // MARK: actions

    @objc private func startAction(_ sender: NSMenuItem) { start(Duration.allCases[sender.tag]) }
    @objc private func stopAction() { stop() }

    private func restartIfActive() {
        guard isActive else { return }
        // zachovej zbývající čas
        if let end = endDate {
            let s = Int(end.timeIntervalSinceNow)
            start(seconds: max(s, 1))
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
            a.messageText = "Vypnout spánek úplně?"
            a.informativeText = "Mac neusne ani se zavřeným víkem, ani na baterii (pmset disablesleep 1). V batohu se bude hřát a vybíjet. Při ukončení Kofeinu se nastavení vrátí."
            a.addButton(withTitle: "Zapnout")
            a.addButton(withTitle: "Zrušit")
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
            alert("Login item", error.localizedDescription)
        }
    }

    @objc private func quitAction() { NSApp.terminate(nil) }

    // MARK: about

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

        body.append(NSAttributedString(string: "Drží Mac vzhůru — bez Amphetaminu, bez caffeinate.\n", attributes: normal))
        body.append(NSAttributedString(string: "Nativní IOKit power assertions · režim zavřeného víka (pmset)\n\n", attributes: small))
        var meta = "Sestaveno \(date)"
        if let commit { meta += " · \(commit)" }
        meta += "\nmacOS \(ProcessInfo.processInfo.operatingSystemVersionString)"
        body.append(NSAttributedString(string: meta, attributes: small))

        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Kofein",
            .applicationVersion: info["CFBundleShortVersionString"] as? String ?? "",
            .version: "build \(info["CFBundleVersion"] as? String ?? "?")",
            .credits: body,
        ])
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
