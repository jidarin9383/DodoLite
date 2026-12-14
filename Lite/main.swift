import SwiftUI
import Carbon
import CoreImage
import ServiceManagement

func selection(_ first: CGPoint, _ last: CGPoint, in size: CGSize) -> CGRect {
    let bounds = CGRect(origin: .zero, size: size)
    let rect = CGRect(x: first.x, y: first.y, width: last.x-first.x, height: last.y-first.y)
        .standardized.intersection(bounds)
    guard !rect.isEmpty else { return .zero }
    return CGRect(x: rect.minX/size.width, y: rect.minY/size.height,
                  width: rect.width/size.width, height: rect.height/size.height)
}

enum Effect: String {
    case mosaic = "马赛克"
    case blur = "模糊"
}

struct Mark {
    let rect: CGRect
    let effect: Effect
}

let renderer = CIContext(options: [.cacheIntermediates: false])

func masked(_ image: CGImage, _ marks: [Mark]) -> CGImage? {
    if marks.isEmpty { return image }
    let width = image.width, height = image.height
    let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpaceCreateDeviceRGB()
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
        bytesPerRow: 0, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue),
        let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    let scale = CGAffineTransform(scaleX: CGFloat(width), y: CGFloat(height))
    let mosaics = marks.filter { $0.effect == .mosaic }.map { $0.rect.applying(scale).integral }
    context.saveGState()
    context.translateBy(x: 0, y: CGFloat(height))
    context.scaleBy(x: 1, y: -1)
    context.setShouldAntialias(false)
    for rect in mosaics {
        var offsets: [Int] = []
        func sample(_ column: Int, _ row: Int) {
            guard (0..<width).contains(column), (0..<height).contains(row),
                  !mosaics.contains(where: { $0.contains(CGPoint(x: column, y: row)) }) else { return }
            offsets.append(row * context.bytesPerRow + column * 4)
        }
        for column in stride(from: Int(rect.minX), to: Int(rect.maxX), by: 5) {
            sample(column, Int(rect.minY)-3)
            sample(column, Int(rect.maxY)+2)
        }
        for row in stride(from: Int(rect.minY), to: Int(rect.maxY), by: 5) {
            sample(Int(rect.minX)-3, row)
            sample(Int(rect.maxX)+2, row)
        }
        let base = (0..<3).map { channel -> CGFloat in
            let values = offsets.map { pixels[$0 + channel] }.sorted()
            return values.isEmpty ? 0.86 : CGFloat(values[values.count/2]) / 255 * 0.8 + 0.115
        }
        context.saveGState()
        context.clip(to: rect)
        for row in stride(from: Int(rect.minY), to: Int(rect.maxY), by: 10) {
            for column in stride(from: Int(rect.minX), to: Int(rect.maxX), by: 10) {
                let shade = CGFloat((column/10 * 17 + row/10 * 31 + column/10 * (row/10)) % 11 - 5) * 0.012
                context.setFillColor(red: base[0]+shade, green: base[1]+shade, blue: base[2]+shade, alpha: 1)
                context.fill(CGRect(x: column, y: row, width: 10, height: 10))
            }
        }
        context.restoreGState()
    }
    context.restoreGState()
    let blurs = marks.filter { $0.effect == .blur }
    guard let source = context.makeImage() else { return nil }
    if blurs.isEmpty { return source }
    let blurred = CIImage(cgImage: source).clampedToExtent().applyingGaussianBlur(sigma: 18)
    for mark in blurs {
        var rect = mark.rect.applying(scale).integral
        rect.origin.y = CGFloat(height) - rect.maxY
        guard let patch = renderer.createCGImage(blurred, from: rect, format: .RGBA8, colorSpace: space) else { return nil }
        context.draw(patch, in: rect)
    }
    return context.makeImage()
}

func copyPNG(_ data: Data, to board: NSPasteboard = .general) -> Bool {
    board.clearContents()
    return board.setData(data, forType: .png)
}

