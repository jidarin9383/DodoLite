import SwiftUI
import Carbon
import CoreImage
import ServiceManagement
import UniformTypeIdentifiers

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

enum Tool: String {
    case mosaic = "马赛克"
    case blur = "模糊"
    case box = "框选"
    case pen = "画笔"
}

struct InkColor: Equatable {
    let name: String
    let red, green, blue: CGFloat
    var color: Color { Color(red: red, green: green, blue: blue) }
    var cg: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: 1) }
}

let inkColors = [
    InkColor(name: "red", red: 0.94, green: 0.27, blue: 0.27),
    InkColor(name: "orange", red: 0.98, green: 0.55, blue: 0.18),
    InkColor(name: "yellow", red: 0.98, green: 0.80, blue: 0.18),
    InkColor(name: "green", red: 0.20, green: 0.72, blue: 0.40),
    InkColor(name: "blue", red: 0.24, green: 0.50, blue: 0.96),
    InkColor(name: "white", red: 1, green: 1, blue: 1)
]

func inkColor(_ name: String) -> InkColor {
    inkColors.first { $0.name == name } ?? inkColors[0]
}

func inkLineWidth(_ span: CGFloat) -> CGFloat { max(2, span * 0.0045) }

struct BoxMark {
    let rect: CGRect
    let color: InkColor
}

struct PenMark {
    let points: [CGPoint]
    let color: InkColor
}

enum Action {
    case mask(Mark)
    case box(BoxMark)
    case pen(PenMark)
}

func bitmap(_ image: CGImage) -> CGContext? {
    let space = image.colorSpace?.model == .rgb ? image.colorSpace! : CGColorSpaceCreateDeviceRGB()
    return CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8,
        bytesPerRow: 0, space: space,
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue)
}

func imageRect(_ rect: CGRect, width: Int, height: Int) -> CGRect {
    let pixel = CGSize(width: width, height: height)
    let top = CGRect(x: rect.minX * pixel.width, y: rect.minY * pixel.height,
                     width: rect.width * pixel.width, height: rect.height * pixel.height)
    return CGRect(x: top.minX, y: pixel.height - top.maxY, width: top.width, height: top.height)
}

func imagePoint(_ point: CGPoint, width: Int, height: Int) -> CGPoint {
    CGPoint(x: point.x * CGFloat(width), y: (1 - point.y) * CGFloat(height))
}

func burned(_ image: CGImage, _ action: Action) -> CGImage? {
    guard let context = bitmap(image) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    context.setLineCap(.round)
    context.setLineJoin(.round)
    let line = inkLineWidth(CGFloat(image.width))
    switch action {
    case .box(let mark):
        context.setStrokeColor(mark.color.cg)
        context.setLineWidth(line)
        var rect = imageRect(mark.rect, width: image.width, height: image.height)
        if rect.width > line, rect.height > line { rect = rect.insetBy(dx: line / 2, dy: line / 2) }
        context.stroke(rect)
    case .pen(let mark):
        context.setFillColor(mark.color.cg)
        context.setStrokeColor(mark.color.cg)
        context.setLineWidth(line)
        guard let first = mark.points.first else { return image }
        if mark.points.count == 1 {
            let point = imagePoint(first, width: image.width, height: image.height)
            context.fillEllipse(in: CGRect(x: point.x - line / 2, y: point.y - line / 2, width: line, height: line))
        } else {
            context.beginPath()
            context.move(to: imagePoint(first, width: image.width, height: image.height))
            for point in mark.points.dropFirst() {
                context.addLine(to: imagePoint(point, width: image.width, height: image.height))
            }
            context.strokePath()
        }
    case .mask:
        return image
    }
    return context.makeImage()
}

