import AppKit
import IOKit
import IOKit.ps
import IOKit.pwr_mgt
import ServiceManagement

// Правило sudo, разрешающее без пароля ровно две команды: включить и выключить запрет сна. / Allow exactly two sleep toggles without a password
let rulePath = "/etc/sudoers.d/no-sleep"
let lowBattery = 10

// MARK: - Состояние системы / System state

func powerFlag(_ key: String) -> Bool {
    let root = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPMrootDomain"))
    guard root != 0 else { return false }
    defer { IOObjectRelease(root) }
    let value = IORegistryEntryCreateCFProperty(root, key as CFString, kCFAllocatorDefault, 0)
    return (value?.takeRetainedValue() as? Bool) ?? false
}

func isSleepDisabled() -> Bool { powerFlag("SleepDisabled") }
func isLidClosed() -> Bool { powerFlag("AppleClamshellState") }

/// Процент заряда, если Mac работает от батареи; nil — если от сети. / Battery percentage or nil on AC power
func batteryPercentOnBattery() -> Int? {
    guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
          let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
    for source in list {
        guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
              d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
              d[kIOPSPowerSourceStateKey] as? String == kIOPSBatteryPowerValue,
              let now = d[kIOPSCurrentCapacityKey] as? Int,
              let max = d[kIOPSMaxCapacityKey] as? Int, max > 0 else { continue }
        return now * 100 / max
    }
    return nil
}

func hasRule() -> Bool { FileManager.default.fileExists(atPath: rulePath) }

// MARK: - Команды / Commands

@discardableResult
func run(_ path: String, _ args: [String]) -> Bool {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: path)
    p.arguments = args
    p.standardOutput = FileHandle.nullDevice
    p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return false }
    p.waitUntilExit()
    return p.terminationStatus == 0
}

/// Выполняет команду от администратора через системное окно пароля. / Request administrator approval in the system dialog
func runAsAdmin(_ command: String, prompt: String) -> Bool {
    run("/usr/bin/osascript", [
        "-e", "on run argv",
        "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
        "-e", "end run", command, prompt])
}

func setSleepDisabled(_ on: Bool, mayAsk: Bool) {
    let args = ["-a", "disablesleep", on ? "1" : "0"]
    if hasRule(), run("/usr/bin/sudo", ["-n", "/usr/bin/pmset"] + args) { return }
    guard mayAsk else { return }
    _ = runAsAdmin("/usr/bin/pmset " + args.joined(separator: " "),
                   prompt: on ? "«Не спать» хочет запретить Mac засыпать." : "«Не спать» хочет вернуть обычный сон.")
}

func installRule() -> Bool {
    let rule = "#\(getuid()) ALL=(root) NOPASSWD: /usr/bin/pmset -a disablesleep 0, /usr/bin/pmset -a disablesleep 1"
    // Файл проверяется visudo до установки, чтобы не сломать sudo. / Validate with visudo before installation
    return runAsAdmin("""
        t=$(/usr/bin/mktemp) && /usr/bin/printf '%s\\n' '\(rule)' > "$t" && /usr/sbin/visudo -cf "$t" \
        && /bin/mkdir -p /etc/sudoers.d && /usr/bin/install -m 0440 -o root -g wheel "$t" \(rulePath); r=$?; /bin/rm -f "$t"; exit $r
        """, prompt: "«Не спать» хочет переключать сон без пароля.")
}

// MARK: - Интерфейс / User interface