struct Editor: View {
    let original: CGImage
    let close: () -> Void
    @AppStorage("effect") private var effect = Effect.mosaic
    @State private var regions: [Mark] = []
    @State private var preview: CGImage?
    @GestureState private var pending = CGRect.zero

    func update(_ next: [Mark]) {
        guard let output = masked(original, next) else { NSSound.beep(); return }
        preview = output
        regions = next
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack {
                Picker("效果", selection: $effect) {
                    Text("马赛克").tag(Effect.mosaic)
                    Text("模糊").tag(Effect.blur)
                }.labelsHidden().pickerStyle(.segmented).frame(width: 165)
                    .help("拖动框选。敏感信息建议使用马赛克。")
                Spacer()
                Button("撤销") { update(Array(regions.dropLast())) }
                    .disabled(regions.isEmpty).keyboardShortcut("z")
                Button("复制并关闭") {
                    guard let data = NSBitmapImageRep(cgImage: preview ?? original)
                        .representation(using: .png, properties: [:]), copyPNG(data)
                    else { NSSound.beep(); return }
                    close()
                }.keyboardShortcut("c").buttonStyle(.borderedProminent)
            }
            Image(decorative: preview ?? original, scale: 1)
                .resizable().scaledToFit()
                .overlay {
                    GeometryReader { proxy in
                        let size = proxy.size
                        ZStack(alignment: .topLeading) {
                            Color.clear
                            Rectangle().fill(.regularMaterial).border(.white)
                                .frame(width: pending.width*size.width, height: pending.height*size.height)
                                .offset(x: pending.minX*size.width, y: pending.minY*size.height)
                        }.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 1)
                            .updating($pending) { drag, state, _ in
                                state = selection(drag.startLocation, drag.location, in: size)
                            }.onEnded { drag in
                                let rect = selection(drag.startLocation, drag.location, in: size)
                                if !rect.isEmpty { update(regions + [Mark(rect: rect, effect: effect)]) }
                            })
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding().frame(minWidth: 480, minHeight: 260)
    }
}

struct Thumbnail: View {
    let image: NSImage
    let copy: () -> Void
    let edit: () -> Void
    let close: () -> Void
    var body: some View {
        VStack(spacing: 9) {
            Button(action: copy) {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(width: 232, height: 132).contentShape(Rectangle())
            }.buttonStyle(.plain).help("点击图片复制")
            HStack {
                Button(action: copy) { Label("复制", systemImage: "doc.on.doc") }
                    .buttonStyle(.borderedProminent)
                Button(action: edit) { Label("编辑", systemImage: "pencil") }
                Spacer()
                Button(action: close) { Image(systemName: "xmark.circle.fill") }
                    .buttonStyle(.plain).help("关闭")
            }
        }.padding(12).background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16))
    }
}

struct Shortcut: Codable, Equatable {
    let code: UInt32
    let modifiers: UInt32
    let label: String
    static let standard = Shortcut(code: UInt32(kVK_ANSI_4), modifiers: UInt32(optionKey | shiftKey), label: "⌥⇧4")

    static func from(_ event: NSEvent) -> Shortcut? {
        let flags = event.modifierFlags
        guard !flags.intersection([.control, .option, .command]).isEmpty,
              let key = event.characters(byApplyingModifiers: [])?.uppercased(),
              key.count == 1, "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".contains(key) else { return nil }
        var mask = 0
        var label = ""
        let options: [(NSEvent.ModifierFlags, Int, String)] = [
            (.control, controlKey, "⌃"), (.option, optionKey, "⌥"),
            (.shift, shiftKey, "⇧"), (.command, cmdKey, "⌘")
        ]
        for (flag, bit, symbol) in options where flags.contains(flag) {
            mask |= bit
            label += symbol
        }
        return Shortcut(code: UInt32(event.keyCode), modifiers: UInt32(mask), label: label + key)
    }
}

