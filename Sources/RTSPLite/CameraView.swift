import AppKit
import AVFoundation

protocol CameraViewDelegate: AnyObject {
    func cameraViewToggleZoom(_ view: CameraView)
    func cameraViewEdit(_ view: CameraView)
    func cameraViewToggleAudio(_ view: CameraView)
    func cameraViewDisconnect(_ view: CameraView)
    func cameraViewRemove(_ view: CameraView)
}

/// One tile: a hardware-decoded video layer plus a label with the camera name and,
/// while not playing, its connection status.
final class CameraView: NSView {
    var camera: Camera
    weak var delegate: CameraViewDelegate?

    private let display = AVSampleBufferDisplayLayer()
    private let status = NSTextField(labelWithString: "")
    private var stream: RTSPStream?
    private var generation = 0

    init(camera: Camera) {
        self.camera = camera
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        display.videoGravity = .resizeAspect
        layer?.addSublayer(display)

        status.textColor = .white
        status.font = .systemFont(ofSize: 11, weight: .medium)
        status.drawsBackground = true
        status.backgroundColor = NSColor.black.withAlphaComponent(0.5)
        status.lineBreakMode = .byTruncatingTail
        status.translatesAutoresizingMaskIntoConstraints = false
        addSubview(status)
        NSLayoutConstraint.activate([
            status.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            status.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -6),
            status.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -8),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func start() {
        stop()
        generation += 1
        let generation = generation
        let stream = RTSPStream(urls: [camera.url] + (camera.backups ?? []), audio: camera.audio ?? false,
                                preferUDP: camera.tcpOnly != true, renderer: display.sampleBufferRenderer) { [weak self] state in
            DispatchQueue.main.async {
                guard let self, self.generation == generation else { return }
                self.show(state)
            }
        }
        self.stream = stream
        stream.start()
    }

    func stop() {
        stream?.stop()
        stream = nil
    }

    private func show(_ state: RTSPStream.State) {
        switch state {
        case .connecting:
            status.stringValue = "\(camera.name) — connecting…"
        case .playing(let source):
            // With backup addresses configured, say which one is on screen.
            if camera.backups?.isEmpty ?? true {
                status.stringValue = camera.name
            } else if source == 0 {
                status.stringValue = "\(camera.name) — primary"
            } else {
                status.stringValue = "\(camera.name) — backup \(source)"
            }
        case .failed(let reason):
            status.stringValue = "\(camera.name) — \(reason), retrying…"
        }
    }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        display.frame = bounds
        CATransaction.commit()
    }

    override func mouseDown(with event: NSEvent) {
        if event.clickCount == 2 {
            delegate?.cameraViewToggleZoom(self)
        } else {
            super.mouseDown(with: event)
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu(title: camera.name)
        menu.addItem(withTitle: "Edit “\(camera.name)”…", action: #selector(edit), keyEquivalent: "").target = self
        let audio = menu.addItem(withTitle: "Play Audio", action: #selector(toggleAudio), keyEquivalent: "")
        audio.target = self
        audio.state = camera.audio == true ? .on : .off
        menu.addItem(withTitle: "Reconnect", action: #selector(reconnect), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Disconnect", action: #selector(disconnect), keyEquivalent: "").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Remove", action: #selector(remove), keyEquivalent: "").target = self
        return menu
    }

    @objc private func edit() { delegate?.cameraViewEdit(self) }
    @objc private func toggleAudio() { delegate?.cameraViewToggleAudio(self) }
    @objc private func reconnect() { start() }
    @objc private func disconnect() { delegate?.cameraViewDisconnect(self) }
    @objc private func remove() { delegate?.cameraViewRemove(self) }
}

/// Lays camera tiles out in an even grid; a zoomed tile takes the whole window.
final class GridView: NSView {
    weak var zoomed: CameraView? { didSet { needsLayout = true } }
    private let hint = NSTextField(labelWithString: "")
    var hintText = "" { didSet { hint.stringValue = hintText } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.backgroundColor = NSColor.black.cgColor
        hint.textColor = .secondaryLabelColor
        hint.translatesAutoresizingMaskIntoConstraints = false
        addSubview(hint)
        NSLayoutConstraint.activate([
            hint.centerXAnchor.constraint(equalTo: centerXAnchor),
            hint.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    var tiles: [CameraView] { subviews.compactMap { $0 as? CameraView } }

    override func layout() {
        super.layout()
        let tiles = tiles
        hint.isHidden = !tiles.isEmpty
        if let zoomed, tiles.contains(zoomed) {
            for tile in tiles { tile.isHidden = tile !== zoomed }
            zoomed.frame = bounds
            return
        }
        guard !tiles.isEmpty else { return }
        let cols = Int(ceil(sqrt(Double(tiles.count))))
        let rows = Int(ceil(Double(tiles.count) / Double(cols)))
        let w = bounds.width / CGFloat(cols)
        let h = bounds.height / CGFloat(rows)
        for (i, tile) in tiles.enumerated() {
            tile.isHidden = false
            tile.frame = NSRect(
                x: CGFloat(i % cols) * w, y: bounds.height - CGFloat(i / cols + 1) * h,
                width: w, height: h
            ).integral
        }
    }
}
