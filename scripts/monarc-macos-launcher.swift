import AppKit
import Foundation

enum LauncherAction: String, CaseIterable {
    case start = "Start MONARC"
    case update = "Update MONARC"
    case openBrowser = "Open In Browser"
    case status = "Display Status"
    case logs = "Display Logs"
    case editConfig = "Edit Config"
    case help = "Help"
    case stop = "Stop MONARC"

    var arguments: [String] {
        switch self {
        case .start:
            return ["up"]
        case .update:
            return ["update", "--migrate-cmd", "./scripts/update-all.sh"]
        case .openBrowser:
            return ["open"]
        case .status:
            return ["status"]
        case .logs:
            return ["logs", "--service", "monarc-frontoffice", "--tail", "200"]
        case .editConfig:
            return []
        case .help:
            return ["help"]
        case .stop:
            return ["down"]
        }
    }

    var detailTitle: String {
        switch self {
        case .start:
            return "Starting stack"
        case .update:
            return "Updating stack"
        case .openBrowser:
            return "Opening browser"
        case .status:
            return "Inspecting status"
        case .logs:
            return "Loading logs"
        case .editConfig:
            return "Opening config"
        case .help:
            return "Showing help"
        case .stop:
            return "Stopping stack"
        }
    }
}

struct RunnerFailure: Error {
    let message: String
}

final class LauncherApp: NSObject, NSApplicationDelegate {
    private let fileManager = FileManager.default
    private let executableURL: URL
    private let resourcesURL: URL
    private let runnerURL: URL
    private let envFileURL: URL
    private let logoURL: URL

    private var statusItem: NSStatusItem?
    private var actionItems: [NSMenuItem] = []
    private var actionButtons: [LauncherAction: NSButton] = [:]
    private var window: NSWindow?
    private var logoView: NSImageView?
    private var headlineLabel: NSTextField?
    private var actionLabel: NSTextField?
    private var detailLabel: NSTextField?
    private var credentialsLabel: NSTextField?
    private var outputView: NSTextView?
    private var spinner: NSProgressIndicator?
    private var currentProcess: Process?

    private let primaryButtonColor = NSColor(calibratedRed: 0.33, green: 0.24, blue: 0.10, alpha: 1.0)
    private let secondaryButtonColor = NSColor(calibratedRed: 0.52, green: 0.41, blue: 0.23, alpha: 1.0)
    private let disabledButtonColor = NSColor(calibratedRed: 0.78, green: 0.74, blue: 0.66, alpha: 1.0)

    init(executablePath: String = CommandLine.arguments[0]) throws {
        executableURL = URL(fileURLWithPath: executablePath).resolvingSymlinksInPath()
        let contentsURL = executableURL.deletingLastPathComponent().deletingLastPathComponent()
        resourcesURL = contentsURL.appendingPathComponent("Resources", isDirectory: true)
        runnerURL = resourcesURL.appendingPathComponent("run-monarc.sh")
        logoURL = resourcesURL.appendingPathComponent("compose/logo-monarc.png")

        let monarcHome = ProcessInfo.processInfo.environment["MONARC_HOME_DIR"] ?? "\(NSHomeDirectory())/.monarc-local"
        let composeURL = URL(fileURLWithPath: monarcHome, isDirectory: true)
            .appendingPathComponent("compose", isDirectory: true)
        envFileURL = composeURL.appendingPathComponent(".env")

        try fileManager.createDirectory(at: composeURL, withIntermediateDirectories: true)
        let bundledEnvExample = resourcesURL.appendingPathComponent("compose/.env.example")
        if !fileManager.fileExists(atPath: envFileURL.path),
           fileManager.fileExists(atPath: bundledEnvExample.path) {
            try fileManager.copyItem(at: bundledEnvExample, to: envFileURL)
        }
    }

    func runCLI(arguments: [String]) -> Int32 {
        do {
            let output = try runRunnerSync(arguments)
            if !output.isEmpty {
                FileHandle.standardOutput.write(Data(output.utf8))
            }
            return 0
        } catch {
            let message = errorMessage(from: error)
            if !message.isEmpty {
                FileHandle.standardError.write(Data(message.utf8))
                FileHandle.standardError.write(Data("\n".utf8))
            }
            return 1
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBar()
        setupWindow()
        showWindow()
        renderIdleState()
    }

    private func setupStatusBar() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.title = " MONARC"
            button.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            if let image = loadLogoImage() {
                image.size = NSSize(width: 18, height: 18)
                button.image = image
                button.imagePosition = .imageLeading
            }
        }