final class App: NSObject, NSApplicationDelegate, NSMenuDelegate {
    let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    let toggle = NSSwitch()
    let ruleItem = NSMenuItem(title: "Переключать без пароля", action: #selector(toggleRule), keyEquivalent: "")
    let loginItem = NSMenuItem(title: "Запускать при входе", action: #selector(toggleLogin), keyEquivalent: "")
    let screenItem = NSMenuItem(title: "Не показывать заставку", action: #selector(toggleScreen), keyEquivalent: "")
    var busy = false
    var screenAssertion: IOPMAssertionID?
    var keepScreen: Bool {
        get { UserDefaults.standard.object(forKey: "keepScreen") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "keepScreen") }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false

        let row = NSView(frame: NSRect(x: 0, y: 0, width: 270, height: 36))
        let label = NSTextField(labelWithString: "Не спать")
        label.font = .menuFont(ofSize: 0)
        toggle.target = self
        toggle.action = #selector(switched)
        for v in [label, toggle] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(v)
            v.centerYAnchor.constraint(equalTo: row.centerYAnchor).isActive = true
        }
        label.leadingAnchor.constraint(equalTo: row.leadingAnchor, constant: 16).isActive = true
        toggle.trailingAnchor.constraint(equalTo: row.trailingAnchor, constant: -16).isActive = true
        let switchItem = NSMenuItem()
        switchItem.view = row

        let quit = NSMenuItem(title: "Выйти", action: #selector(quitApp), keyEquivalent: "q")
        for i in [screenItem, ruleItem, loginItem, quit] { i.target = self }
        menu.items = [switchItem, screenItem, .separator(), ruleItem, loginItem, .separator(), quit]
        statusItem.menu = menu
        refresh()

        let timer = Timer(timeInterval: 30, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(timer, forMode: .common)
    }

    func refresh() {
        let on = isSleepDisabled()
        toggle.state = on ? .on : .off
        toggle.isEnabled = !busy
        ruleItem.state = hasRule() ? .on : .off
        ruleItem.isEnabled = !busy
        loginItem.state = SMAppService.mainApp.status == .enabled ? .on : .off
        screenItem.state = keepScreen ? .on : .off
        // При закрытой крышке запрет снимается, чтобы экран мог заблокироваться как обычно. / Release the assertion on lid close so the screen can lock
        holdScreen(on && keepScreen && !isLidClosed())
        let text = on ? "Не спать: включено" : "Не спать: выключено"
        let image = NSImage(systemSymbolName: on ? "cup.and.saucer.fill" : "moon.zzz", accessibilityDescription: text)
        image?.isTemplate = true
        statusItem.button?.image = image
        statusItem.button?.toolTip = text
    }

    /// Запрещает заставку и гашение экрана от бездействия; пароль и права не нужны. / Prevent idle screen saver and display sleep without privileges
    func holdScreen(_ hold: Bool) {
        if hold, screenAssertion == nil {
            var id = IOPMAssertionID(0)
            if IOPMAssertionCreateWithName(kIOPMAssertPreventUserIdleDisplaySleep as CFString,
                                           IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Не спать: без заставки" as CFString, &id) == kIOReturnSuccess {
                screenAssertion = id
            }
        } else if !hold, let id = screenAssertion {
            IOPMAssertionRelease(id)
            screenAssertion = nil
        }
    }

    @objc func toggleScreen() { keepScreen.toggle(); refresh() }

    func menuWillOpen(_ menu: NSMenu) { refresh() }

    func work(_ job: @escaping () -> Void, then: @escaping () -> Void = {}) {
        guard !busy else { return }
        busy = true
        refresh()
        DispatchQueue.global().async {
            job()
            DispatchQueue.main.async { self.busy = false; self.refresh(); then() }
        }
    }

    /// При почти пустой батарее возвращает обычный сон (возможно только с правилом «без пароля»). / Restore sleep on low battery when passwordless switching is enabled
    func tick() {
        refresh()
        guard isSleepDisabled(), hasRule(), let p = batteryPercentOnBattery(), p <= lowBattery else { return }
        work({ setSleepDisabled(false, mayAsk: false) }) {
            if !isSleepDisabled(), isLidClosed() { run("/usr/bin/pmset", ["sleepnow"]) }
        }
    }

    @objc func switched() {
        let on = toggle.state == .on
        statusItem.menu?.cancelTracking()
        if on, hasRule(), let p = batteryPercentOnBattery(), p <= lowBattery {
            refresh()
            return alert("Батарея почти пуста", "При заряде \(lowBattery)% и ниже режим не включается. Подключите зарядку.")
        }
        work({ setSleepDisabled(on, mayAsk: true) })
    }

    @objc func toggleRule() {
        if hasRule() {
            work({ _ = runAsAdmin("/bin/rm -f \(rulePath)", prompt: "«Не спать» хочет снова спрашивать пароль.") })
        } else {
            work({ _ = installRule() })
        }
    }

    @objc func toggleLogin() {
        do {
            if SMAppService.mainApp.status == .enabled { try SMAppService.mainApp.unregister() }
            else { try SMAppService.mainApp.register() }
        } catch { alert("Не получилось изменить автозапуск", error.localizedDescription) }
        refresh()
    }

    /// Выход сначала возвращает обычный сон; если пароль отменили, программа остаётся. / Restore sleep before quitting and stay open if authentication is cancelled
    @objc func quitApp() {
        guard isSleepDisabled() else { return NSApp.terminate(nil) }
        work({ setSleepDisabled(false, mayAsk: true) }) {
            if !isSleepDisabled() { NSApp.terminate(nil) }
        }
    }

    func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}

if CommandLine.arguments.contains("--status") {
    print("sleepDisabled=\(isSleepDisabled()) lidClosed=\(isLidClosed()) onBattery=\(batteryPercentOnBattery().map(String.init) ?? "no") rule=\(hasRule())")
    exit(0)
}
let app = NSApplication.shared
let delegate = App()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