struct Preferences: View {
    @State var shortcut: Shortcut
    @State var unavailable: Bool
    let apply: (Shortcut) -> Bool
    @State private var monitor: Any?
    @State private var message = ""
    @State private var login = SMAppService.mainApp.status
    @State private var loginError = ""
    @State private var allowed = CGPreflightScreenCaptureAccess()
    @AppStorage("previewLeft") private var left = false

    func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    func save(_ next: Shortcut) {
        stop()
        guard apply(next) else {
            message = "组合键已被占用或不可用，请换一个。"
            return
        }
        shortcut = next
        unavailable = false
        message = ""
    }

    func record() {
        message = ""
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == kVK_Escape { stop(); return nil }
            guard let next = Shortcut.from(event) else {
                message = "请按住 ⌘、⌥ 或 ⌃，再按字母或数字。"
                return nil
            }
            save(next)
            return nil
        }
    }

    var body: some View {
        Form {
            Section("区域截图") {
                LabeledContent("全局快捷键") {
                    Button(monitor == nil ? shortcut.label : "按下组合键…") {
                        if monitor == nil { record() } else { stop() }
                    }.monospaced().controlSize(.large)
                    Button("恢复默认") { save(.standard) }
                }
                if !message.isEmpty || unavailable {
                    Text(message.isEmpty ? "快捷键不可用，请重新录入。" : message).foregroundStyle(.orange)
                }
                Text("点击快捷键重新录入，按 Esc 取消。可用 ⌘、⌥ 或 ⌃ 搭配字母或数字，也可加 ⇧。")
                    .font(.caption).foregroundStyle(.secondary)
                Picker("预览小窗位置", selection: $left) {
                    Text("左下角").tag(true)
                    Text("右下角").tag(false)
                }.pickerStyle(.segmented).fixedSize()
            }
            Section("系统") {
                Toggle("登录时启动 DodoLite", isOn: Binding(get: { login == .enabled }, set: { enabled in
                    loginError = ""
                    do {
                        if enabled { try SMAppService.mainApp.register() }
                        else { try SMAppService.mainApp.unregister() }
                    } catch { loginError = error.localizedDescription }
                    login = SMAppService.mainApp.status
                })).toggleStyle(.switch)
                if login == .requiresApproval || !loginError.isEmpty {
                    Button("在系统设置中检查登录项") { SMAppService.openSystemSettingsLoginItems() }
                    if !loginError.isEmpty { Text(loginError).font(.caption) }
                }
                LabeledContent("屏幕录制权限") {
                    if allowed { Text("已允许").foregroundStyle(.green) }
                    else {
                        Button("前往授权") {
                            if !CGRequestScreenCaptureAccess(),
                               let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                                NSWorkspace.shared.open(url)
                            }
                            allowed = CGPreflightScreenCaptureAccess()
                        }
                    }
                }
            }
        }.formStyle(.grouped).frame(width: 465, height: 385)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            login = SMAppService.mainApp.status
            allowed = CGPreflightScreenCaptureAccess()
            if login == .enabled { loginError = "" }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stop() }
        .onDisappear { stop() }
    }
}

