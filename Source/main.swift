import Cocoa
import Foundation
import Security
import UserNotifications

let RESOURCES_PATH = Bundle.main.resourcePath ?? FileManager.default.currentDirectoryPath
let APP_FOLDER = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/BooConnect", isDirectory: true)
let CONFIG_PATH = APP_FOLDER.appendingPathComponent("Settings.plist")
let LEGACY_CONFIG_PATH = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".vpn_config.json")
let OPENCONNECT_BIN = "\(RESOURCES_PATH)/bin/openconnect"
let LOG_FILE_PATH = "/tmp/vpn_debug.log"

let STATUS_ICON_ASSETS_PATH = "\(RESOURCES_PATH)/Assets"
let STATUS_ICON_TEMPLATE_PATH = "\(STATUS_ICON_ASSETS_PATH)/Boo_Template.pdf"
let ICON_APP_PATH = "\(RESOURCES_PATH)/AppIcon.icns"
let SOUND_PATH = "\(RESOURCES_PATH)/Alert.caf"

struct VpnConfig: Codable, Equatable {
    var host: String = ""; var user: String = ""; var pin: String = ""; var sudo: String = ""
    var script: String?

    enum CodingKeys: String, CodingKey { case host, user, script }
}

struct LegacySecrets: Decodable {
    var pin: String?
    var sudo: String?
}

// ----- Keychain -----
enum Keychain {
    static let service = "hu.izsakirobi.BooConnect"

    static func query(_ account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
    }

    static func check(_ status: OSStatus) throws {
        if status != errSecSuccess { throw NSError(domain: NSOSStatusErrorDomain, code: Int(status)) }
    }