        let menu = NSMenu()
        for action in LauncherAction.allCases {
            let item = NSMenuItem(title: action.rawValue, action: #selector(handleMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = action
            menu.addItem(item)
            actionItems.append(item)
        }

        menu.addItem(.separator())

        let showWindowItem = NSMenuItem(title: "Show MONARC Window", action: #selector(showWindowFromMenu), keyEquivalent: "")
        showWindowItem.target = self
        menu.addItem(showWindowItem)

        let quitItem = NSMenuItem(title: "Quit", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        item.menu = menu
        statusItem = item
    }

    private func setupWindow() {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 520),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.center()
        window.title = "MONARC Local"
        window.isReleasedWhenClosed = false
        window.backgroundColor = NSColor(calibratedRed: 0.98, green: 0.96, blue: 0.92, alpha: 1.0)

        let contentView = NSView(frame: window.contentRect(forFrameRect: window.frame))
        contentView.wantsLayer = true
        contentView.layer?.backgroundColor = NSColor(calibratedRed: 0.98, green: 0.96, blue: 0.92, alpha: 1.0).cgColor
        window.contentView = contentView

        let logoView = NSImageView(frame: NSRect(x: 240, y: 428, width: 280, height: 62))
        logoView.imageScaling = .scaleProportionallyUpOrDown
        logoView.imageAlignment = .alignCenter
        if let image = loadLogoImage() {
            logoView.image = image
        } else {
            logoView.isHidden = true
        }
        contentView.addSubview(logoView)
        self.logoView = logoView

        let headline = NSTextField(labelWithString: "MONARC")
        headline.font = NSFont.systemFont(ofSize: 34, weight: .black)
        headline.textColor = NSColor(calibratedRed: 0.16, green: 0.15, blue: 0.12, alpha: 1.0)
        headline.alignment = .center
        headline.frame = NSRect(x: 40, y: 430, width: 680, height: 40)
        if !logoView.isHidden {
            headline.font = NSFont.systemFont(ofSize: 14, weight: .bold)
            headline.textColor = NSColor(calibratedRed: 0.35, green: 0.30, blue: 0.18, alpha: 1.0)
            headline.stringValue = "Local Control Panel"
            headline.frame = NSRect(x: 40, y: 398, width: 680, height: 20)
        }
        contentView.addSubview(headline)
        headlineLabel = headline

        let actionLabel = NSTextField(labelWithString: "Choose a MONARC action from the menu bar")
        actionLabel.font = NSFont.systemFont(ofSize: 16, weight: .semibold)
        actionLabel.textColor = NSColor(calibratedRed: 0.35, green: 0.30, blue: 0.18, alpha: 1.0)
        actionLabel.alignment = .center
        actionLabel.frame = NSRect(x: 40, y: 372, width: 680, height: 22)
        contentView.addSubview(actionLabel)
        self.actionLabel = actionLabel

        let detailLabel = NSTextField(labelWithString: "")
        detailLabel.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        detailLabel.textColor = NSColor(calibratedRed: 0.45, green: 0.40, blue: 0.28, alpha: 1.0)
        detailLabel.alignment = .center
        detailLabel.frame = NSRect(x: 80, y: 348, width: 600, height: 18)
        contentView.addSubview(detailLabel)
        self.detailLabel = detailLabel

        let buttonWidth: CGFloat = 148
        let buttonHeight: CGFloat = 32
        let buttonGap: CGFloat = 12
        let firstRowY: CGFloat = 298
        let secondRowY: CGFloat = 258
        let leftEdge: CGFloat = 66

        for (index, action) in LauncherAction.allCases.enumerated() {
            let row = CGFloat(index / 4)
            let column = CGFloat(index % 4)
            let button = NSButton(frame: NSRect(
                x: leftEdge + (buttonWidth + buttonGap) * column,
                y: row == 0 ? firstRowY : secondRowY,
                width: buttonWidth,
                height: buttonHeight
            ))
            button.title = action.rawValue
            button.bezelStyle = .shadowlessSquare
            button.isBordered = false
            button.controlSize = .regular
            button.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
            button.target = self
            button.action = #selector(handleWindowAction(_:))
            button.tag = index
            styleActionButton(button, action: action, enabled: true)
            contentView.addSubview(button)
            actionButtons[action] = button
        }

        let credentialsLabel = NSTextField(labelWithString: "Default login: admin@admin.localhost    Default password: admin")
        credentialsLabel.font = NSFont.systemFont(ofSize: 12, weight: .semibold)
        credentialsLabel.textColor = NSColor(calibratedRed: 0.35, green: 0.30, blue: 0.18, alpha: 1.0)
        credentialsLabel.alignment = .center
        credentialsLabel.frame = NSRect(x: 50, y: 218, width: 660, height: 18)
        contentView.addSubview(credentialsLabel)
        self.credentialsLabel = credentialsLabel

        let spinner = NSProgressIndicator(frame: NSRect(x: 366, y: 190, width: 28, height: 28))
        spinner.style = .spinning
        spinner.controlSize = .regular
        spinner.isDisplayedWhenStopped = false
        contentView.addSubview(spinner)
        self.spinner = spinner

        let scrollView = NSScrollView(frame: NSRect(x: 38, y: 38, width: 684, height: 140))
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        scrollView.wantsLayer = true
        scrollView.layer?.cornerRadius = 18
        scrollView.layer?.backgroundColor = NSColor(calibratedRed: 0.13, green: 0.12, blue: 0.10, alpha: 1.0).cgColor

        let outputView = NSTextView(frame: scrollView.bounds)
        outputView.isEditable = false
        outputView.isSelectable = true
        outputView.drawsBackground = true
        outputView.backgroundColor = NSColor(calibratedRed: 0.13, green: 0.12, blue: 0.10, alpha: 1.0)
        outputView.textColor = NSColor(calibratedRed: 0.93, green: 0.89, blue: 0.81, alpha: 1.0)
        outputView.insertionPointColor = outputView.textColor
        outputView.font = NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)
        outputView.textContainerInset = NSSize(width: 16, height: 18)
        scrollView.documentView = outputView
        contentView.addSubview(scrollView)
        self.outputView = outputView

        self.window = window
    }