func render(_ image: CGImage, _ actions: [Action]) -> CGImage? {
    var current = image
    var masks: [Mark] = []
    func flush() -> Bool {
        guard !masks.isEmpty else { return true }
        guard let next = masked(current, masks) else { return false }
        current = next
        masks = []
        return true
    }
    for action in actions {
        switch action {
        case .mask(let mark):
            masks.append(mark)
        case .box, .pen:
            guard flush(), let next = burned(current, action) else { return nil }
            current = next
        }
    }
    guard flush() else { return nil }
    return current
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
    let save: (Data) -> Void
    let close: () -> Void
    @AppStorage("tool") private var tool = Tool.mosaic
    @AppStorage("ink") private var inkName = "red"
    @State private var actions: [Action] = []
    @State private var preview: CGImage?
    @State private var draftRect = CGRect.zero
    @State private var draftPen: [CGPoint] = []

    private var currentPNG: Data? {
        NSBitmapImageRep(cgImage: preview ?? original).representation(using: .png, properties: [:])
    }

    var ink: InkColor { inkColor(inkName) }
    var hint: String {
        switch tool {
        case .mosaic: return "拖动框选打码。敏感信息用马赛克。"
        case .blur: return "拖动框选，给这块区域加模糊。"
        case .box: return "拖动画矩形框。"
        case .pen: return "按住拖动，用画笔涂写。"
        }
    }

    func commit(_ next: [Action]) {
        guard !next.isEmpty else { preview = nil; actions = []; return }
        guard let output = render(original, next) else { NSSound.beep(); return }
        preview = output
        actions = next
    }

    func unit(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: min(max(point.x / size.width, 0), 1), y: min(max(point.y / size.height, 0), 1))
    }

    func toolButton(_ item: Tool, _ symbol: String) -> some View {
        Button { tool = item } label: {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .frame(width: 32, height: 24)
                .foregroundStyle(tool == item ? Color.accentColor : Color.primary)
                .background(tool == item ? Color.accentColor.opacity(0.16) : Color.clear,
                            in: RoundedRectangle(cornerRadius: 6))
        }.buttonStyle(.plain).help(item.rawValue)
    }

    var body: some View {
        VStack(spacing: 14) {
            HStack(spacing: 10) {
                HStack(spacing: 2) {
                    toolButton(.mosaic, "square.grid.3x3.fill")
                    toolButton(.blur, "drop.halffull")
                    toolButton(.box, "rectangle")
                    toolButton(.pen, "pencil.tip")
                }
                Text(tool.rawValue).font(.callout.weight(.medium))
                Text(hint).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                Spacer(minLength: 8)
                if tool == .box || tool == .pen {
                    HStack(spacing: 5) {
                        ForEach(inkColors, id: \.name) { item in
                            Button { inkName = item.name } label: {
                                Circle().fill(item.color).frame(width: 14, height: 14)
                                    .overlay(Circle().stroke(.primary, lineWidth: item.name == ink.name ? 2 : 0.4))
                                    .padding(2)
                            }.buttonStyle(.plain).help(item.name)
                        }
                    }
                }
                Button("撤销") { commit(Array(actions.dropLast())) }
                    .disabled(actions.isEmpty).keyboardShortcut("z")
                Button("保存…") {
                    guard let data = currentPNG else {
                        let alert = NSAlert()
                        alert.alertStyle = .warning
                        alert.messageText = "无法生成 PNG 文件"
                        alert.runModal()
                        return
                    }
                    save(data)
                }.keyboardShortcut("s")
                Button("复制并关闭") {
                    guard let data = currentPNG, copyPNG(data) else { NSSound.beep(); return }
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
                            Canvas { context, canvasSize in
                                let line = inkLineWidth(canvasSize.width)
                                if tool == .pen, let first = draftPen.first {
                                    if draftPen.count == 1 {
                                        let point = CGPoint(x: first.x * canvasSize.width, y: first.y * canvasSize.height)
                                        let dot = CGRect(x: point.x - line / 2, y: point.y - line / 2, width: line, height: line)
                                        context.fill(Path(ellipseIn: dot), with: .color(ink.color))
                                    } else {
                                        var path = Path()
                                        path.move(to: CGPoint(x: first.x * canvasSize.width, y: first.y * canvasSize.height))
                                        for point in draftPen.dropFirst() {
                                            path.addLine(to: CGPoint(x: point.x * canvasSize.width, y: point.y * canvasSize.height))
                                        }
                                        context.stroke(path, with: .color(ink.color),
                                                       style: StrokeStyle(lineWidth: line, lineCap: .round, lineJoin: .round))
                                    }
                                } else if draftRect.width > 0, draftRect.height > 0 {
                                    var rect = CGRect(x: draftRect.minX * canvasSize.width,
                                                      y: draftRect.minY * canvasSize.height,
                                                      width: draftRect.width * canvasSize.width,
                                                      height: draftRect.height * canvasSize.height)
                                    if tool == .box {
                                        if rect.width > line, rect.height > line {
                                            rect = rect.insetBy(dx: line / 2, dy: line / 2)
                                        }
                                        context.stroke(Path(rect), with: .color(ink.color), lineWidth: line)
                                    } else {
                                        context.fill(Path(rect), with: .color(.white.opacity(0.28)))
                                        context.stroke(Path(rect), with: .color(.white), lineWidth: 1)
                                    }
                                }
                            }.frame(width: size.width, height: size.height).allowsHitTesting(false)
                        }.contentShape(Rectangle())
                        .gesture(DragGesture(minimumDistance: 0)
                            .onChanged { drag in
                                if tool == .pen {
                                    let point = unit(drag.location, in: size)
                                    if let last = draftPen.last {
                                        let dx = point.x - last.x, dy = point.y - last.y
                                        if dx * dx + dy * dy < 0.000003 { return }
                                    }
                                    draftPen.append(point)
                                } else {
                                    draftRect = selection(drag.startLocation, drag.location, in: size)
                                }
                            }.onEnded { drag in
                                switch tool {
                                case .mosaic, .blur:
                                    let rect = selection(drag.startLocation, drag.location, in: size)
                                    draftRect = .zero
                                    guard rect.width > 0.004 || rect.height > 0.004 else { return }
                                    let effect: Effect = tool == .blur ? .blur : .mosaic
                                    commit(actions + [.mask(Mark(rect: rect, effect: effect))])
                                case .box:
                                    let rect = selection(drag.startLocation, drag.location, in: size)
                                    draftRect = .zero
                                    guard rect.width > 0.004 || rect.height > 0.004 else { return }
                                    commit(actions + [.box(BoxMark(rect: rect, color: ink))])
                                case .pen:
                                    var points = draftPen
                                    let end = unit(drag.location, in: size)
                                    if points.last.map({ $0.x != end.x || $0.y != end.y }) ?? true { points.append(end) }
                                    draftPen = []
                                    guard !points.isEmpty else { return }
                                    commit(actions + [.pen(PenMark(points: points, color: ink))])
                                }
                            })
                        .onContinuousHover { phase in
                            if case .active = phase { NSCursor.crosshair.set() } else { NSCursor.arrow.set() }
                        }
                    }
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }.padding().frame(minWidth: 640, minHeight: 320)
    }
}

