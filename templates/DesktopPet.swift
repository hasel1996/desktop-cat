// DesktopPet — 宠物桌宠（帧序列版）
// 图生视频抽帧的连贯动画：转头=正放，回正=倒放，均经 center 中转
// 编译: swiftc -O DesktopPet.swift -o DesktopPet && ./DesktopPet
// 已验证: macOS 26 (2026-08)，无需签名/权限（⌘拖动的全局监听除外，有菜单兜底）
import AppKit

enum Config {
    static let catSize: CGFloat = 420
    static let idleToSleepSeconds: TimeInterval = 30
    static let gazeDeadZone: CGFloat = 120
    static let frameDir = NSString(string: "~/DesktopPet/frames").expandingTildeInPath
    static let playFPS: Double = 34          // 追踪时播放帧率（33帧≈1s内完成）
    static let sleepFPS: Double = 14         // 入睡/苏醒播放帧率
}

enum Anim: String, CaseIterable {
    case turnLeft = "turn_left"
    case turnRight = "turn_right"
    case lookUp = "look_up"
    case lookDown = "look_down"
    case fallAsleep = "fall_asleep"
}

// 姿态 = center | 某个动画的末端 | 睡眠
enum Pose: Equatable {
    case center
    case at(Anim)     // 停在该动画末帧
    case asleep
}

final class CatController: NSObject {
    private var window: NSWindow!
    private var imageView: NSImageView!
    private var frames: [Anim: [NSImage]] = [:]
    private var statusItem: NSStatusItem?

    // 播放状态
    private var pose: Pose = .center
    private var playing = false
    private var playAnim: Anim?
    private var playIndex = 0
    private var playForward = true
    private var playTimer: Timer?
    private var pendingTarget: Pose?

    private var lastMouseMove = Date()
    private var lastMousePos = NSEvent.mouseLocation
    private var pollTimer: Timer?