    private func renderIdleState() {
        setBusy(false)
        actionLabel?.stringValue = "Use the window buttons or the MONARC menu bar item"
        detailLabel?.stringValue = "The window stays centered and streams progress for the selected action."
        outputView?.string = """
        MONARC is ready.

        Available actions:
        - Start MONARC
        - Update MONARC
        - Open In Browser
        - Display Status
        - Display Logs
        - Edit Config
        - Help
        - Stop MONARC

        Default login: admin@admin.localhost
        Default password: admin

        Config file:
        \(envFileURL.path)
        """
    }

    private func loadLogoImage() -> NSImage? {
        guard fileManager.fileExists(atPath: logoURL.path) else {
            return nil
        }
        return NSImage(contentsOf: logoURL)
    }

    @objc private func handleMenuAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? LauncherAction else {
            return
        }
        run(action)
    }

    @objc private func handleWindowAction(_ sender: NSButton) {
        let actions = LauncherAction.allCases
        guard sender.tag >= 0, sender.tag < actions.count else {
            return
        }
        run(actions[sender.tag])
    }

    @objc private func showWindowFromMenu() {
        showWindow()
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }

    private func showWindow() {
        guard let window else { return }
        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private func run(_ action: LauncherAction) {
        if currentProcess != nil {
            renderError("Another MONARC action is still running. Wait for it to finish before starting a new one.")
            return
        }

        showWindow()
        actionLabel?.stringValue = action.detailTitle
        detailLabel?.stringValue = "Running \(action.rawValue.lowercased())..."
        outputView?.string = ""
        appendOutput("[MONARC] \(action.rawValue)\n")

        switch action {
        case .editConfig:
            NSWorkspace.shared.open(envFileURL)
            detailLabel?.stringValue = "Opened \(envFileURL.lastPathComponent)."
            appendOutput("Opened config: \(envFileURL.path)\n")
        default:
            runRunnerAsync(action.arguments, title: action.detailTitle) { [weak self] result in
                guard let self else { return }
                switch result {
                case .success(let output):
                    if output.isEmpty {
                        self.appendOutput("Completed with no console output.\n")
                    }
                    switch action {
                    case .openBrowser:
                        self.detailLabel?.stringValue = "Browser opened."
                    case .start:
                        self.detailLabel?.stringValue = "MONARC started."
                    case .update:
                        self.detailLabel?.stringValue = "MONARC updated."
                    case .stop:
                        self.detailLabel?.stringValue = "MONARC stopped."
                    default:
                        self.detailLabel?.stringValue = "Completed."
                    }
                case .failure(let error):
                    self.renderError(self.errorMessage(from: error))
                }
            }
        }
    }

    private func runRunnerAsync(_ arguments: [String], title: String, completion: @escaping (Result<String, Error>) -> Void) {
        setBusy(true)

        let process = Process()
        process.executableURL = runnerURL
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        env["MONARC_ENV_FILE"] = env["MONARC_ENV_FILE"] ?? envFileURL.path
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        currentProcess = process

        let outputHandle = pipe.fileHandleForReading
        outputHandle.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else {
                return
            }
            DispatchQueue.main.async {
                self?.appendOutput(chunk)
            }
        }

        process.terminationHandler = { [weak self] task in
            outputHandle.readabilityHandler = nil
            let data = outputHandle.readDataToEndOfFile()
            let trailingOutput = String(decoding: data, as: UTF8.self)

            DispatchQueue.main.async {
                self?.currentProcess = nil
                self?.setBusy(false)
                if !trailingOutput.isEmpty {
                    self?.appendOutput(trailingOutput)
                }
                if task.terminationStatus == 0 {
                    completion(.success(trailingOutput))
                } else {
                    let message = trailingOutput.isEmpty ? "\(title) failed." : trailingOutput
                    completion(.failure(RunnerFailure(message: message)))
                }
            }
        }

        do {
            try process.run()
        } catch {
            currentProcess = nil
            setBusy(false)
            completion(.failure(error))
        }
    }

    private func runRunnerSync(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = runnerURL
        process.arguments = arguments

        var env = ProcessInfo.processInfo.environment
        env["MONARC_ENV_FILE"] = env["MONARC_ENV_FILE"] ?? envFileURL.path
        process.environment = env

        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe

        try process.run()
        process.waitUntilExit()

        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        let output = String(decoding: data, as: UTF8.self)
        if process.terminationStatus != 0 {
            throw RunnerFailure(message: output.isEmpty ? "Command failed." : output)
        }
        return output
    }

    private func setBusy(_ busy: Bool) {
        if busy {
            spinner?.startAnimation(nil)
        } else {
            spinner?.stopAnimation(nil)
        }
        actionItems.forEach { $0.isEnabled = !busy }
        for (action, button) in actionButtons {
            button.isEnabled = !busy
            styleActionButton(button, action: action, enabled: !busy)
        }
    }

    private func styleActionButton(_ button: NSButton, action: LauncherAction, enabled: Bool) {
        button.wantsLayer = true
        button.layer?.cornerRadius = 9
        button.layer?.borderWidth = 0
        button.layer?.backgroundColor = (enabled ? buttonColor(for: action) : disabledButtonColor).cgColor

        let titleColor = enabled ? NSColor.white : NSColor(calibratedWhite: 0.35, alpha: 1.0)
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        button.attributedTitle = NSAttributedString(
            string: action.rawValue,
            attributes: [
                .foregroundColor: titleColor,
                .font: NSFont.systemFont(ofSize: 12, weight: .semibold),
                .paragraphStyle: paragraph,
            ]
        )
    }

    private func buttonColor(for action: LauncherAction) -> NSColor {
        switch action {
        case .start, .update, .openBrowser:
            return primaryButtonColor
        case .stop:
            return NSColor(calibratedRed: 0.47, green: 0.16, blue: 0.11, alpha: 1.0)
        default:
            return secondaryButtonColor
        }
    }

    private func appendOutput(_ text: String) {
        guard let outputView else { return }
        let attributed = NSAttributedString(string: text)
        outputView.textStorage?.append(attributed)
        outputView.scrollToEndOfDocument(nil)
    }

    private func renderError(_ message: String) {
        setBusy(false)
        detailLabel?.stringValue = "Action failed."
        appendOutput("\n[ERROR]\n\(message)\n")
        NSApp.activate(ignoringOtherApps: true)
        NSSound.beep()
    }

    private func errorMessage(from error: Error) -> String {
        if let failure = error as? RunnerFailure {
            return failure.message
        }
        return String(describing: error)
    }
}

let exitCode: Int32
do {
    let launcher = try LauncherApp()
    if CommandLine.arguments.count > 1 {
        exitCode = launcher.runCLI(arguments: Array(CommandLine.arguments.dropFirst()))
    } else {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        app.delegate = launcher
        app.run()
        exitCode = 0
    }
} catch {
    FileHandle.standardError.write(Data("\(error)\n".utf8))
    exitCode = 1
}

exit(exitCode)