final class Controller: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    var panel: NSPanel?
    var preferences: NSWindow?
    var shortcut = Shortcut.standard
    let captureItem = NSMenuItem(title: "区域截图（快捷键不可用）", action: #selector(capture), keyEquivalent: "")
    var registration: UInt32 = 0
    var capturing = false
    var hotkey: EventHotKeyRef?

    func applicationDidFinishLaunching(_ notification: Notification) {
        status.button?.image = NSImage(systemSymbolName: "viewfinder", accessibilityDescription: "截图")
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            DispatchQueue.main.async { controller.capture() }
            return noErr
        }, 1, &spec, nil, nil)
        if let data = UserDefaults.standard.data(forKey: "shortcut"),
           let saved = try? JSONDecoder().decode(Shortcut.self, from: data) { shortcut = saved }
        _ = register(shortcut)
        let menu = NSMenu()
        captureItem.target = self
        menu.addItem(captureItem)
        menu.addItem(withTitle: "设置…", action: #selector(settings), keyEquivalent: ",").target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "退出 DodoLite", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        status.menu = menu
    }

    func register(_ next: Shortcut) -> Bool {
        if hotkey != nil && next == shortcut { return true }
        var candidate: EventHotKeyRef?
        registration &+= 1
        guard RegisterEventHotKey(next.code, next.modifiers,
            EventHotKeyID(signature: 0x444F444F, id: registration), GetApplicationEventTarget(), 0, &candidate) == noErr,
              let candidate else { return false }
        if let hotkey { UnregisterEventHotKey(hotkey) }
        hotkey = candidate
        shortcut = next
        captureItem.title = "区域截图    " + next.label
        UserDefaults.standard.set(try? JSONEncoder().encode(next), forKey: "shortcut")
        return true
    }

    @objc func settings() {
        NSApp.activate(ignoringOtherApps: true)
        if let preferences { preferences.makeKeyAndOrderFront(nil); return }
        let view = Preferences(shortcut: shortcut, unavailable: hotkey == nil, apply: register)
        let window = NSWindow(contentViewController: NSHostingController(rootView: view))
        window.styleMask = [.titled, .closable]
        window.title = "DodoLite 设置"
        window.isReleasedWhenClosed = false
        window.delegate = self
        preferences = window
        window.center()
        window.makeKeyAndOrderFront(nil)
    }

    @objc func capture() {
        guard !capturing else { return }
        capturing = true
        panel?.orderOut(nil)
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".png")
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        task.arguments = ["-i", "-x", "-t", "png", file.path]
        task.terminationHandler = { _ in
            let data = try? Data(contentsOf: file)
            if data != nil { try? FileManager.default.removeItem(at: file) }
            DispatchQueue.main.async {
                self.capturing = false
                guard let data, let image = NSImage(data: data) else {
                    self.panel?.orderFrontRegardless()
                    if !CGPreflightScreenCaptureAccess() {
                        let alert = NSAlert()
                        alert.messageText = "请在系统设置的隐私与安全性中允许 DodoLite 录制屏幕，然后重新打开应用。"
                        alert.runModal()
                    }
                    return
                }
                self.show(Screenshot(pngData: data, imageSize: image.size, captureType: .area))
            }
        }
        do { try task.run() } catch {
            capturing = false
            panel?.orderFrontRegardless()
            NSSound.beep()
        }
    }

    func show(_ shot: Screenshot) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let frame = screen.visibleFrame
        let originX = UserDefaults.standard.bool(forKey: "previewLeft") ? frame.minX+20 : frame.maxX-276
        let window = NSPanel(contentRect: NSRect(x: originX, y: frame.minY+20, width: 256, height: 196),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hidesOnDeactivate = false
        let close = { [weak self] in self?.panel?.orderOut(nil); self?.panel = nil }
        window.contentView = NSHostingView(rootView: Thumbnail(image: shot.image, copy: {
            if copyPNG(shot.pngData) { close() } else { NSSound.beep() }
        }, edit: { [weak self] in
            guard let image = NSBitmapImageRep(data: shot.pngData)?.cgImage else { NSSound.beep(); return }
            close()
            self?.edit(image, screen: screen)
        }, close: close))
        panel = window
        window.orderFrontRegardless()
    }

    var editors: [NSWindow] = []
    func edit(_ image: CGImage, screen: NSScreen) {
        let frame = screen.visibleFrame
        let window = NSWindow(contentRect: frame.insetBy(dx: frame.width*0.12, dy: frame.height*0.13),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "DodoLite · 拖动框选打码"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: Editor(original: image) { [weak window] in window?.close() })
        editors.append(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        if preferences === notification.object as? NSWindow { preferences = nil }
        editors.removeAll { $0 === notification.object as? NSWindow }
    }
}

let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.run()