    func start() {
        loadFrames()
        makeWindow()
        makeStatusItem()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 0.12, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(pollTimer!, forMode: .common)
        // 按住 ⌘ → 宠物可拖动；松开 → 恢复鼠标穿透并记住位置
        NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.updateDragMode(e.modifierFlags)
        }
        NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] e in
            self?.updateDragMode(e.modifierFlags); return e
        }
    }

    private func updateDragMode(_ flags: NSEvent.ModifierFlags) {
        let dragging = flags.contains(.command)
        if window.ignoresMouseEvents == dragging {
            window.ignoresMouseEvents = !dragging
            if !dragging {
                UserDefaults.standard.set(NSStringFromPoint(window.frame.origin), forKey: "catOrigin")
            }
        }
    }

    private func loadFrames() {
        let fm = FileManager.default
        for anim in Anim.allCases {
            let dir = "\(Config.frameDir)/\(anim.rawValue)"
            guard let files = try? fm.contentsOfDirectory(atPath: dir) else {
                fputs("missing frames dir: \(dir)\n", stderr); exit(1)
            }
            let sorted = files.filter { $0.hasSuffix(".png") }.sorted()
            var imgs: [NSImage] = []
            for f in sorted {
                if let img = NSImage(contentsOfFile: "\(dir)/\(f)") { imgs.append(img) }
            }
            guard !imgs.isEmpty else { fputs("no frames in \(dir)\n", stderr); exit(1) }
            frames[anim] = imgs
        }
    }

    private func makeWindow() {
        guard let screen = NSScreen.main else { exit(2) }
        let s = Config.catSize
        // 位置：优先恢复上次保存；默认屏幕底部居中
        let v = screen.visibleFrame
        let saved = UserDefaults.standard.string(forKey: "catOrigin")
        let origin: NSPoint
        if let saved, let rect = NSPointFromString(saved) as NSPoint? , rect != .zero {
            origin = rect
        } else {
            origin = NSPoint(x: v.midX - s / 2, y: v.minY)
        }
        window = NSWindow(contentRect: NSRect(origin: origin, size: NSSize(width: s, height: s)),
                          styleMask: .borderless, backing: .buffered, defer: false)
        window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopWindow)) + 1)
        window.isOpaque = false
        window.backgroundColor = .clear
        window.hasShadow = false
        window.ignoresMouseEvents = true
        window.isMovableByWindowBackground = true
        window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]

        imageView = NSImageView(frame: NSRect(x: 0, y: 0, width: s, height: s))
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.autoresizingMask = [.width, .height]
        imageView.image = frames[.turnLeft]!.first  // 所有动画首帧都是 center
        window.contentView = imageView
        window.orderFront(nil)
    }

    private func makeStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem?.button?.title = "🐾"
        let menu = NSMenu()
        let sizeMenu = NSMenu()
        for (label, size) in [("小 (220)", 220.0), ("中 (300)", 300.0), ("大 (420)", 420.0)] {
            let item = NSMenuItem(title: label, action: #selector(changeSize(_:)), keyEquivalent: "")
            item.representedObject = size
            item.target = self
            sizeMenu.addItem(item)
        }
        let sizeItem = NSMenuItem(title: "尺寸", action: nil, keyEquivalent: "")
        menu.addItem(sizeItem)
        menu.setSubmenu(sizeMenu, for: sizeItem)
        let posItem = NSMenuItem(title: "回到底部居中", action: #selector(resetPosition), keyEquivalent: "p")
        posItem.target = self
        menu.addItem(posItem)
        let dragItem = NSMenuItem(title: "拖动模式（点击后可拖，⌘同效）", action: #selector(toggleDrag(_:)), keyEquivalent: "d")
        dragItem.target = self
        menu.addItem(dragItem)
        menu.addItem(.separator())
        let quitItem = NSMenuItem(title: "退出", action: #selector(quit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
        statusItem?.menu = menu
    }

    @objc private func changeSize(_ sender: NSMenuItem) {
        guard let size = sender.representedObject as? Double else { return }
        var frame = window.frame
        frame.size = NSSize(width: size, height: size)
        window.setFrame(frame, display: true)
    }

    @objc private func resetPosition() {
        guard let screen = NSScreen.main else { return }
        let v = screen.visibleFrame
        let s = window.frame.size
        window.setFrameOrigin(NSPoint(x: v.midX - s.width / 2, y: v.minY))
        UserDefaults.standard.set(NSStringFromPoint(window.frame.origin), forKey: "catOrigin")
    }

    @objc private func toggleDrag(_ sender: NSMenuItem) {
        let nowDraggable = window.ignoresMouseEvents   // 当前穿透 → 切为可拖
        window.ignoresMouseEvents = !nowDraggable
        sender.state = nowDraggable ? .on : .off
        if !nowDraggable {
            // 退出拖动模式时保存位置
            UserDefaults.standard.set(NSStringFromPoint(window.frame.origin), forKey: "catOrigin")
        }
    }

    @objc private func quit() { NSApp.terminate(nil) }

    // MARK: 行为决策
    private func tick() {
        let mouse = NSEvent.mouseLocation
        if hypot(mouse.x - lastMousePos.x, mouse.y - lastMousePos.y) > 2 {
            lastMousePos = mouse
            lastMouseMove = Date()
        }
        let idle = Date().timeIntervalSince(lastMouseMove)
        let target: Pose = idle >= Config.idleToSleepSeconds ? .asleep : gazeTarget(mouse)
        request(target)
    }

    private func gazeTarget(_ mouse: NSPoint) -> Pose {
        let f = window.frame
        let dx = mouse.x - f.midX
        let dy = mouse.y - f.midY
        if hypot(dx, dy) < Config.gazeDeadZone { return .center }
        if abs(dx) >= abs(dy) {
            return .at(dx < 0 ? .turnLeft : .turnRight)
        } else {
            return .at(dy > 0 ? .lookUp : .lookDown)
        }
    }

    // MARK: 播放引擎（可中断：目标变化时就地反转，不等播完）
    private func request(_ target: Pose) {
        pendingTarget = target
        if playing {
            // 正在播放某段动画：若新目标要求走反方向，就地反转
            guard let anim = playAnim else { return }
            let wantForward = desiredDirection(for: anim, target: target)
            if let want = wantForward, want != playForward {
                playForward = want   // 从当前帧直接反向，无跳变
            }
            return
        }
        advanceTowardTarget()
    }

    /// 对当前正在播的动画，目标姿态要求的播放方向；nil = 保持现状播完再说
    private func desiredDirection(for anim: Anim, target: Pose) -> Bool? {
        switch target {
        case .at(let a) where a == anim: return true    // 目标就是本动画末端 → 正放
        case .asleep where anim == .fallAsleep: return true
        default: return false                            // 其他目标 → 先倒回 center
        }
    }

    private func advanceTowardTarget() {
        guard let target = pendingTarget, target != pose else { pendingTarget = nil; return }
        switch (pose, target) {
        case (.center, .at(let a)):
            play(a, forward: true) { self.pose = .at(a) }
        case (.center, .asleep):
            play(.fallAsleep, forward: true, fps: Config.sleepFPS) { self.pose = .asleep }
        case (.at(let a), _):
            play(a, forward: false) { self.pose = .center }
        case (.asleep, _):
            play(.fallAsleep, forward: false, fps: Config.sleepFPS) { self.pose = .center }
        default:
            pendingTarget = nil
        }
    }

    private func play(_ anim: Anim, forward: Bool, fps: Double = Config.playFPS,
                      completion: @escaping () -> Void) {
        guard let seq = frames[anim] else { return }
        playing = true
        playAnim = anim
        playForward = forward
        playIndex = forward ? 0 : seq.count - 1
        playTimer?.invalidate()
        playTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / fps, repeats: true) { [weak self] t in
            guard let self, let seq = self.frames[anim] else { t.invalidate(); return }
            self.imageView.image = seq[self.playIndex]
            let next = self.playIndex + (self.playForward ? 1 : -1)
            if next < 0 || next >= seq.count {
                t.invalidate()
                self.playing = false
                // 完成姿态由实际结束端决定（可能被中途反转过）
                if self.playForward {
                    switch anim {
                    case .fallAsleep: self.pose = .asleep
                    default: self.pose = .at(anim)
                    }
                } else {
                    self.pose = .center
                }
                _ = completion
                self.advanceTowardTarget()
            } else {
                self.playIndex = next
            }
        }
        RunLoop.main.add(playTimer!, forMode: .common)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = CatController()
controller.start()
app.run()