struct Thumbnail: View {
    static let panelWidth: CGFloat = 304

    let image: NSImage
    let copy: () -> Void
    let save: () -> Void
    let edit: () -> Void
    let close: () -> Void
    var body: some View {
        VStack(spacing: 9) {
            Button(action: copy) {
                Image(nsImage: image).resizable().scaledToFit()
                    .frame(width: Self.panelWidth - 24, height: 132).contentShape(Rectangle())
            }.buttonStyle(.plain).help("点击图片复制")
            HStack {
                Button(action: copy) { Label("复制", systemImage: "doc.on.doc") }
                    .buttonStyle(.borderedProminent)
                Button(action: edit) { Label("标记", systemImage: "pencil.tip") }
                    .help("打码、框选或画笔")
                Button(action: save) { Label("保存…", systemImage: "square.and.arrow.down") }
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
    private var saving = false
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
        guard !capturing, !saving else { return }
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

    private func savePNG(_ data: Data) -> Bool {
        guard !capturing, !saving else { return false }
        saving = true
        defer { saving = false }

        let dialog = NSSavePanel()
        dialog.title = "保存截图"
        dialog.allowedContentTypes = [.png]
        dialog.canCreateDirectories = true
        let filenameDate = Date.ISO8601FormatStyle(timeSeparator: .omitted, timeZone: .current)
            .year().month().day().time(includingFractionalSeconds: false)
        let timestamp = Date.now.formatted(filenameDate)
        dialog.nameFieldStringValue = "DodoLite-\(timestamp).png"

        NSApp.activate(ignoringOtherApps: true)
        guard dialog.runModal() == .OK, let url = dialog.url else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            let alert = NSAlert(error: error)
            alert.runModal()
            return false
        }
    }

    func show(_ shot: Screenshot) {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(NSEvent.mouseLocation) }) ?? NSScreen.main else { return }
        let frame = screen.visibleFrame
        let width = Thumbnail.panelWidth
        let originX = UserDefaults.standard.bool(forKey: "previewLeft") ? frame.minX+20 : frame.maxX-width-20
        let window = NSPanel(contentRect: NSRect(x: originX, y: frame.minY+20, width: width, height: 196),
                             styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        window.level = .floating
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hidesOnDeactivate = false
        let close = { [weak self] in self?.panel?.orderOut(nil); self?.panel = nil }
        window.contentView = NSHostingView(rootView: Thumbnail(image: shot.image, copy: {
            if copyPNG(shot.pngData) { close() } else { NSSound.beep() }
        }, save: { [weak self] in
            if self?.savePNG(shot.pngData) == true { close() }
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
        window.title = "DodoLite · 标记"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: Editor(original: image, save: { [weak self] data in
            _ = self?.savePNG(data)
        }, close: { [weak window] in window?.close() }))
        editors.append(window)
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }
    func windowWillClose(_ notification: Notification) {
        if preferences === notification.object as? NSWindow { preferences = nil }
        editors.removeAll { $0 === notification.object as? NSWindow }
    }
}

func sample(_ image: CGImage, x: Int, yFromTop: Int) -> (Int, Int, Int)? {
    guard (0..<image.width).contains(x), (0..<image.height).contains(yFromTop),
          let context = bitmap(image), let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
    context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    let offset = yFromTop * context.bytesPerRow + x * 4
    return (Int(pixels[offset]), Int(pixels[offset + 1]), Int(pixels[offset + 2]))
}

func isRed(_ pixel: (Int, Int, Int)?) -> Bool {
    guard let pixel else { return false }
    return pixel.0 > 180 && pixel.1 < 140 && pixel.2 < 140
}

func markupSelfTest() -> Bool {
    guard let context = CGContext(data: nil, width: 200, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 200, height: 100))
    guard let white = context.makeImage() else { return false }
    let box = BoxMark(rect: CGRect(x: 0.25, y: 0.2, width: 0.5, height: 0.4), color: inkColors[0])
    let pen = PenMark(points: [CGPoint(x: 0.1, y: 0.5), CGPoint(x: 0.9, y: 0.5)], color: inkColors[0])
    let mosaic = Mark(rect: CGRect(x: 0.05, y: 0.05, width: 0.15, height: 0.3), effect: .mosaic)
    guard let output = render(white, [.box(box), .pen(pen), .mask(mosaic)]),
          let maskedPixel = sample(output, x: 20, yFromTop: 20) else {
        fputs("markup self-test could not render\n", stderr)
        return false
    }
    let redEdge = (18...22).contains { isRed(sample(output, x: 100, yFromTop: $0)) }
    let redStroke = (47...53).contains { isRed(sample(output, x: 100, yFromTop: $0)) }
    let changed = maskedPixel != (255, 255, 255)
    if redEdge && redStroke && changed { return true }
    fputs("markup self-test edge=\(redEdge) stroke=\(redStroke) mask=\(maskedPixel)\n", stderr)
    return false
}

if CommandLine.arguments.contains("--self-test") { exit(markupSelfTest() ? 0 : 1) }

let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.run()
