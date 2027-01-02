import AppKit
import CFFmpeg

final class AppDelegate: NSObject, NSApplicationDelegate, CameraViewDelegate, NSMenuItemValidation, NSMenuDelegate {
    private var settings = Settings.load()
    private var window: NSWindow!
    private let grid = GridView(frame: NSRect(x: 0, y: 0, width: 960, height: 540))

    func applicationDidFinishLaunching(_ notification: Notification) {
        av_log_set_level(AV_LOG_FATAL)
        avformat_network_init()

        window = NSWindow(
            contentRect: grid.frame,
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered, defer: false)
        window.title = "Upinel RTSP Lite"
        window.backgroundColor = .black
        window.contentView = grid
        window.isReleasedWhenClosed = false
        window.center()
        window.setFrameAutosaveName("Upinel RTSP Lite")
        applyFloat()

        NSApp.mainMenu = buildMenu()
        for camera in settings.cameras where camera.disconnected != true { addTile(camera) }
        refreshHint()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if settings.cameras.isEmpty { addCamera() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: Cameras

    private func addTile(_ camera: Camera) {
        let tile = CameraView(camera: camera)
        tile.delegate = self
        // Keep tiles in the same order as the camera list.
        let later = settings.cameras.drop { $0.id != camera.id }.dropFirst().map(\.id)
        if let next = grid.tiles.first(where: { later.contains($0.camera.id) }) {
            grid.addSubview(tile, positioned: .below, relativeTo: next)
        } else {
            grid.addSubview(tile)
        }
        grid.needsLayout = true
        tile.start()
    }

    private func removeTile(_ view: CameraView) {
        view.stop()
        view.removeFromSuperview()
        grid.needsLayout = true
    }

    private func refreshHint() {
        grid.hintText = settings.cameras.isEmpty
            ? "No cameras yet — press ⌘N to add one"
            : "All cameras are disconnected — switch one on in the Cameras menu"
    }

    /// Cameras menu item: connect a disconnected camera, or disconnect a connected one.
    @objc private func toggleConnection(_ item: NSMenuItem) {
        guard let id = item.representedObject as? UUID,
              let index = settings.cameras.firstIndex(where: { $0.id == id }) else { return }
        let connect = settings.cameras[index].disconnected == true
        settings.cameras[index].disconnected = !connect
        settings.save()
        if connect {
            addTile(settings.cameras[index])
        } else if let tile = grid.tiles.first(where: { $0.camera.id == id }) {
            removeTile(tile)
        }
    }

    func cameraViewDisconnect(_ view: CameraView) {
        guard let index = settings.cameras.firstIndex(where: { $0.id == view.camera.id }) else { return }
        settings.cameras[index].disconnected = true
        settings.save()
        removeTile(view)
    }

    @objc private func addCamera() {
        guard let camera = promptCamera(title: "Add Camera", editing: nil) else { return }
        settings.cameras.append(camera)
        settings.save()
        addTile(camera)
        refreshHint()
    }

    @objc private func reconnectAll() {
        grid.tiles.forEach { $0.start() }
    }

    func cameraViewToggleZoom(_ view: CameraView) {
        grid.zoomed = grid.zoomed === view ? nil : view
    }

    func cameraViewEdit(_ view: CameraView) {
        guard let camera = promptCamera(title: "Edit Camera", editing: view.camera) else { return }
        update(view, to: camera)
    }

    func cameraViewToggleAudio(_ view: CameraView) {
        var camera = view.camera
        camera.audio = !(camera.audio ?? false)
        update(view, to: camera)
    }

    private func update(_ view: CameraView, to camera: Camera) {
        guard let index = settings.cameras.firstIndex(where: { $0.id == camera.id }) else { return }
        view.camera = camera
        settings.cameras[index] = camera
        settings.save()
        view.start()
    }

    func cameraViewRemove(_ view: CameraView) {
        removeTile(view)
        settings.cameras.removeAll { $0.id == view.camera.id }
        settings.save()
        refreshHint()
    }

    private func promptCamera(title: String, editing: Camera?) -> Camera? {
        let nameField = NSTextField(string: editing?.name ?? "")
        nameField.placeholderString = "Name (e.g. Front door)"
        let urlField = NSTextField(string: editing?.url ?? "")
        urlField.placeholderString = "rtsp:// or rtsps:// address"
        let backupField = NSTextField(string: (editing?.backups ?? []).joined(separator: "\n"))
        backupField.placeholderString = "Backup addresses (optional), separated by spaces or new lines"
        backupField.usesSingleLineMode = false
        backupField.cell?.wraps = true
        backupField.cell?.isScrollable = false
        let audioBox = NSButton(checkboxWithTitle: "Play audio", target: nil, action: nil)
        audioBox.state = editing?.audio == true ? .on : .off
        let tcpBox = NSButton(checkboxWithTitle: "TCP only (tick if the picture breaks up over UDP)", target: nil, action: nil)
        tcpBox.state = editing?.tcpOnly == true ? .on : .off
        let stack = NSStackView(views: [nameField, urlField, backupField, audioBox, tcpBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 176)
        nameField.widthAnchor.constraint(equalToConstant: 380).isActive = true
        urlField.widthAnchor.constraint(equalToConstant: 380).isActive = true
        backupField.widthAnchor.constraint(equalToConstant: 380).isActive = true
        backupField.heightAnchor.constraint(equalToConstant: 64).isActive = true

        let alert = NSAlert()
        alert.messageText = title
        alert.accessoryView = stack
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = nameField
        guard alert.runModal() == .alertFirstButtonReturn else { return nil }

        let url = urlField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty else { return nil }
        let name = nameField.stringValue.trimmingCharacters(in: .whitespaces)
        var camera = editing ?? Camera(name: "", url: "")
        camera.name = name.isEmpty ? "Camera \(settings.cameras.count + 1)" : name
        camera.url = url
        let backups = backupField.stringValue.split(whereSeparator: \.isWhitespace).map(String.init).filter { $0 != url }
        camera.backups = backups.isEmpty ? nil : backups
        camera.audio = audioBox.state == .on
        camera.tcpOnly = tcpBox.state == .on ? true : nil
        return camera
    }

    // MARK: Window

    @objc private func toggleFloat() {
        settings.floatOnTop.toggle()
        settings.save()
        applyFloat()
    }

    private func applyFloat() {
        window.level = settings.floatOnTop ? .floating : .normal
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        if item.action == #selector(toggleFloat) { item.state = settings.floatOnTop ? .on : .off }
        return true
    }

    /// Lists every camera under the fixed items; a tick means it is connected.
    func menuNeedsUpdate(_ menu: NSMenu) {
        while menu.items.count > 2 { menu.removeItem(at: 2) }
        guard !settings.cameras.isEmpty else { return }
        menu.addItem(.separator())
        for (i, camera) in settings.cameras.enumerated() {
            let item = menu.addItem(withTitle: camera.name, action: #selector(toggleConnection(_:)),
                                    keyEquivalent: i < 9 ? "\(i + 1)" : "")
            item.representedObject = camera.id
            item.state = camera.disconnected == true ? .off : .on
        }
    }

    private func buildMenu() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String) -> NSMenu {
            let item = NSMenuItem()
            main.addItem(item)
            let menu = NSMenu(title: title)
            item.submenu = menu
            return menu
        }

        let app = submenu("Upinel RTSP Lite")
        app.addItem(withTitle: "Hide Upinel RTSP Lite", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        app.addItem(withTitle: "Quit Upinel RTSP Lite", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")

        let cameras = submenu("Cameras")
        cameras.addItem(withTitle: "Add Camera…", action: #selector(addCamera), keyEquivalent: "n")
        cameras.addItem(withTitle: "Reconnect All", action: #selector(reconnectAll), keyEquivalent: "r")
        cameras.delegate = self  // the camera list below these items is filled in menuNeedsUpdate

        // Needed so ⌘V etc. work in the add/edit dialog.
        let edit = submenu("Edit")
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")

        let win = submenu("Window")
        win.addItem(withTitle: "Float on Top", action: #selector(toggleFloat), keyEquivalent: "t")
        win.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        let full = win.addItem(withTitle: "Enter Full Screen", action: #selector(NSWindow.toggleFullScreen(_:)), keyEquivalent: "f")
        full.keyEquivalentModifierMask = [.command, .control]
        NSApp.windowsMenu = win
        return main
    }
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