    static func read(_ account: String) throws -> String {
        var search = query(account)
        search[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(search as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        try check(status)
        return String(data: result as? Data ?? Data(), encoding: .utf8) ?? ""
    }

    static func save(_ value: String, account: String) throws {
        if value.isEmpty {
            let status = SecItemDelete(query(account) as CFDictionary)
            if status != errSecItemNotFound { try check(status) }
        } else {
            let data = [kSecValueData as String: Data(value.utf8)]
            var status = SecItemUpdate(query(account) as CFDictionary, data as CFDictionary)
            if status == errSecItemNotFound {
                status = SecItemAdd(query(account).merging(data) { $1 } as CFDictionary, nil)
            }
            try check(status)
        }
        if try read(account) != value { try check(errSecDecode) }
    }
}

// ----- Script Store -----
enum ScriptStore {
    static let exampleName = "vpnc-script.example"

    static func isSettings(_ name: String) -> Bool {
        name.caseInsensitiveCompare(CONFIG_PATH.lastPathComponent) == .orderedSame
    }

    static func url(_ name: String) -> URL { APP_FOLDER.appendingPathComponent(name) }

    static func prepareFolder() {
        let files = FileManager.default
        let example = url(exampleName).path
        try? files.createDirectory(at: APP_FOLDER, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if !files.fileExists(atPath: example) {
            try? files.copyItem(atPath: "\(RESOURCES_PATH)/\(exampleName)", toPath: example)
            try? files.setAttributes([.posixPermissions: 0o755], ofItemAtPath: example)
        }
    }

    static func names() -> [String] {
        let items = try? FileManager.default.contentsOfDirectory(at: APP_FOLDER, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)
        return (items ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true }
            .map { $0.lastPathComponent }
            .filter { $0 != exampleName && !isSettings($0) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func isInFolder(_ source: URL) -> Bool {
        source.resolvingSymlinksInPath().deletingLastPathComponent().path == APP_FOLDER.resolvingSymlinksInPath().path
    }

    static func wouldReplace(_ source: URL) -> Bool {
        let target = url(source.lastPathComponent).path
        return !isInFolder(source) && !isSettings(source.lastPathComponent) && FileManager.default.fileExists(atPath: target)
            && !FileManager.default.contentsEqual(atPath: source.path, andPath: target)
    }

    static func add(_ source: URL) throws {
        if isSettings(source.lastPathComponent) { throw CocoaError(.fileWriteInvalidFileName) }
        prepareFolder()
        let target = url(source.lastPathComponent)
        if !isInFolder(source) { try Data(contentsOf: source).write(to: target, options: .atomic) }
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: target.path)
    }

    static func problem(_ name: String) -> String? {
        let files = FileManager.default
        let path = url(name).path
        guard let script = try? files.attributesOfItem(atPath: path) else { return "\(name) is not in the script folder." }
        if script[.type] as? FileAttributeType != .typeRegular { return "\(name) must be a normal file, not a link or a folder." }

        for itemPath in [APP_FOLDER.path, path] {
            let item = try? files.attributesOfItem(atPath: itemPath)
            let owner = (item?[.ownerAccountID] as? NSNumber)?.uint32Value
            let mode = (item?[.posixPermissions] as? NSNumber)?.uint16Value ?? 0o777
            if owner != getuid() && owner != 0 { return "\(name) and its folder must be owned by you or by root." }
            if mode & 0o022 != 0 { return "\(name) or its folder is writable by other users." }
        }
        return files.isExecutableFile(atPath: path) ? nil : "\(name) is not executable."
    }
}


class SettingsWindowController: NSWindowController, NSWindowDelegate {
    var config: VpnConfig
    var inputs: [NSTextField] = []
    let scriptPopup = NSPopUpButton()
    var selectedScript: URL?
    var onSave: ((VpnConfig) -> Void)?

    init(config: VpnConfig) {
        self.config = config
        let sw = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 350, height: 315), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        sw.titlebarAppearsTransparent = true; sw.titleVisibility = .hidden; sw.center(); sw.isReleasedWhenClosed = false
        sw.animationBehavior = .alertPanel
        
        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 350, height: 315))
        effect.material = .popover; effect.state = .active
        sw.contentView = effect
        super.init(window: sw)
        sw.delegate = self

        let title = NSTextField(labelWithString: "Settings")
        title.font = .boldSystemFont(ofSize: 16); title.alignment = .center
        title.frame = NSRect(x: 0, y: 275, width: 350, height: 20)
        effect.addSubview(title)

        let fields: [(String, Bool, WritableKeyPath<VpnConfig, String>)] = [("Host:", false, \.host), ("User:", false, \.user), ("PIN:", true, \.pin), ("Mac Pass:", true, \.sudo)]
        for (i, item) in fields.enumerated() {
            let y = 225 - (i * 35)
            let lbl = NSTextField(labelWithString: item.0); lbl.alignment = .right
            lbl.frame = NSRect(x: 20, y: y, width: 80, height: 20)
            let txt = item.1 ? NSSecureTextField() : NSTextField()
            txt.frame = NSRect(x: 110, y: y, width: 200, height: 22); txt.stringValue = config[keyPath: item.2]
            effect.addSubview(lbl); effect.addSubview(txt); inputs.append(txt)
        }

        let scriptLabel = NSTextField(labelWithString: "Script:"); scriptLabel.alignment = .right
        scriptLabel.frame = NSRect(x: 20, y: 85, width: 80, height: 20)
        scriptPopup.frame = scriptPopup.frame(forAlignmentRect: NSRect(x: 110, y: 85, width: 200, height: 22))
        (scriptPopup.cell as? NSPopUpButtonCell)?.lineBreakMode = .byTruncatingMiddle
        scriptPopup.target = self; scriptPopup.action = #selector(scriptChanged)
        effect.addSubview(scriptLabel); effect.addSubview(scriptPopup)
        selectedScript = config.script.map { ScriptStore.url($0) }
        reloadScripts()

        let saveBtn = NSButton(title: "Save", target: self, action: #selector(saveClicked))
        saveBtn.frame = NSRect(x: 180, y: 20, width: 100, height: 32); saveBtn.keyEquivalent = "\r"
        if #available(macOS 11.0, *) { saveBtn.bezelColor = .systemBlue; saveBtn.controlSize = .large }

        let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancelBtn.frame = NSRect(x: 70, y: 20, width: 100, height: 32)
        if #available(macOS 11.0, *) { cancelBtn.controlSize = .large }

        effect.addSubview(saveBtn); effect.addSubview(cancelBtn)
    }
    required init?(coder: NSCoder) { fatalError() }

    // ----- Script Selection -----
    func reloadScripts() {
        var scripts = ScriptStore.names().map { ScriptStore.url($0) }
        if let selected = selectedScript {
            scripts.removeAll { $0.lastPathComponent == selected.lastPathComponent }
            scripts.insert(selected, at: 0)
        }

        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Default", action: nil, keyEquivalent: ""))
        for script in scripts {
            let item = NSMenuItem(title: script.lastPathComponent, action: nil, keyEquivalent: "")
            item.representedObject = script
            menu.addItem(item)
        }
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: "Choose...", action: nil, keyEquivalent: ""))
        scriptPopup.menu = menu
        scriptPopup.selectItem(at: selectedScript == nil ? 0 : 1)
    }

