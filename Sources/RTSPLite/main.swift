import AppKit
import CFFmpeg

final class AppDelegate: NSObject, NSApplicationDelegate, CameraViewDelegate, NSMenuItemValidation {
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
        for camera in settings.cameras { addTile(camera) }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if settings.cameras.isEmpty { addCamera() }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    // MARK: Cameras

    private func addTile(_ camera: Camera) {
        let tile = CameraView(camera: camera)
        tile.delegate = self
        grid.addSubview(tile)
        grid.needsLayout = true
        tile.start()
    }

    @objc private func addCamera() {
        guard let camera = promptCamera(title: "Add Camera", editing: nil) else { return }
        settings.cameras.append(camera)
        settings.save()
        addTile(camera)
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
        view.stop()
        view.removeFromSuperview()
        settings.cameras.removeAll { $0.id == view.camera.id }
        settings.save()
        grid.needsLayout = true
    }

    private func promptCamera(title: String, editing: Camera?) -> Camera? {
        let nameField = NSTextField(string: editing?.name ?? "")
        nameField.placeholderString = "Name (e.g. Front door)"
        let urlField = NSTextField(string: editing?.url ?? "")
        urlField.placeholderString = "rtsp:// or rtsps:// address"
        let audioBox = NSButton(checkboxWithTitle: "Play audio", target: nil, action: nil)
        audioBox.state = editing?.audio == true ? .on : .off
        let stack = NSStackView(views: [nameField, urlField, audioBox])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.frame = NSRect(x: 0, y: 0, width: 380, height: 80)
        nameField.widthAnchor.constraint(equalToConstant: 380).isActive = true
        urlField.widthAnchor.constraint(equalToConstant: 380).isActive = true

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
        camera.audio = audioBox.state == .on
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