    @objc func scriptChanged() {
        if scriptPopup.indexOfSelectedItem == scriptPopup.numberOfItems - 1 {
            let panel = NSOpenPanel()
            panel.message = "Choose a script for OpenConnect"
            panel.canChooseDirectories = false; panel.allowsMultipleSelection = false
            if panel.runModal() == .OK, let picked = panel.url { selectedScript = picked }
        } else {
            selectedScript = scriptPopup.selectedItem?.representedObject as? URL
        }
        reloadScripts()
    }

    func storeScript() -> Bool {
        guard let source = selectedScript else { config.script = nil; return true }
        let name = source.lastPathComponent

        if ScriptStore.wouldReplace(source) {
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "Replace \(name)?"
            alert.informativeText = "A different script with this name is already in the script folder."
            alert.addButton(withTitle: "Replace")
            alert.addButton(withTitle: "Cancel")
            if alert.runModal() != .alertFirstButtonReturn { return false }
        }

        do { try ScriptStore.add(source) } catch {
            NSAlert(error: error).runModal()
            return false
        }
        config.script = name
        return true
    }

    @objc func saveClicked() {
        guard storeScript() else { return }
        config.host = inputs[0].stringValue; config.user = inputs[1].stringValue
        config.pin = inputs[2].stringValue; config.sudo = inputs[3].stringValue
        onSave?(config)
        window?.close(); NSApp.stopModal(withCode: .OK)
    }
    @objc func cancelClicked() { window?.close(); NSApp.stopModal(withCode: .cancel) }
    func windowWillClose(_ notification: Notification) { if NSApp.modalWindow == self.window { NSApp.stopModal(withCode: .cancel) } }
}

class SMSWindowController: NSWindowController, NSWindowDelegate {
    var input: NSTextField!; var code: String = ""

    init() {
        let width: CGFloat = 260
        let height: CGFloat = 230

        let sw = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
        sw.titlebarAppearsTransparent = true; sw.titleVisibility = .hidden; sw.center(); sw.isReleasedWhenClosed = false
        sw.animationBehavior = .alertPanel
        
        let effect = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        effect.material = .popover; effect.state = .active
        sw.contentView = effect
        super.init(window: sw)
        sw.delegate = self


        let icon = NSImageView(frame: NSRect(x: (width - 64) / 2, y: 140, width: 64, height: 64))
        if #available(macOS 11.0, *) {
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 64, weight: .regular)
            if let keyImage = NSImage(systemSymbolName: "key.viewfinder", accessibilityDescription: "Authentication") {
                icon.image = keyImage.withSymbolConfiguration(symbolConfig)
                icon.contentTintColor = .secondaryLabelColor 
            }
        } else {
            icon.image = NSImage(named: NSImage.lockLockedTemplateName)
        }
        effect.addSubview(icon)


        let desc = NSTextField(labelWithString: "Enter Token Code:")
        desc.font = .systemFont(ofSize: 13); desc.alignment = .center
        desc.frame = NSRect(x: 0, y: 105, width: width, height: 20)
        effect.addSubview(desc)


        input = NSTextField(frame: NSRect(x: 30, y: 65, width: 200, height: 24))
        if #available(macOS 11.0, *) { input.contentType = .oneTimeCode }
        input.alignment = .center
        effect.addSubview(input)


        let verifyBtn = NSButton(title: "Verify", target: self, action: #selector(verifyClicked))
        verifyBtn.frame = NSRect(x: 135, y: 20, width: 95, height: 32); verifyBtn.keyEquivalent = "\r"
        if #available(macOS 11.0, *) { verifyBtn.bezelColor = .systemBlue; verifyBtn.controlSize = .large }

        let cancelBtn = NSButton(title: "Cancel", target: self, action: #selector(cancelClicked))
        cancelBtn.frame = NSRect(x: 30, y: 20, width: 95, height: 32)
        if #available(macOS 11.0, *) { cancelBtn.controlSize = .large }

        effect.addSubview(verifyBtn); effect.addSubview(cancelBtn)
    }
    required init?(coder: NSCoder) { fatalError() }

    @objc func verifyClicked() { code = input.stringValue; window?.close(); NSApp.stopModal(withCode: .OK) }
    @objc func cancelClicked() { code = ""; window?.close(); NSApp.stopModal(withCode: .cancel) }
    func windowWillClose(_ notification: Notification) { if NSApp.modalWindow == self.window { NSApp.stopModal(withCode: .cancel) } }
}


class AppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    var statusItem: NSStatusItem!
    var process: Process?
    var outputPipe: Pipe?
    var inputPipe: Pipe?
    var config = VpnConfig()
    var isConnected = false
    var isWaitingForSMS = false
    var isPinMechanismArmed = false
    var hasSentPin = false
    
    var imgStatus: NSImage?
    var statusBadge: NSImageView?
    

    var mainWindow: NSWindow!
    var lblStatus: NSTextField!
    var btnAction: NSButton!
    var imgAppIcon: NSImageView!
    
    func applicationDidFinishLaunching(_ notification: Notification) {
        try? FileManager.default.removeItem(atPath: LOG_FILE_PATH)
        NSApp.setActivationPolicy(.accessory) 
        UNUserNotificationCenter.current().delegate = self
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
        
        imgStatus = loadStatusImage(path: STATUS_ICON_TEMPLATE_PATH)
        
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button { 
            button.image = imgStatus
            button.action = #selector(toggleMainWindow(_:)) 
            button.target = self
            addStatusBadge(to: button)
        }
        
        setupMainWindow()
        ScriptStore.prepareFolder()
        loadConfig()
        setUI(state: 0)
        
        if config.host.isEmpty || config.user.isEmpty { openSettings() }
    }
    
    func setupMainWindow() {
        let width: CGFloat = 300; let height: CGFloat = 350
        mainWindow = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        mainWindow.titlebarAppearsTransparent = true
        mainWindow.titleVisibility = .hidden
        mainWindow.isMovableByWindowBackground = true
        mainWindow.center()
        mainWindow.isReleasedWhenClosed = false
        mainWindow.animationBehavior = .alertPanel

        let effectView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: width, height: height))
        effectView.material = .popover
        effectView.state = .active
        mainWindow.contentView = effectView

        let topTitle = NSTextField(labelWithString: "BooConnect")
        topTitle.font = .boldSystemFont(ofSize: 13); topTitle.alignment = .center
        topTitle.frame = NSRect(x: 0, y: height - 30, width: width, height: 20)
        effectView.addSubview(topTitle)

        let gearBtn = NSButton(frame: NSRect(x: width - 40, y: height - 34, width: 30, height: 30))
        gearBtn.bezelStyle = .regularSquare; gearBtn.isBordered = false
        if #available(macOS 11.0, *) {
            let symbolConfig = NSImage.SymbolConfiguration(pointSize: 15, weight: .regular)
            if let gearImage = NSImage(systemSymbolName: "gearshape", accessibilityDescription: "Settings") {
                gearBtn.image = gearImage.withSymbolConfiguration(symbolConfig)
                gearBtn.contentTintColor = .secondaryLabelColor
            }
        } else {
            gearBtn.image = NSImage(named: NSImage.preferencesGeneralName)
        }
        gearBtn.target = self; gearBtn.action = #selector(showSettingsMenu(_:))
        effectView.addSubview(gearBtn)

        imgAppIcon = NSImageView(frame: NSRect(x: (width - 120) / 2, y: 160, width: 120, height: 120))
        imgAppIcon.image = NSImage(contentsOfFile: ICON_APP_PATH)
        effectView.addSubview(imgAppIcon)

        let mainTitle = NSTextField(labelWithString: "BooConnect")
        mainTitle.font = .boldSystemFont(ofSize: 24); mainTitle.alignment = .center
        mainTitle.frame = NSRect(x: 0, y: 110, width: width, height: 30)
        effectView.addSubview(mainTitle)

        lblStatus = NSTextField(labelWithString: "Ready to connect")
        lblStatus.font = .systemFont(ofSize: 13); lblStatus.alignment = .center
        lblStatus.textColor = .secondaryLabelColor
        lblStatus.frame = NSRect(x: 0, y: 80, width: width, height: 20)
        effectView.addSubview(lblStatus)

        btnAction = NSButton(frame: NSRect(x: (width - 160) / 2, y: 25, width: 160, height: 40))
        btnAction.title = "Connect"
        btnAction.target = self; btnAction.action = #selector(onActionClicked)
        btnAction.bezelStyle = .push
        if #available(macOS 11.0, *) { btnAction.controlSize = .large; btnAction.bezelColor = .systemBlue }
        effectView.addSubview(btnAction)
    }

    @objc func toggleMainWindow(_ sender: Any?) {
        if mainWindow.isVisible {
            mainWindow.orderOut(nil)
        } else {
            NSApp.activate(ignoringOtherApps: true)
            mainWindow.makeKeyAndOrderFront(nil)
        }
    }

    @objc func showSettingsMenu(_ sender: NSButton) {
        let menu = NSMenu()
        menu.addItem(NSMenuItem(title: "Preferences...", action: #selector(openSettings), keyEquivalent: ","))
        menu.addItem(NSMenuItem(title: "Open Script Folder", action: #selector(openScriptFolder), keyEquivalent: ""))
        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit BooConnect", action: #selector(quitApp), keyEquivalent: "q"))
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height), in: sender)
    }

    func setUI(state: Int) {
        DispatchQueue.main.async {
            switch state {
            case 0:
                self.updateStatusIcon(connected: false)
                self.lblStatus.stringValue = "Ready to connect"
                self.btnAction.title = "Connect"
                if #available(macOS 11.0, *) { self.btnAction.bezelColor = .systemBlue }
            case 1:
                self.updateStatusIcon(connected: false)
                self.lblStatus.stringValue = "Connecting..."
                self.btnAction.title = "Cancel"
                if #available(macOS 11.0, *) { self.btnAction.bezelColor = .systemGray }
            case 2:
                self.updateStatusIcon(connected: true)
                self.lblStatus.stringValue = "VPN Active"
                self.btnAction.title = "Disconnect"
                if #available(macOS 11.0, *) { self.btnAction.bezelColor = .systemRed }
            default: break
            }
        }
    }

    @objc func onActionClicked() {
        if isConnected || process != nil { disconnect() } else { connect() }
    }

    @objc func connect() {
        if config.sudo.isEmpty || config.user.isEmpty || config.host.isEmpty { openSettings(); return }
        if let script = config.script, let problem = ScriptStore.problem(script) { showScriptAlert(problem); return }
        isConnected = false; isWaitingForSMS = false; isPinMechanismArmed = false
        hasSentPin = false
        setUI(state: 1)
        
        let resetTask = Process()
        resetTask.launchPath = "/usr/bin/sudo"; resetTask.arguments = ["-k"]; resetTask.launch(); resetTask.waitUntilExit()
        
        process = Process()
        process?.launchPath = "/usr/bin/sudo"
        var arguments = ["-S", OPENCONNECT_BIN, "--server=\(config.host)", "--user=\(config.user)", "--protocol=anyconnect", "--useragent=AnyConnect"]
        if let script = config.script {
            let quotedPath = ScriptStore.url(script).path.replacingOccurrences(of: "'", with: "'\\''")
            arguments.append("--script='\(quotedPath)'")
        }
        process?.arguments = arguments
        
        process?.terminationHandler = { finished in
            DispatchQueue.main.async {
                guard self.process === finished else { return }
                self.process = nil
                if self.isConnected {
                    self.isConnected = false
                    self.setUI(state: 0)
                    self.sendNotification(title: "VPN", text: "Connection lost.")
                    self.playAlert()
                } else {
                    self.setUI(state: 0)
                }
            }
        }
        
        inputPipe = Pipe(); outputPipe = Pipe()
        process?.standardInput = inputPipe; process?.standardOutput = outputPipe; process?.standardError = outputPipe
        if let sudoData = (config.sudo + "\n").data(using: .utf8) { inputPipe?.fileHandleForWriting.write(sudoData) }
        outputPipe!.fileHandleForReading.readabilityHandler = { pipe in
            let data = pipe.availableData
            if !data.isEmpty, let str = String(data: data, encoding: .utf8) { self.handleOutput(str) }
        }
        do { try process?.run() } catch { disconnect() }
    }
    
    // ----- Script Folder -----
    func showScriptAlert(_ problem: String) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The custom script can not be used"
        alert.informativeText = problem
        alert.addButton(withTitle: "Open Script Folder")
        alert.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { openScriptFolder() }
    }

    @objc func openScriptFolder() {
        ScriptStore.prepareFolder()
        NSWorkspace.shared.open(APP_FOLDER)
    }

    func handleOutput(_ text: String) {
        let lower = text.lowercased()
        log("RAW: \(text.trimmingCharacters(in: .whitespacesAndNewlines))")
        if lower.contains("enter 'yes' to accept") || lower.contains("verify failed") { writeToProcess("yes\n"); return }
        if lower.contains("please enter your username and password") { isPinMechanismArmed = true }
        

        if (lower.contains("password:") || lower.contains("pin:")) && isPinMechanismArmed && !hasSentPin {
            log("Injecting PIN securely...")
            writeToProcess(config.pin + "\n")
            isPinMechanismArmed = false
            hasSentPin = true
        }
        
        if lower.contains("response:") && !lower.contains("got connect") {
            if !isWaitingForSMS {
                isWaitingForSMS = true
                DispatchQueue.main.async {
                    let code = self.askSMS()
                    self.isWaitingForSMS = false
                    if code.isEmpty { self.disconnect() }
                    else { self.writeToProcess(code + "\n") }
                }
            }
        }
        if (lower.contains("cstp connected") || lower.contains("got connect response")) && !isConnected {
            isConnected = true
            isPinMechanismArmed = false
            DispatchQueue.main.async {
                self.setUI(state: 2)
                self.sendNotification(title: "VPN", text: "Connected successfully.")
                self.playAlert()
            }
        }
    }
    
    func writeToProcess(_ text: String) { if let data = text.data(using: .utf8) { inputPipe?.fileHandleForWriting.write(data) } }
    
    @objc func disconnect() {
        if !isConnected && process == nil { return }
        isConnected = false
        process?.terminate()
        let killTask = Process(); killTask.launchPath = "/usr/bin/sudo"
        killTask.arguments = ["-S", "/usr/bin/pkill", "openconnect"]
        let killInput = Pipe(); killTask.standardInput = killInput
        killInput.fileHandleForWriting.write(Data((config.sudo + "\n").utf8))
        try? killTask.run(); killInput.fileHandleForWriting.closeFile()
        process = nil; isWaitingForSMS = false; isPinMechanismArmed = false
        hasSentPin = false
        DispatchQueue.main.async {
            self.setUI(state: 0)
            self.sendNotification(title: "VPN", text: "Disconnected.")
            self.playAlert()
        }
    }
    
    @objc func quitApp() { disconnect(); NSApp.terminate(nil) }
    
    func askSMS() -> String {
        let smsController = SMSWindowController()
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "v" {
                if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return nil }
            }
            return event
        }
        NSApp.activate(ignoringOtherApps: true)
        smsController.window?.makeKeyAndOrderFront(nil)
        smsController.window?.makeFirstResponder(smsController.input)
        let response = NSApp.runModal(for: smsController.window!)
        if let m = monitor { NSEvent.removeMonitor(m as Any) }
        return response == .OK ? smsController.code : ""
    }

    @objc func openSettings() {
        let settingsController = SettingsWindowController(config: self.config)
        settingsController.onSave = { newConfig in
            self.config = newConfig
            self.saveConfig()
        }
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "v" {
                if NSApp.sendAction(#selector(NSText.paste(_:)), to: nil, from: self) { return nil }
            }
            return event
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsController.window?.makeKeyAndOrderFront(nil)
        NSApp.runModal(for: settingsController.window!)
        if let m = monitor { NSEvent.removeMonitor(m as Any) }
    }
    
    func log(_ text: String) {
        let timestamp = DateFormatter.localizedString(from: Date(), dateStyle: .none, timeStyle: .medium)
        let logLine = "[\(timestamp)] \(text)\n"
        if let handle = FileHandle(forWritingAtPath: LOG_FILE_PATH) {
            handle.seekToEndOfFile(); try? handle.write(contentsOf: logLine.data(using: .utf8) ?? Data()); handle.closeFile()
        } else { try? logLine.write(toFile: LOG_FILE_PATH, atomically: true, encoding: .utf8) }
    }
    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification, withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .list])
    }
    @objc func refreshStatusIcon() {
        updateStatusIcon(connected: isConnected)
    }
    func updateStatusIcon(connected: Bool) {
        statusItem.button?.image = imgStatus
        statusBadge?.isHidden = !connected
        statusItem.button?.needsDisplay = true
    }
    func addStatusBadge(to button: NSStatusBarButton) {
        let size: CGFloat = 7
        let badge = NSImageView(frame: .zero)
        badge.image = greenBadgeImage(size: size)
        badge.imageScaling = .scaleProportionallyUpOrDown
        badge.isHidden = true
        badge.translatesAutoresizingMaskIntoConstraints = false
        button.addSubview(badge)
        NSLayoutConstraint.activate([
            badge.widthAnchor.constraint(equalToConstant: size),
            badge.heightAnchor.constraint(equalToConstant: size),
            badge.centerXAnchor.constraint(equalTo: button.centerXAnchor, constant: 5),
            badge.topAnchor.constraint(equalTo: button.topAnchor, constant: 2)
        ])
        statusBadge = badge
    }
    func greenBadgeImage(size: CGFloat) -> NSImage {
        let image = NSImage(size: NSSize(width: size, height: size))
        image.lockFocus()
        NSColor(calibratedRed: 0.0, green: 0.89, blue: 0.02, alpha: 1.0).setFill()
        NSBezierPath(ovalIn: NSRect(x: 0, y: 0, width: size, height: size)).fill()
        image.unlockFocus()
        image.isTemplate = false
        return image
    }
    func loadStatusImage(path: String) -> NSImage? {
        guard let image = NSImage(contentsOfFile: path) else { return nil }
        image.size = NSSize(width: 17, height: 18)
        image.isTemplate = true
        return image
    }

    // ----- Config -----
    func loadConfig() {
        do {
            if FileManager.default.fileExists(atPath: CONFIG_PATH.path) {
                config = try readConfig()
                config.pin = try Keychain.read("pin")
                config.sudo = try Keychain.read("sudo")
            } else if FileManager.default.fileExists(atPath: LEGACY_CONFIG_PATH.path) {
                try importLegacyConfig()
            }
        } catch { showConfigAlert(error) }
    }

    func importLegacyConfig() throws {
        let data = try Data(contentsOf: LEGACY_CONFIG_PATH)
        let legacy = try JSONDecoder().decode(LegacySecrets.self, from: data)
        config = try JSONDecoder().decode(VpnConfig.self, from: data)
        config.pin = try legacy.pin ?? Keychain.read("pin")
        config.sudo = try legacy.sudo ?? Keychain.read("sudo")
        try storeConfig()
        try FileManager.default.removeItem(at: LEGACY_CONFIG_PATH)
    }

    func readConfig() throws -> VpnConfig {
        try PropertyListDecoder().decode(VpnConfig.self, from: Data(contentsOf: CONFIG_PATH))
    }

    func storeConfig() throws {
        try Keychain.save(config.pin, account: "pin")
        try Keychain.save(config.sudo, account: "sudo")

        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        ScriptStore.prepareFolder()
        try encoder.encode(config).write(to: CONFIG_PATH, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: CONFIG_PATH.path)

        var stored = try readConfig()
        stored.pin = config.pin; stored.sudo = config.sudo
        if stored != config { throw CocoaError(.fileReadCorruptFile) }
    }

    func saveConfig() {
        do { try storeConfig(); playAlert() } catch { showConfigAlert(error) }
    }

    func showConfigAlert(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "The settings or passwords can not be loaded or saved"
        alert.informativeText = error.localizedDescription
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }

    func playAlert() { if FileManager.default.fileExists(atPath: SOUND_PATH) { Process.launchedProcess(launchPath: "/usr/bin/afplay", arguments: [SOUND_PATH]) } }
    func sendNotification(title: String, text: String) {
        let content = UNMutableNotificationContent()
        content.title = title; content.body = text
        let request = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request)
    }
}

let app = NSApplication.shared; let delegate = AppDelegate(); app.delegate = delegate; app.run()
