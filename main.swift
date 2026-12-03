import Cocoa
import ServiceManagement
import AVFoundation
import UniformTypeIdentifiers

// ---------- On/off switches (saved between launches) ----------
enum Prefs {
    static func flag(_ k: String) -> Bool { UserDefaults.standard.object(forKey: k) as? Bool ?? true }
    static func set(_ k: String, _ v: Bool) { UserDefaults.standard.set(v, forKey: k) }
    static var master: Bool { flag("master") }      // everything on/off
    static var snow: Bool { flag("snow") }          // falling snow, pile and snowplow
    static var ornaments: Bool { flag("ornaments") }// hanging balloons / stars
    static var santa: Bool { flag("santa") }        // Santa water reminders
    static var hang: Bool { flag("hang") }          // Santa hanging on a rope, top-right
    static var hangAuto: Bool { flag("hangAuto") }  // ...swings by himself
    static var hangHover: Bool { flag("hangHover") }// ...swings when the mouse brushes past him
    static var hangSing: Bool { flag("hangSing") }
    static var saverOrn: Bool { flag("saverOrn") }  // ornaments on the screensaver  // ...sings Jingle Bells (sound)
}

// ---------- Screensaver pictures chosen by the user (copied into Application Support) ----------
enum SaverPics {
    static let dir: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("ChristmasDesktop/Screensaver", isDirectory: true)
    }()
    static var names: [String] {
        get { UserDefaults.standard.stringArray(forKey: "saverPics") ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: "saverPics") }
    }
    static var urls: [URL] {
        names.map { dir.appendingPathComponent($0) }.filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    static var isCustom: Bool { !urls.isEmpty }

    /// Lets the user pick one or more pictures; returns true if the selection changed.
    static func choose() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.title = "Choose screensaver picture(s)"
        panel.message = "Pick one picture, or several for a slideshow (changes every minute)."
        panel.prompt = "Use for Screensaver"
        panel.allowsMultipleSelection = true; panel.canChooseDirectories = false
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return false }
        clear()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var saved: [String] = []
        for (i, u) in panel.urls.prefix(50).enumerated() {
            let name = String(format: "pic_%02d.%@", i, u.pathExtension.isEmpty ? "img" : u.pathExtension.lowercased())
            if (try? FileManager.default.copyItem(at: u, to: dir.appendingPathComponent(name))) != nil { saved.append(name) }
        }
        names = saved
        return true
    }
    static func clear() {
        for n in names { try? FileManager.default.removeItem(at: dir.appendingPathComponent(n)) }
        names = []
    }
    /// Draws `im` aspect-filled into a bitmap of the screen's pixel size (done once per picture).
    static func cover(_ im: NSImage, size: CGSize, scale: CGFloat) -> CGImage? {
        let pw = max(1, Int(size.width * scale)), ph = max(1, Int(size.height * scale))
        guard let cg = im.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue)
        else { return nil }
        ctx.interpolationQuality = .high
        let iw = CGFloat(cg.width), ih = CGFloat(cg.height), sc = max(CGFloat(pw) / iw, CGFloat(ph) / ih)
        ctx.draw(cg, in: CGRect(x: (CGFloat(pw) - iw * sc) / 2, y: (CGFloat(ph) - ih * sc) / 2, width: iw * sc, height: ih * sc))
        return ctx.makeImage()
    }
}

// ---------- Overlay view: draws ornaments, snow and Santa ----------
final class FestiveView: NSView {
    struct Flake { var x, y, r, speed, drift, phase: CGFloat; var kind = 0, rot: CGFloat = 0, spin: CGFloat = 0 }
    struct Spray { var x, y, vx, vy, life: CGFloat }
    struct Ornament { var x: CGFloat; var len: CGFloat; var kind: Int; var size: CGFloat; var phase: CGFloat; var angle: CGFloat = 0; var omega: CGFloat = 0; var ay: CGFloat = -1 }

    var flakes: [Flake] = []
    var ornaments: [Ornament] = []
    var santaX: CGFloat = -150
    var santaActive = false
    enum Phase { case idle, walkIn, turnFront, ask, happy, sad, turnLeft, walkOut }
    var phase: Phase = .idle, phaseT: CGFloat = 0
    var mood = 0                                   // 0 normal, 1 happy (drank water), 2 sad (said "Later")
    var hoverDrank = false, hoverLater = false, hoverCancel = false
    var isPrimary: Bool { screenRef.frame.origin == .zero }   // Santa visits the main display only
    var santaT: CGFloat = 0, amp: CGFloat = 0, raise: CGFloat = 0, santaFacing: CGFloat = 1, yaw: CGFloat = 0.65
    var dragIndex: Int? = nil
    var prevPressed = false
    var prevMouse: CGPoint? = nil
    var t: CGFloat = 0
    // snow pile on the ground + snowplow
    let colW: CGFloat = 4
    var heights: [CGFloat] = []
    let plowThreshold: CGFloat = 5          // average pile height (px) that calls the snowplow
    var plowActive = false, plowX: CGFloat = 0, pushed: CGFloat = 0
    var spray: [Spray] = []
    let screenRef: NSScreen
    let saver: Bool                          // screensaver mode: picture background, dense snow, slow plow, ornaments swing on the trees
    var timer: Timer?
    // hanging Santa on a rope (top-right of the main display)
    struct Note { var x, y, vx, vy, life, size, phase: CGFloat; var glyph: String; var color: NSColor }
    var gifT: CGFloat = 0, sparkles: [Spray] = []                       // water-Santa GIF clock + "poof" sparkles
    struct Candy { var x, y, vx, vy, rot, spin, life, size: CGFloat; var glyph: String }
    var candies: [Candy] = []                                            // chocolates & candies spilled after "Done"
    var hangA: CGFloat = 0.3, hangW: CGFloat = 0, hangDrag = false, hangGrab: CGFloat = 0, hoverHang = false
    var hangMoved: CGFloat = 0, hangPress = CGPoint.zero, wasHoverHang = false
    var notes: [Note] = [], noteTimer: CGFloat = 0, singT: CGFloat = 0
    var hangOn: Bool { !saver && isPrimary && Prefs.hang }
    static let hangSantaImg = ld("hang_santa"), hangRopeImg = ld("hang_rope")
    static let hangRep: NSBitmapImageRep? = hangSantaImg?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0) }
    // geometry in the ORIGINAL artwork's pixels (santa 1196x1315, rope 136x2172 strip): rope runs at x=790
    // through both fists and enters the upper fist at y=262; knot ends ~y=270 on the rope strip
    static let hS: CGFloat = 130.0 / 1196.0, hR: CGFloat = 0.13, hF: CGFloat = 175   // santa scale, rope scale, rope length shown (from the very top)
    // rope drops from the top edge of the screen, between the Spotlight and Control Center menu-bar icons
    var hangPivot: CGPoint { CGPoint(x: bounds.width - 186, y: bounds.height) }
    var menuBarBottom: CGFloat { screenRef.visibleFrame.maxY - screenRef.frame.minY }
    var snowOn: Bool { saver || Prefs.snow }
    var ornOn: Bool { saver || Prefs.ornaments }
    var plowSpeed: CGFloat { saver ? 55 : 240 }
    var plowScale: CGFloat { saver ? 1.25 : 0.75 }
    static let bgImg = ld("screensaver_bg")
    // screensaver background: the Christmas picture, or the user's own picture(s) as a slideshow
    var picURLs: [URL] = [], customPics = false, picCache: [Int: CGImage] = [:], picIndex = 0, slideT: CGFloat = 0
    static let slideEvery: CGFloat = 60, fadeTime: CGFloat = 1.5
    func pic(_ i: Int) -> CGImage? {
        if let c = picCache[i] { return c }
        let im: NSImage? = (customPics ? NSImage(contentsOf: picURLs[i]) : nil) ?? FestiveView.bgImg   // unreadable picture -> Christmas one
        guard let src = im, let cg = SaverPics.cover(src, size: bounds.size, scale: screenRef.backingScaleFactor) else { return nil }
        picCache = picCache.filter { $0.key == picIndex || $0.key == (picIndex + 1) % max(1, picURLs.count) }   // keep only current + next
        picCache[i] = cg
        return cg
    }
    func stop() { timer?.invalidate(); timer = nil; NotificationCenter.default.removeObserver(self) }
    var baseY: CGFloat { screenRef.visibleFrame.minY - screenRef.frame.minY }  // top of Dock

    init(screen: NSScreen, saver: Bool = false) {
        screenRef = screen
        self.saver = saver
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
        let w = screen.frame.width, h = screen.frame.height
        heights = Array(repeating: 0, count: Int(w / colW) + 2)
        for i in 0..<(saver ? 240 : 70) {
            if saver && i % 8 == 0 {
                flakes.append(Flake(x: .random(in: 0...w), y: .random(in: 0...h), r: .random(in: 5...10),
                                    speed: .random(in: 25...55), drift: .random(in: 10...28), phase: .random(in: 0...6.28),
                                    kind: 1, rot: .random(in: 0...6.28), spin: .random(in: -1.5...1.5)))
            } else if saver {
                flakes.append(Flake(x: .random(in: 0...w), y: .random(in: 0...h), r: .random(in: 1.0...3.2),
                                    speed: .random(in: 35...110), drift: .random(in: 8...30), phase: .random(in: 0...6.28)))
            } else if i % 6 == 0 {   // real snowflake crystals
                flakes.append(Flake(x: .random(in: 0...w), y: .random(in: 0...h), r: .random(in: 4...8),
                                    speed: .random(in: 18...45), drift: .random(in: 10...28), phase: .random(in: 0...6.28),
                                    kind: 1, rot: .random(in: 0...6.28), spin: .random(in: -1.5...1.5)))
            } else {
                flakes.append(Flake(x: .random(in: 0...w), y: .random(in: 0...h), r: .random(in: 0.7...2.0),
                                    speed: .random(in: 25...80), drift: .random(in: 8...25), phase: .random(in: 0...6.28)))
            }
        }
        // hanging decorations: 0 red ball, 1 bells, 2 Christmas tree, 3 snowman, 4 gold star  (heights in px)
        let kinds: [(kind: Int, h: ClosedRange<CGFloat>)] = [(0, 26...34), (0, 26...34), (1, 28...36), (1, 28...36), (2, 40...50), (3, 36...44), (4, 28...36), (4, 28...36)]
        if saver {
            picURLs = SaverPics.urls; customPics = !picURLs.isEmpty
            if !customPics { picURLs = [URL(fileURLWithPath: "default")] }
            layoutSaver(); startTimer(); return
        }
        var x: CGFloat = 170                       // start right of the window's red/yellow/green buttons
        while x < w - 40 {
            let k = kinds.randomElement()!
            ornaments.append(Ornament(x: x, len: .random(in: 10...36), kind: k.kind,
                                      size: .random(in: k.h), phase: .random(in: 0...6.28)))
            x += .random(in: 90...170)
        }
        NotificationCenter.default.addObserver(forName: .waterReminder, object: nil, queue: .main) { [weak self] _ in
            self?.startSanta()
        }
        NotificationCenter.default.addObserver(forName: .prefsChanged, object: nil, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            if !Prefs.santa { self.santaActive = false; self.phase = .idle }     // Santa leaves immediately when switched off
            if !Prefs.hang || !Prefs.master { self.notes = []; self.singT = 0; self.hangDrag = false }
            if !Prefs.hang || !Prefs.hangSing || !Prefs.master { Jingle.shared.stop(); self.notes = []; self.singT = 0 }
            if !Prefs.snow { self.plowActive = false; self.spray = []; self.heights = Array(repeating: 0, count: self.heights.count) }
        }
        NotificationCenter.default.addObserver(forName: .hangSing, object: nil, queue: .main) { [weak self] _ in
            self?.startSing()
        }
        NotificationCenter.default.addObserver(forName: .callPlow, object: nil, queue: .main) { [weak self] _ in
            self?.startPlow()
        }
        startTimer()
    }

    func startTimer() {
        timer = Timer.scheduledTimer(withTimeInterval: 1/60, repeats: true) { [weak self] _ in self?.tick(1/60) }
    }

    // ornaments hang from branch points of the trees in the picture (picture pixels, y from the top)
    func layoutSaver() {
        let W = bounds.width, H = bounds.height
        guard Prefs.saverOrn else { ornaments = []; return }
        if customPics {                       // own picture: ornaments hang along the top edge
            ornaments = []
            let kinds: [(Int, ClosedRange<CGFloat>)] = [(0, 30...40), (1, 32...42), (2, 44...54), (3, 40...48), (4, 32...40)]
            var x: CGFloat = 50
            while x < W - 50 {
                let k = kinds.randomElement()!
                ornaments.append(Ornament(x: x, len: .random(in: 14...60), kind: k.0, size: .random(in: k.1), phase: .random(in: 0...6.28)))
                x += .random(in: 110...190)
            }
            return
        }
        let sc = max(W / 1672, H / 941), ox = (W - 1672 * sc) / 2, oy = (H - 941 * sc) / 2
        let pts: [(CGFloat, CGFloat)] = [(110,330),(205,285),(150,430),(235,420),(80,500),(265,500),(172,235),
            (905,290),(955,385),(868,395),(915,235),
            (1520,290),(1590,200),(1560,410),(1625,330),(1490,470),(1640,505),(1550,120),
            (765,250),(835,325),(790,160),
            (1300,300),(1350,400),(1310,260)]
        let kinds: [(Int, ClosedRange<CGFloat>)] = [(0, 30...40), (0, 30...40), (1, 32...42), (1, 32...42), (4, 30...38), (4, 30...38)]
        ornaments = pts.map { p in
            let k = kinds.randomElement()!
            return Ornament(x: ox + p.0 * sc, len: .random(in: 10...20) * sc, kind: k.0, size: .random(in: k.1) * sc,
                            phase: .random(in: 0...6.28), angle: 0, omega: 0, ay: oy + (941 - p.1) * sc)
        }
    }

    func startSanta() {
        guard !saver else { return }
        guard isPrimary, !santaActive else { return }
        santaActive = true; phase = .walkIn; phaseT = 0; santaT = 0; mood = 0
        santaX = -90; santaFacing = 1; yaw = 1; gifT = 0
    }

    func answer(_ drank: Bool) {
        mood = drank ? 1 : 2; phase = drank ? .happy : .sad; phaseT = 0
        if !drank { NotificationCenter.default.post(name: .waterSnooze, object: nil) }
    }

    func askLayout() -> (bubble: CGRect, drank: CGRect, later: CGRect, cancel: CGRect) {
        let by = baseY + FestiveView.gifH + 6                       // small, compact bubble
        let b = CGRect(x: santaX - 64, y: by, width: 128, height: 48)
        return (b, CGRect(x: b.minX + 6, y: b.minY + 6, width: 55, height: 19),
                   CGRect(x: b.maxX - 61, y: b.minY + 6, width: 55, height: 19),
                CGRect(x: b.maxX - 9, y: b.maxY - 9, width: 16, height: 16))
    }

    func startPlow() {
        guard !plowActive else { return }
        plowActive = true; plowX = bounds.width + 180 * plowScale / 0.75; pushed = 0
    }

    func land(_ col: Int, _ amount: CGFloat) {
        let wts: [CGFloat] = [0.05, 0.12, 0.2, 0.26, 0.2, 0.12, 0.05]
        for k in 0..<7 {
            let c = col + k - 3
            if c >= 0 && c < heights.count { heights[c] = min(14, heights[c] + amount * wts[k]) }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    static let ornImgs: [NSImage?] = ["orn_ball", "orn_bells", "orn_tree", "orn_snowman", "orn_star"].map { ld($0) }
    func ornW(_ o: Ornament) -> CGFloat {
        guard let im = FestiveView.ornImgs[o.kind] else { return o.size }
        return o.size * im.size.width / im.size.height
    }

    func center(of o: Ornament) -> CGPoint {
        let top = o.ay < 0 ? bounds.height : o.ay
        return CGPoint(x: o.x + sin(o.angle) * o.len, y: top - o.len * cos(o.angle) - o.size * 0.5)
    }

    func tick(_ dt: CGFloat) {
        guard saver || Prefs.master else { return }
        t += dt
        let w = bounds.width, h = bounds.height
        let ground: CGFloat = 0            // snow lies at the very bottom edge of the screen
        for i in flakes.indices where snowOn {
            flakes[i].y -= flakes[i].speed * dt
            flakes[i].x += sin(t + flakes[i].phase) * flakes[i].drift * dt
            flakes[i].rot += flakes[i].spin * dt
            let col = Int(flakes[i].x / colW)
            if col >= 0 && col < heights.count && flakes[i].y <= ground + heights[col] + 1 {
                land(col, flakes[i].r * (flakes[i].kind == 1 ? 0.5 : 3))       // snow settles on the ground
                flakes[i].y = h + 5; flakes[i].x = .random(in: 0...w)
            } else if flakes[i].y < -5 { flakes[i].y = h + 5; flakes[i].x = .random(in: 0...w) }
        }

        // ----- snowplow: clears the pile from right to left -----
        if !snowOn { plowActive = false }
        if plowActive {
            plowX -= plowSpeed * dt
            let bladeX = plowX - 84 * plowScale / 0.75
            for c in heights.indices where CGFloat(c) * colW >= bladeX && heights[c] > 0 {
                pushed += heights[c] * colW; heights[c] = 0
            }
            for _ in 0..<2 {
                spray.append(Spray(x: bladeX, y: ground + .random(in: 8...30), vx: .random(in: -170 ... -40), vy: .random(in: 60...190), life: 1))
            }
            if plowX < -200 * plowScale / 0.75 { plowActive = false; pushed = 0 }
        } else if snowOn && heights.reduce(0, +) / CGFloat(heights.count) >= plowThreshold {
            startPlow()
        }
        for i in spray.indices { spray[i].x += spray[i].vx * dt; spray[i].y += spray[i].vy * dt; spray[i].vy -= 420 * dt; spray[i].life -= dt * 1.4 }
        spray.removeAll { $0.life <= 0 || $0.y < ground - 2 }
        for i in sparkles.indices { sparkles[i].x += sparkles[i].vx * dt; sparkles[i].y += sparkles[i].vy * dt; sparkles[i].vy -= 60 * dt; sparkles[i].life -= dt * 0.9 }
        sparkles.removeAll { $0.life <= 0 }
        for i in candies.indices {                                           // treats fall, bounce and roll on the ground
            candies[i].vy -= 650 * dt
            candies[i].x += candies[i].vx * dt; candies[i].y += candies[i].vy * dt
            candies[i].rot += candies[i].spin * dt
            if candies[i].y < baseY + 2 {
                candies[i].y = baseY + 2
                candies[i].vy = abs(candies[i].vy) > 60 ? -candies[i].vy * 0.45 : 0
                candies[i].vx *= 0.82; candies[i].spin = candies[i].vx / 9
            }
            candies[i].life -= dt / 4.0
        }
        candies.removeAll { $0.life <= 0 || $0.x < -40 || $0.x > bounds.width + 40 }

        if saver && picURLs.count > 1 {
            slideT += dt
            if slideT >= FestiveView.slideEvery + FestiveView.fadeTime { slideT = 0; picIndex = (picIndex + 1) % picURLs.count }
        }
        if saver {     // ornaments just sway gently in the breeze
            for i in ornaments.indices {
                let k = 900 / (ornaments[i].len + 30)
                let wind = sin(t * 0.9 + ornaments[i].x * 0.004) * 2.2 + sin(t * 2.1 + ornaments[i].phase) * 0.8
                ornaments[i].omega += (-k * sin(ornaments[i].angle) - 0.35 * ornaments[i].omega + wind) * dt
                ornaments[i].angle += ornaments[i].omega * dt
                ornaments[i].angle = max(-0.9, min(0.9, ornaments[i].angle))
            }
            needsDisplay = true
            return
        }

        // ----- mouse interaction (hover pushes, drag grabs) -----
        let g = NSEvent.mouseLocation
        let m = CGPoint(x: g.x - screenRef.frame.minX, y: g.y - screenRef.frame.minY)
        let pressed = NSEvent.pressedMouseButtons & 1 != 0
        let onScreen = bounds.contains(m)
        let mv = prevMouse.map { CGPoint(x: (m.x - $0.x) / dt, y: (m.y - $0.y) / dt) } ?? .zero
        prevMouse = m

        var hovered: Int? = nil
        if onScreen && ornOn {
            for i in ornaments.indices where ornShown(ornaments[i]) {
                let c = center(of: ornaments[i])
                if hypot(c.x - m.x, c.y - m.y) < max(ornW(ornaments[i]), ornaments[i].size) * 0.6 { hovered = i; break }
            }
        }
        if pressed && !prevPressed, let hv = hovered { dragIndex = hv }
        if !pressed { dragIndex = nil }

        // "Drank it ✓" / "Later" buttons on Santa's bubble
        hoverDrank = false; hoverLater = false; hoverCancel = false
        if phase == .ask && onScreen {
            let L = askLayout()
            hoverDrank = L.drank.contains(m); hoverLater = L.later.contains(m); hoverCancel = L.cancel.contains(m)
            if pressed && !prevPressed {
                if hoverDrank { answer(true) }
                else if hoverLater { answer(false) }
                else if hoverCancel { mood = 0; phase = .turnLeft; phaseT = 0 }      // cancel: just leave, no reminder later
            }
        }
        // ----- hanging Santa: hover pushes, grab & fling, click makes him sing -----
        hoverHang = false
        if hangOn {
            let p = hangPivot
            hoverHang = onScreen && hangHit(m)
            let mouseA = atan2(m.x - p.x, p.y - m.y)
            if pressed && !prevPressed && hoverHang && dragIndex == nil {
                hangDrag = true; hangGrab = hangA - mouseA; hangMoved = 0; hangPress = m
            }
            if hangDrag {
                if pressed {
                    hangMoved = max(hangMoved, hypot(m.x - hangPress.x, m.y - hangPress.y))
                    let target = max(-0.95, min(0.95, mouseA + hangGrab))
                    hangW = hangW * 0.5 + (target - hangA) / dt * 0.5
                    hangA = target
                } else {
                    hangDrag = false
                    if hangMoved < 4 { hangW += (hangA >= 0 ? 1 : -1) * 1.4; startSing() }   // a click: push + sing
                    hangW = max(-6, min(6, hangW))
                }
            } else if hoverHang && !pressed && Prefs.hangHover {                            // brushing past pushes him
                if !wasHoverHang { hangW += max(-1.2, min(1.2, mv.x * 0.004 + (m.x < p.x ? 0.5 : -0.5))) }   // nudge on entering
                hangW += max(-1500, min(1500, mv.x)) * 0.0015
                hangW = max(-5, min(5, hangW))
            }
            wasHoverHang = hoverHang
        } else { hangDrag = false }
        prevPressed = pressed

        // only catch the mouse while over an ornament (everything else stays click-through)
        if !pressed || dragIndex != nil {
            window?.ignoresMouseEvents = !(hovered != nil || dragIndex != nil || hoverDrank || hoverLater || hoverCancel || hoverHang || hangDrag)
        }

        for i in ornaments.indices {
            let k = 1500 / (ornaments[i].len + 30)
            if dragIndex == i {
                let target = max(-1.3, min(1.3, atan2(m.x - ornaments[i].x, h - m.y)))
                ornaments[i].omega = (target - ornaments[i].angle) / dt * 0.5
                ornaments[i].angle = target
            } else {
                if hovered == i { ornaments[i].omega += max(-1500, min(1500, mv.x)) * 0.0025 }
                let torque = -k * sin(ornaments[i].angle) - 0.9 * ornaments[i].omega
                          + sin(t * 1.4 + ornaments[i].phase) * 1.2
                ornaments[i].omega += torque * dt
                ornaments[i].omega = max(-9, min(9, ornaments[i].omega))
                ornaments[i].angle += ornaments[i].omega * dt
                ornaments[i].angle = max(-1.4, min(1.4, ornaments[i].angle))
            }
        }

        // ----- hanging Santa: pendulum (auto-swing pumps it gently at its natural rhythm) + floating notes -----
        if hangOn {
            if !hangDrag {
                let auto = Prefs.hangAuto
                var acc = -9 * sin(hangA) - (auto ? 0.6 : 0.35) * hangW
                if auto { acc += 0.36 * sin(t * 3) }
                hangW += acc * dt
                hangA = max(-1.2, min(1.2, hangA + hangW * dt))
            }
            singT = Prefs.hangSing ? max(0, singT - dt) : 0          // notes only while the song is actually playing
            noteTimer -= dt
            if singT > 0 && noteTimer <= 0 { spawnNote(); noteTimer = 0.28 }
        }
        for i in notes.indices {
            notes[i].x += (notes[i].vx + sin(t * 3 + notes[i].phase) * 14) * dt
            notes[i].y += notes[i].vy * dt; notes[i].life -= dt / 2.6
        }
        notes.removeAll { $0.life <= 0 }

        // ----- Santa visit: walk in -> turn to you -> ask (buttons) -> happy / sad reaction -> turn left -> walk out -----
        let walkYaw: CGFloat = 1          // 1 = side view while walking, 0 = facing you
        var targetYaw = walkYaw, walking = false, talking = false
        if santaActive {
            santaT += dt; phaseT += dt
            let xs: CGFloat = -90, xt: CGFloat = 100
            let n = max(1, FestiveView.gifFrames.count)
            switch phase {
            case .idle: break
            case .walkIn:                                       // walks in with the GIF walk cycle
                let dur: CGFloat = 2.6
                santaX = xs + (xt - xs) * min(1, phaseT / dur); santaFacing = 1; walking = true
                gifT += dt
                if phaseT >= dur { phase = .turnFront; phaseT = 0 }
            case .turnFront:                                    // finish the step until he's standing (frame 0)
                targetYaw = 0
                if Int(gifT * FestiveView.gifFPS) % n != 0 { gifT += dt }
                if phaseT >= 0.35 && Int(gifT * FestiveView.gifFPS) % n == 0 { phase = .ask; phaseT = 0 }
            case .ask:
                targetYaw = 0; talking = true
                if phaseT > 45 { answer(false) }                      // no answer = "Later"
            case .happy:
                targetYaw = 0; talking = true
                if phaseT >= 2.8 { phase = .turnLeft; phaseT = 0 }
            case .sad:
                targetYaw = 0
                if phaseT >= 2.8 { phase = .turnLeft; phaseT = 0 }
            case .turnLeft:                                     // sparkly "poof" exit
                if phaseT < dt * 1.5 && mood == 1 {             // "Done": he bursts into chocolates & candies
                    let treats = ["🍫", "🍬", "🍭", "🍫", "🍬", "🍩", "🍪"]
                    for _ in 0..<30 {
                        let a = CGFloat.random(in: 0.25...(.pi - 0.25)), v = CGFloat.random(in: 120...300)
                        candies.append(Candy(x: santaX + .random(in: -20...20), y: baseY + FestiveView.gifH * 0.45,
                                             vx: cos(a) * v, vy: sin(a) * v, rot: .random(in: 0...6.28), spin: .random(in: -9...9),
                                             life: 1, size: .random(in: 13...21), glyph: treats.randomElement()!))
                    }
                } else if phaseT < dt * 1.5 {                   // "Later": soft gold sparkle
                    for _ in 0..<26 {
                        let a = CGFloat.random(in: 0...(2 * .pi)), v = CGFloat.random(in: 40...150)
                        sparkles.append(Spray(x: santaX, y: baseY + FestiveView.gifH * 0.5, vx: cos(a) * v, vy: sin(a) * v + 30, life: 1))
                    }
                }
                if phaseT >= 0.7 { phase = .walkOut; phaseT = 0 }
            case .walkOut:
                santaActive = false; phase = .idle
            }
        }
        yaw += (targetYaw - yaw) * min(1, dt * 4)
        amp += ((walking ? 1 : 0) - amp) * min(1, dt * 7)
        raise += ((talking ? 1 : 0) - raise) * min(1, dt * 5)
        needsDisplay = true
    }

    func draw(_ s: String, at p: CGPoint, size: CGFloat, angle: CGFloat = 0) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        ctx.rotate(by: angle)
        let str = NSAttributedString(string: s, attributes: [.font: NSFont.systemFont(ofSize: size)])
        let sz = str.size()
        str.draw(at: CGPoint(x: -sz.width / 2, y: -sz.height))   // hang from the point
        ctx.restoreGState()
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        if saver {
            ctx.setFillColor(NSColor(calibratedRed: 0.03, green: 0.06, blue: 0.16, alpha: 1).cgColor); ctx.fill(bounds)
            if let cur = pic(picIndex) { ctx.draw(cur, in: bounds) }
            if picURLs.count > 1 && slideT > FestiveView.slideEvery {        // crossfade to the next picture
                let next = (picIndex + 1) % picURLs.count
                if let nx = pic(next) {
                    ctx.saveGState(); ctx.setAlpha(min(1, (slideT - FestiveView.slideEvery) / FestiveView.fadeTime))
                    ctx.draw(nx, in: bounds); ctx.restoreGState()
                }
            }
        }
        let top = bounds.height

        // Hanging balloons / stars (swinging on strings)
        for o in ornaments where ornOn && ornShown(o) {
            let angle = o.angle
            let oTop = o.ay < 0 ? top : o.ay
            let endX = o.x + sin(angle) * o.len
            let endY = oTop - o.len * cos(angle)
            ctx.setStrokeColor(saver ? NSColor(calibratedRed: 1, green: 0.9, blue: 0.6, alpha: 0.9).cgColor : NSColor(white: 1, alpha: 0.8).cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: CGPoint(x: o.x, y: oTop)); ctx.addLine(to: CGPoint(x: endX, y: endY)); ctx.strokePath()
            if let img = FestiveView.ornImgs[o.kind] {
                ctx.saveGState()
                ctx.translateBy(x: endX, y: endY); ctx.rotate(by: angle)
                let wd = ornW(o)
                img.draw(in: CGRect(x: -wd / 2, y: -o.size, width: wd, height: o.size))
                ctx.restoreGState()
            }
        }

        // Snow pile on the ground
        if snowOn && (heights.max() ?? 0) > 0.2 {
            let g0: CGFloat = 0
            ctx.setFillColor(NSColor(calibratedWhite: 0.98, alpha: saver ? 0.97 : 0.8).cgColor)
            ctx.move(to: CGPoint(x: 0, y: g0 - 2))
            for (c, hh) in heights.enumerated() { ctx.addLine(to: CGPoint(x: CGFloat(c) * colW, y: g0 - 2 + hh)) }
            ctx.addLine(to: CGPoint(x: CGFloat(heights.count) * colW, y: g0 - 2))
            ctx.closePath(); ctx.fillPath()
        }

        // Falling snow: round flakes + crystals
        ctx.setFillColor(NSColor.white.withAlphaComponent(saver ? 0.85 : 0.5).cgColor)
        for f in flakes where f.kind == 0 && snowOn { ctx.fillEllipse(in: CGRect(x: f.x, y: f.y, width: f.r * 2, height: f.r * 2)) }
        for f in flakes where f.kind == 1 && snowOn { drawCrystal(ctx, x: f.x, y: f.y, r: f.r, rot: f.rot) }

        if plowActive && snowOn { drawPlow(ctx, x: plowX, y: 0) }
        if hangOn { drawHang(ctx) }
        for sp in sparkles {                                                  // Santa's "poof"
            let a = NSAttributedString(string: "✦", attributes: [.font: NSFont.systemFont(ofSize: 8 + 8 * sp.life),
                .foregroundColor: NSColor(calibratedRed: 1, green: 0.85, blue: 0.4, alpha: max(0, sp.life))])
            a.draw(at: CGPoint(x: sp.x - 5, y: sp.y - 5))
        }
        for c in candies {                                                    // spilled chocolates & candies
            let a = NSAttributedString(string: c.glyph, attributes: [.font: NSFont.systemFont(ofSize: c.size)])
            let sz = a.size()
            ctx.saveGState()
            ctx.setAlpha(max(0, min(1, c.life / 0.3)))                        // fade out at the end
            ctx.translateBy(x: c.x, y: c.y + sz.height * 0.35); ctx.rotate(by: c.rot)
            a.draw(at: CGPoint(x: -sz.width / 2, y: -sz.height / 2))
            ctx.restoreGState()
        }
        ctx.setFillColor(NSColor.white.cgColor)
        for sp in spray { ctx.setAlpha(max(0, sp.life)); ctx.fillEllipse(in: CGRect(x: sp.x, y: sp.y, width: 3, height: 3)) }
        ctx.setAlpha(1)

        if santaActive {
            drawSanta(ctx, x: santaX, y: baseY)
            var text: String? = nil
            var alpha: CGFloat = 0
            switch phase {
            case .ask: text = "Drink water! 💧"; alpha = min(1, phaseT / 0.3)
            case .happy: text = "Great job! 💙"; alpha = max(0, min(1, phaseT / 0.3, (2.8 - phaseT) / 0.3))
            case .sad: text = "Okay, later! 👍"; alpha = max(0, min(1, phaseT / 0.3, (2.8 - phaseT) / 0.3))
            default: break
            }
            if let text = text, alpha > 0 {
                ctx.saveGState()
                ctx.setAlpha(alpha)
                let L = askLayout()
                let ask = phase == .ask
                let attr = NSAttributedString(string: text, attributes: [
                    /*bubble*/ .font: NSFont.boldSystemFont(ofSize: 10),
                    .foregroundColor: NSColor(calibratedRed: 0.1, green: 0.25, blue: 0.5, alpha: 1)])
                let ts = attr.size()
                let r = ask ? L.bubble : CGRect(x: santaX - ts.width / 2 - 8, y: L.bubble.minY + (phase == .happy ? 28 : 0), width: ts.width + 16, height: ts.height + 8)   // above his jump
                NSColor.white.setFill()
                NSBezierPath(roundedRect: r, xRadius: 8, yRadius: 8).fill()
                let tail = NSBezierPath()
                tail.move(to: CGPoint(x: santaX - 6, y: r.minY + 1)); tail.line(to: CGPoint(x: santaX + 4, y: r.minY + 1))
                tail.line(to: CGPoint(x: santaX, y: r.minY - 7)); tail.close(); tail.fill()
                attr.draw(at: CGPoint(x: santaX - ts.width / 2, y: ask ? r.maxY - ts.height - 5 : r.minY + 4))
                if ask {
                    func button(_ br: CGRect, _ title: String, _ c: NSColor, _ hover: Bool) {
                        (hover ? c.blended(withFraction: 0.28, of: .white) ?? c : c).setFill()
                        NSBezierPath(roundedRect: br, xRadius: 8, yRadius: 8).fill()
                        let a = NSAttributedString(string: title, attributes: [.font: NSFont.boldSystemFont(ofSize: 9.5), .foregroundColor: NSColor.white])
                        let sz = a.size()
                        a.draw(at: CGPoint(x: br.midX - sz.width / 2, y: br.midY - sz.height / 2))
                    }
                    button(L.drank, "Done ✓", NSColor(calibratedRed: 0.13, green: 0.62, blue: 0.35, alpha: 1), hoverDrank)
                    button(L.later, "Later", NSColor(calibratedWhite: 0.5, alpha: 1), hoverLater)
                    // cancel (✕) in the bubble's top-right corner
                    (hoverCancel ? NSColor(calibratedRed: 0.9, green: 0.3, blue: 0.3, alpha: 1) : NSColor(calibratedWhite: 0.35, alpha: 1)).setFill()
                    NSBezierPath(ovalIn: L.cancel).fill()
                    let x = NSAttributedString(string: "✕", attributes: [.font: NSFont.boldSystemFont(ofSize: 8.5), .foregroundColor: NSColor.white])
                    let xs = x.size()
                    x.draw(at: CGPoint(x: L.cancel.midX - xs.width / 2, y: L.cancel.midY - xs.height / 2))
                }
                ctx.restoreGState()
            }
            if phase == .happy {                      // celebration
                ctx.saveGState()
                for k in 0..<7 {
                    let p = (santaT * 60 + CGFloat(k) * 22).truncatingRemainder(dividingBy: 150)
                    ctx.setAlpha(max(0, 1 - p / 150))
                    draw(["💙", "⭐️", "💧", "🎉"][k % 4], at: CGPoint(x: santaX + sin(santaT * 2 + CGFloat(k) * 1.7) * 80, y: baseY + FestiveView.gifH * 0.75 + p), size: 14)
                }
                ctx.restoreGState()
            }
        }
    }

    // ---------- hanging Santa ----------
    func ornShown(_ o: Ornament) -> Bool { saver || !hangOn || abs(o.x - hangPivot.x) > 30 }   // only clear the rope itself

    func hangLocal(_ m: CGPoint) -> CGPoint {          // screen -> rope frame (pivot at origin, rope along -y)
        let p = hangPivot, v = CGPoint(x: m.x - p.x, y: m.y - p.y), c = cos(hangA), s = sin(hangA)
        return CGPoint(x: v.x * c + v.y * s, y: -v.x * s + v.y * c)
    }
    func hangWorld(_ l: CGPoint) -> CGPoint {
        let p = hangPivot, c = cos(hangA), s = sin(hangA)
        return CGPoint(x: p.x + l.x * c - l.y * s, y: p.y + l.x * s + l.y * c)
    }
    func hangHit(_ m: CGPoint) -> Bool {
        let S = FestiveView.hS, F = FestiveView.hF, l = hangLocal(m)
        if abs(l.x) < 6 && l.y < 0 && l.y > -F && m.y < menuBarBottom { return true }   // the rope (never over the menu bar icons)
        let px = (l.x + 790 * S) / S, py = (-F + 262 * S - l.y) / S                      // artwork pixel
        guard px >= 0, px < 1196, py >= 0, py < 1315 else { return false }
        guard let rep = FestiveView.hangRep else { return true }
        let x = Int(px * CGFloat(rep.pixelsWide) / 1196), y = Int(py * CGFloat(rep.pixelsHigh) / 1315)
        return (rep.colorAt(x: x, y: y)?.alphaComponent ?? 0) > 0.3
    }
    func startSing() {
        guard hangOn else { return }
        guard Prefs.hangSing else { return }                       // sound off = no song, no notes
        singT = CGFloat(Jingle.shared.duration)
        Jingle.shared.play()
    }
    func spawnNote() {
        let S = FestiveView.hS, F = FestiveView.hF
        let mouth = hangWorld(CGPoint(x: (615 - 790) * S, y: -F - (370 - 262) * S))
        let colors = [NSColor(calibratedRed: 0.85, green: 0.1, blue: 0.15, alpha: 1), NSColor(calibratedRed: 0.1, green: 0.6, blue: 0.25, alpha: 1),
                      NSColor(calibratedRed: 0.95, green: 0.72, blue: 0.1, alpha: 1)]
        notes.append(Note(x: mouth.x, y: mouth.y, vx: .random(in: -45 ... -15), vy: .random(in: 20...42), life: 1,
                          size: .random(in: 11...17), phase: .random(in: 0...6.28), glyph: ["♪", "♫", "♬", "♩"].randomElement()!,
                          color: colors.randomElement()!))
    }
    func drawHang(_ ctx: CGContext) {
        guard let rope = FestiveView.hangRopeImg, let santa = FestiveView.hangSantaImg else { return }
        let S = FestiveView.hS, r = FestiveView.hR, F = FestiveView.hF, p = hangPivot
        ctx.saveGState()
        ctx.clip(to: bounds)                                                    // knot stays hidden above the top edge
        ctx.translateBy(x: p.x, y: p.y); ctx.rotate(by: hangA)
        ctx.saveGState()
        ctx.clip(to: CGRect(x: -60, y: -(F + 298 * S), width: 120, height: F + 300))  // rope end tucked behind Santa's arm
        rope.draw(in: CGRect(x: -68 * r, y: 270 * r - 2172 * r, width: 136 * r, height: 2172 * r))
        ctx.restoreGState()
        ctx.setShadow(offset: CGSize(width: 0, height: -3), blur: 8, color: NSColor(white: 0, alpha: 0.25).cgColor)
        santa.draw(in: CGRect(x: -790 * S, y: -F + 262 * S - 1315 * S, width: 1196 * S, height: 1315 * S))
        ctx.restoreGState()
        let sh = NSShadow(); sh.shadowColor = NSColor(white: 1, alpha: 0.9); sh.shadowBlurRadius = 3
        for n in notes {
            let a = NSAttributedString(string: n.glyph, attributes: [.font: NSFont.boldSystemFont(ofSize: n.size),
                .foregroundColor: n.color.withAlphaComponent(max(0, min(1, n.life * 2.5))), .shadow: sh])
            a.draw(at: CGPoint(x: n.x - a.size().width / 2, y: n.y))
        }
    }

    // ---------- snowflake crystal ----------
    func drawCrystal(_ ctx: CGContext, x: CGFloat, y: CGFloat, r: CGFloat, rot: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: y); ctx.rotate(by: rot)
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.55).cgColor)
        ctx.setLineWidth(max(0.9, r * 0.17)); ctx.setLineCap(.round)
        for k in 0..<6 {
            ctx.saveGState()
            ctx.rotate(by: CGFloat(k) * .pi / 3)
            ctx.move(to: .zero); ctx.addLine(to: CGPoint(x: 0, y: r))
            ctx.move(to: CGPoint(x: 0, y: r * 0.55)); ctx.addLine(to: CGPoint(x: r * 0.3, y: r * 0.88))
            ctx.move(to: CGPoint(x: 0, y: r * 0.55)); ctx.addLine(to: CGPoint(x: -r * 0.3, y: r * 0.88))
            ctx.strokePath()
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    // ---------- snowplow truck (drives right -> left, blade at the front/left) ----------
    func drawPlow(_ ctx: CGContext, x: CGFloat, y: CGFloat) {
        func rr(_ r: CGRect, _ rad: CGFloat, _ c: NSColor) {
            ctx.setFillColor(c.cgColor)
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(rad, r.width / 2), cornerHeight: min(rad, r.height / 2), transform: nil))
            ctx.fillPath()
        }
        let orange = NSColor(calibratedRed: 1, green: 0.55, blue: 0.1, alpha: 1)
        let dark = NSColor(calibratedWhite: 0.22, alpha: 1)
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.scaleBy(x: plowScale, y: plowScale)

        // pushed snow mound in front of the blade
        let mound = min(40, pushed / 220)
        if mound > 1 {
            ctx.saveGState()
            ctx.clip(to: CGRect(x: -400, y: 0, width: 800, height: 200))
            ctx.setFillColor(NSColor(calibratedWhite: 0.98, alpha: 0.97).cgColor)
            ctx.fillEllipse(in: CGRect(x: -150, y: -mound, width: 56, height: mound * 2))
            ctx.restoreGState()
        }

        ctx.setFillColor(NSColor(white: 0, alpha: 0.2).cgColor)
        ctx.fillEllipse(in: CGRect(x: -100, y: -5, width: 200, height: 10))

        rr(CGRect(x: -96, y: 12, width: 192, height: 14), 4, dark)                   // chassis
        rr(CGRect(x: 0, y: 26, width: 92, height: 26), 4, orange)                    // cargo bed
        ctx.setFillColor(NSColor(calibratedWhite: 0.85, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: 8, y: 46, width: 76, height: 14))              // salt pile
        rr(CGRect(x: -96, y: 26, width: 24, height: 22), 5, orange)                  // hood
        rr(CGRect(x: -78, y: 26, width: 70, height: 50), 8, orange)                  // cab
        rr(CGRect(x: -72, y: 46, width: 40, height: 24), 5, NSColor(calibratedRed: 0.7, green: 0.88, blue: 1, alpha: 1))
        ctx.setFillColor(NSColor.yellow.cgColor)
        ctx.fillEllipse(in: CGRect(x: -98, y: 34, width: 8, height: 8))              // headlight
        ctx.setFillColor(NSColor.yellow.withAlphaComponent(0.12).cgColor)
        ctx.move(to: CGPoint(x: -98, y: 38)); ctx.addLine(to: CGPoint(x: -150, y: 56)); ctx.addLine(to: CGPoint(x: -150, y: 14)); ctx.fillPath()

        // beacon (flashing)
        let on = sin(t * 12) > 0
        rr(CGRect(x: -48, y: 76, width: 14, height: 5), 2, dark)
        ctx.setFillColor((on ? NSColor.orange : NSColor(calibratedRed: 0.6, green: 0.3, blue: 0, alpha: 1)).cgColor)
        ctx.fillEllipse(in: CGRect(x: -46, y: 79, width: 10, height: 8))
        if on { ctx.setFillColor(NSColor.orange.withAlphaComponent(0.3).cgColor); ctx.fillEllipse(in: CGRect(x: -58, y: 72, width: 34, height: 28)) }

        // plow blade + arm
        ctx.setStrokeColor(dark.cgColor); ctx.setLineWidth(5)
        ctx.move(to: CGPoint(x: -92, y: 30)); ctx.addLine(to: CGPoint(x: -108, y: 26)); ctx.strokePath()
        ctx.setFillColor(NSColor(calibratedRed: 1, green: 0.85, blue: 0.1, alpha: 1).cgColor)
        ctx.move(to: CGPoint(x: -124, y: 4)); ctx.addLine(to: CGPoint(x: -104, y: 4))
        ctx.addLine(to: CGPoint(x: -96, y: 54)); ctx.addLine(to: CGPoint(x: -114, y: 60)); ctx.closePath(); ctx.fillPath()
        ctx.setStrokeColor(dark.cgColor); ctx.setLineWidth(3)
        ctx.move(to: CGPoint(x: -120, y: 12)); ctx.addLine(to: CGPoint(x: -102, y: 26)); ctx.move(to: CGPoint(x: -112, y: 40)); ctx.addLine(to: CGPoint(x: -98, y: 50)); ctx.strokePath()

        // wheels (rolling)
        for wx in [CGFloat(-52), 56] {
            ctx.saveGState()
            ctx.translateBy(x: wx, y: 14); ctx.rotate(by: x / 14)
            ctx.setFillColor(NSColor(calibratedWhite: 0.08, alpha: 1).cgColor); ctx.fillEllipse(in: CGRect(x: -14, y: -14, width: 28, height: 28))
            ctx.setFillColor(NSColor(calibratedWhite: 0.6, alpha: 1).cgColor); ctx.fillEllipse(in: CGRect(x: -6, y: -6, width: 12, height: 12))
            ctx.setStrokeColor(NSColor(calibratedWhite: 0.3, alpha: 1).cgColor); ctx.setLineWidth(2)
            ctx.move(to: CGPoint(x: -6, y: 0)); ctx.addLine(to: CGPoint(x: 6, y: 0)); ctx.strokePath()
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    // ---------- Water-reminder Santa: enhanced GIF frames (see tools/enhance_gif.py) ----------
    // images live in Contents/Resources when installed as an app (sealed by the code signature),
    // or next to the executable when run from the project folder during development
    static let dir: URL = Bundle.main.bundleURL.pathExtension == "app"
        ? (Bundle.main.resourceURL ?? Bundle.main.executableURL!.deletingLastPathComponent())
        : Bundle.main.executableURL!.deletingLastPathComponent()
    static func ld(_ n: String) -> NSImage? { NSImage(contentsOf: dir.appendingPathComponent(n + ".png")) }
    static let gifFrames: [NSImage] = {
        var out: [NSImage] = []
        while let im = NSImage(contentsOf: dir.appendingPathComponent(String(format: "santa_gif/gs_%03d.png", out.count))) { out.append(im) }
        return out
    }()
    static let gifH: CGFloat = 150, gifFPS: CGFloat = 30

    func drawSanta(_ ctx: CGContext, x: CGFloat, y: CGFloat) {
        let frames = FestiveView.gifFrames
        guard !frames.isEmpty else { return }
        let walkingNow = phase == .walkIn || phase == .turnFront
        let im = frames[walkingNow ? Int(gifT * FestiveView.gifFPS) % frames.count : 0]
        let H = FestiveView.gifH, W = H * im.size.width / im.size.height
        var alpha: CGFloat = 1, shrink: CGFloat = 1
        if phase == .turnLeft { let p = min(1, phaseT / 0.7); alpha = 1 - p; shrink = 1 - 0.75 * p }

        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.translateBy(x: x, y: y)
        ctx.setFillColor(NSColor(white: 0, alpha: 0.22 * alpha).cgColor)               // ground shadow
        ctx.fillEllipse(in: CGRect(x: -44 * shrink, y: -5, width: 88 * shrink, height: 10))
        let jump: CGFloat = phase == .happy ? abs(sin(santaT * 7)) * 26 : 0
        let breathe: CGFloat = (phase == .ask || phase == .happy) ? 1 + 0.015 * sin(santaT * 3) : 1
        ctx.translateBy(x: 0, y: jump)
        ctx.scaleBy(x: shrink, y: shrink * breathe)
        ctx.setAlpha(alpha)
        im.draw(in: CGRect(x: -W / 2, y: -2, width: W, height: H))
        ctx.restoreGState()
    }
}

final class SaverWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

extension Notification.Name { static let waterReminder = Notification.Name("waterReminder"); static let callPlow = Notification.Name("callPlow"); static let waterSnooze = Notification.Name("waterSnooze"); static let prefsChanged = Notification.Name("prefsChanged"); static let hangSing = Notification.Name("hangSing") }

// ---------- "Jingle Bells" (public domain) played as soft bells, synthesized at runtime ----------
final class Jingle {
    static let shared = Jingle()
    private let engine = AVAudioEngine(), player = AVAudioPlayerNode()
    private var buffer: AVAudioPCMBuffer?, ready = false
    private static let beat = 0.27
    private static let tune: [(Character, Double)] = {
        let s = "E1E1E2E1E1E2E1G1C3D1E4F1F1F3F1F1E1E1E5E5E1D1D1E1D2G2E1E1E2E1E1E2E1G1C3D1E4F1F1F3F1F1E1E1E5E5G1G1F1D1C4"
        var out: [(Character, Double)] = []; var it = Array(s); var i = 0
        while i < it.count {
            let n = it[i], d = it[i + 1]
            out.append((n, d == "3" ? 1.5 : d == "5" ? 0.5 : Double(String(d))!)); i += 2
        }
        return out
    }()
    var duration: Double { Jingle.tune.reduce(0) { $0 + $1.1 } * Jingle.beat }
    private func make() -> AVAudioPCMBuffer? {
        let sr = 44100.0
        guard let fmt = AVAudioFormat(standardFormatWithSampleRate: sr, channels: 1),
              let buf = AVAudioPCMBuffer(pcmFormat: fmt, frameCapacity: AVAudioFrameCount((duration + 2) * sr)) else { return nil }
        buf.frameLength = buf.frameCapacity
        let out = buf.floatChannelData![0], total = Int(buf.frameLength)
        for i in 0..<total { out[i] = 0 }
        let freq: [Character: Double] = ["C": 523.25, "D": 587.33, "E": 659.25, "F": 698.46, "G": 783.99]
        var t0 = 0.0, seed: UInt32 = 1
        func noise() -> Float { seed = seed &* 1664525 &+ 1013904223; return Float(Int32(bitPattern: seed)) / Float(Int32.max) }
        for (n, d) in Jingle.tune {
            let f = freq[n]!, start = Int(t0 * sr), len = min(Int(1.6 * sr), total - start)
            for k in 0..<max(0, len) {                                   // bell: fundamental + bright partials, fast decay
                let t = Double(k) / sr, att = min(1, t / 0.004)
                let v = sin(2 * .pi * f * t) * exp(-t * 3.0) + 0.45 * sin(2 * .pi * 2 * f * t) * exp(-t * 5.5)
                      + 0.22 * sin(2 * .pi * 3.01 * f * t) * exp(-t * 8) + 0.1 * sin(2 * .pi * 4.2 * f * t) * exp(-t * 12)
                out[start + k] += Float(v * att * 0.16)
            }
            t0 += d * Jingle.beat
        }
        var b = 0.0                                                      // sleigh bells on every beat
        while b < duration {
            let start = Int(b * sr), len = min(Int(0.12 * sr), total - start)
            for k in 0..<max(0, len) { out[start + k] += noise() * Float(exp(-Double(k) / sr * 45) * 0.05) }
            b += Jingle.beat
        }
        for i in 0..<total { out[i] = tanhf(out[i]) }
        return buf
    }
    func play() {
        if buffer == nil { buffer = make() }
        guard let b = buffer else { return }
        if !ready {
            engine.attach(player); engine.connect(player, to: engine.mainMixerNode, format: b.format)
            do { try engine.start(); ready = true } catch { NSLog("audio: \(error)"); return }
        }
        player.stop(); player.scheduleBuffer(b, at: nil, options: [], completionHandler: nil); player.play()
    }
    func stop() { if ready { player.stop() } }
}

// ---------- Auto-update from GitHub Releases ----------
// Each release carries latest.json ({"version": "1.6"}) and ChristmasDesktop.zip. Apps check every few hours
// and, when a newer version exists, download it, swap the .app in place and relaunch.
enum Updater {
    static let base = ProcessInfo.processInfo.environment["CFD_UPDATE_BASE"]
        ?? "https://github.com/vijaisweans/christmas-desktop/releases/latest/download"
    static var current: String { Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0" }
    static var busy = false

    static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    static func check(manual: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            if manual { tell("Updates work for the installed app (ChristmasDesktop.app), not this development copy.") }
            return
        }
        guard !busy else { return }
        busy = true
        let req = URLRequest(url: URL(string: base + "/latest.json")!, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        URLSession.shared.dataTask(with: req) { data, _, _ in
            guard let data = data, let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let v = obj["version"] as? String else {
                finish(manual ? "Couldn't reach the update server. Please try again later." : nil); return
            }
            if isNewer(v, than: current) { install(v, manual: manual) }
            else { finish(manual ? "You're up to date (version \(current))." : nil) }
        }.resume()
    }

    static func install(_ v: String, manual: Bool) {
        let target = Bundle.main.bundleURL
        guard FileManager.default.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
            finish("Version \(v) is available, but this copy can't update itself. Move ChristmasDesktop.app to Applications and try again.")
            return
        }
        URLSession.shared.downloadTask(with: URL(string: base + "/ChristmasDesktop.zip")!) { file, _, _ in
            guard let file = file else { finish(manual ? "Download failed. Please try again later." : nil); return }
            let work = FileManager.default.temporaryDirectory.appendingPathComponent("cfd-update-\(UUID().uuidString)")
            try? FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            let zip = work.appendingPathComponent("update.zip")
            try? FileManager.default.moveItem(at: file, to: zip)
            let unzip = Process()
            unzip.executableURL = URL(fileURLWithPath: "/usr/bin/ditto"); unzip.arguments = ["-x", "-k", zip.path, work.path]
            try? unzip.run(); unzip.waitUntilExit()
            let found = FileManager.default.enumerator(at: work, includingPropertiesForKeys: nil)?
                .compactMap { $0 as? URL }.first { $0.lastPathComponent == "ChristmasDesktop.app" }
            guard let app = found, let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist")),
                  (info["CFBundleShortVersionString"] as? String) == v else {
                finish(manual ? "The downloaded update looked wrong, so it was not installed." : nil); return
            }
            func q(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }
            let pid = ProcessInfo.processInfo.processIdentifier
            let script = "while kill -0 \(pid) 2>/dev/null; do sleep 0.3; done; rm -rf \(q(target.path)); " +
                         "mv \(q(app.path)) \(q(target.path)); xattr -cr \(q(target.path)); open \(q(target.path)); rm -rf \(q(work.path))"
            let swap = Process()
            swap.executableURL = URL(fileURLWithPath: "/bin/sh"); swap.arguments = ["-c", script]
            do { try swap.run() } catch { finish(manual ? "Couldn't install the update." : nil); return }
            DispatchQueue.main.async { NSApp.terminate(nil) }          // the helper swaps the app and relaunches it
        }.resume()
    }

    static func finish(_ message: String?) {
        DispatchQueue.main.async {
            busy = false
            if let m = message { tell(m) }
        }
    }
    static func tell(_ m: String) {
        NSApp.activate(ignoringOtherApps: true)
        let a = NSAlert(); a.messageText = "Christmas Desktop"; a.informativeText = m; a.runModal()
    }
}

// ---------- App ----------
final class AppDelegate: NSObject, NSApplicationDelegate {
    var windows: [NSWindow] = []
    var statusItem: NSStatusItem!
    var saverWindows: [NSWindow] = []
    var saverStarted = Date()
    static var idleMinutes: Double {
        let v = UserDefaults.standard.double(forKey: "saverIdle"); return v > 0 ? v : 5
    }
    var saverMenu = NSMenu()

    func idleSeconds() -> Double {
        CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: CGEventType(rawValue: ~0)!)
    }

    @objc func startSaver() {
        guard saverWindows.isEmpty else { return }
        saverStarted = Date()
        saverWindows = NSScreen.screens.map { screen in
            let w = SaverWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = true; w.backgroundColor = .black; w.hasShadow = false
            w.level = .screenSaver
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.contentView = FestiveView(screen: screen, saver: true)
            w.setFrame(screen.frame, display: true)
            w.orderFrontRegardless()
            return w
        }
        NSCursor.hide()
    }

    func stopSaver() {
        guard !saverWindows.isEmpty else { return }
        saverWindows.forEach { ($0.contentView as? FestiveView)?.stop(); $0.orderOut(nil) }
        saverWindows = []
        NSCursor.unhide()
    }

    func saverCheck() {
        if saverWindows.isEmpty {
            if Prefs.flag("saver") && idleSeconds() >= AppDelegate.idleMinutes * 60 { startSaver() }
        } else if Date().timeIntervalSince(saverStarted) > 2 && idleSeconds() < 0.6 {
            stopSaver()                         // any key, mouse move, click or scroll ends it
        }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        buildWindows()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [weak self] _ in self?.buildWindows() }
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "🎄"
        let menu = NSMenu()
        menu.autoenablesItems = false
        func toggle(_ title: String, _ key: String) {
            let it = NSMenuItem(title: label(key), action: #selector(toggled(_:)), keyEquivalent: "")
            it.target = self; it.representedObject = key; it.state = Prefs.flag(key) ? .on : .off
            menu.addItem(it)
        }
        toggle("", "master")
        menu.addItem(.separator())
        toggle("", "snow")
        toggle("", "ornaments")
        toggle("", "santa")
        toggle("", "saver")
        let ss = NSMenuItem(title: "Screensaver settings", action: nil, keyEquivalent: "")
        ss.submenu = saverMenu; menu.addItem(ss)
        buildSaverMenu()
        menu.addItem(.separator())
        toggle("", "hang")
        toggle("", "hangAuto")
        toggle("", "hangHover")
        toggle("", "hangSing")
        if #available(macOS 13.0, *), Bundle.main.bundleURL.pathExtension == "app" {      // only when run as an installed app
            let it = NSMenuItem(title: loginTitle(), action: #selector(toggleLogin(_:)), keyEquivalent: "")
            it.target = self; it.state = loginOn() ? .on : .off
            menu.addItem(it)
        }
        menu.addItem(.separator())
        let sing = NSMenuItem(title: "Make hanging Santa sing now", action: #selector(hangSingNow), keyEquivalent: "j")
        sing.target = self; menu.addItem(sing)
        let now = NSMenuItem(title: "Remind me to drink water now", action: #selector(remind), keyEquivalent: "w")
        now.target = self; menu.addItem(now)
        let sv = NSMenuItem(title: "Start screensaver now", action: #selector(startSaver), keyEquivalent: "s")
        sv.target = self; menu.addItem(sv)
        let plow = NSMenuItem(title: "Call snowplow now", action: #selector(callPlow), keyEquivalent: "p")
        plow.target = self; menu.addItem(plow)
        menu.addItem(.separator())
        let upd = NSMenuItem(title: "Check for updates…  (version \(Updater.current))", action: #selector(checkUpdates), keyEquivalent: "")
        upd.target = self; menu.addItem(upd)
        menu.addItem(NSMenuItem(title: "Quit Christmas Desktop", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        statusItem.menu = menu
        statusItem.button?.title = Prefs.master ? "🎄" : "🎄̶"
        NotificationCenter.default.addObserver(forName: .waterSnooze, object: nil, queue: .main) { _ in
            self.nextWater = Date().addingTimeInterval(AppDelegate.waterInterval)        // "Later" = ask again in 30 min
        }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in self.saverCheck() }
        // water reminder: every 30 minutes, first one 30 minutes after launch (never right at start-up)
        Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { _ in
            if Date() >= self.nextWater { self.remind() }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 30) { Updater.check(manual: false) }               // auto-update:
        Timer.scheduledTimer(withTimeInterval: 3 * 60 * 60, repeats: true) { _ in Updater.check(manual: false) }  // at launch + every 3 h
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { self.hangSingNow() }   // hanging Santa says hello with a song
    }

    @objc func hangSingNow() { if Prefs.master && Prefs.hang { NotificationCenter.default.post(name: .hangSing, object: nil) } }
    @objc func checkUpdates() { Updater.check(manual: true) }

    // ---------- Screensaver settings submenu ----------
    func buildSaverMenu() {
        let m = saverMenu; m.removeAllItems(); m.autoenablesItems = false
        let custom = SaverPics.isCustom, count = SaverPics.urls.count
        let def = NSMenuItem(title: "Christmas picture (default)", action: #selector(useDefaultPic), keyEquivalent: "")
        def.target = self; def.state = custom ? .off : .on; m.addItem(def)
        let own = NSMenuItem(title: custom ? "My own picture\(count > 1 ? "s (\(count), slideshow)" : "") – change…" : "Choose my own picture(s)…",
                             action: #selector(chooseOwnPics), keyEquivalent: "")
        own.target = self; own.state = custom ? .on : .off; m.addItem(own)
        m.addItem(.separator())
        let head = NSMenuItem(title: "Start after", action: nil, keyEquivalent: ""); head.isEnabled = false; m.addItem(head)
        for mins in [1, 2, 5, 10, 15, 30] {
            let it = NSMenuItem(title: "   \(mins) minute\(mins == 1 ? "" : "s") idle", action: #selector(setIdle(_:)), keyEquivalent: "")
            it.target = self; it.tag = mins; it.state = Int(AppDelegate.idleMinutes) == mins ? .on : .off; m.addItem(it)
        }
        m.addItem(.separator())
        let orn = NSMenuItem(title: label("saverOrn"), action: #selector(toggled(_:)), keyEquivalent: "")
        orn.target = self; orn.representedObject = "saverOrn"; orn.state = Prefs.saverOrn ? .on : .off; m.addItem(orn)
        m.addItem(.separator())
        let pv = NSMenuItem(title: "Preview screensaver", action: #selector(startSaver), keyEquivalent: "")
        pv.target = self; m.addItem(pv)
    }
    func refreshSaverLabels() {
        buildSaverMenu()
        if let it = statusItem.menu?.items.first(where: { ($0.representedObject as? String) == "saver" }) { it.title = label("saver") }
    }
    @objc func useDefaultPic() { SaverPics.clear(); refreshSaverLabels() }
    @objc func chooseOwnPics() { _ = SaverPics.choose(); refreshSaverLabels() }
    @objc func setIdle(_ item: NSMenuItem) { UserDefaults.standard.set(Double(item.tag), forKey: "saverIdle"); refreshSaverLabels() }
    @objc func callPlow() { NotificationCenter.default.post(name: .callPlow, object: nil) }
    static let waterInterval: TimeInterval = 30 * 60                                  // Santa water reminder: every 30 min
    var nextWater = Date().addingTimeInterval(AppDelegate.waterInterval)
    @objc func remind() {
        nextWater = Date().addingTimeInterval(AppDelegate.waterInterval)                // every visit restarts the 30-min countdown
        if Prefs.master && Prefs.santa && saverWindows.isEmpty { NotificationCenter.default.post(name: .waterReminder, object: nil) }
    }

    func loginOn() -> Bool { if #available(macOS 13.0, *) { return SMAppService.mainApp.status == .enabled }; return false }
    func loginTitle() -> String { "Start at login:  \(loginOn() ? "ON" : "OFF")" }
    @objc func toggleLogin(_ item: NSMenuItem) {
        if #available(macOS 13.0, *) {
            do { if loginOn() { try SMAppService.mainApp.unregister() } else { try SMAppService.mainApp.register() } }
            catch { NSLog("login item error: \(error)") }
        }
        item.title = loginTitle(); item.state = loginOn() ? .on : .off
    }

    func label(_ key: String) -> String {
        let names = ["master": "Christmas effects", "snow": "Snow & snowplow",
                     "ornaments": "Hanging balloons & stars", "santa": "Santa water reminders (every 30 min)",
                     "saver": "Screensaver (after \(Int(AppDelegate.idleMinutes)) min idle)",
                     "hang": "Hanging Santa on rope (top-right)", "hangAuto": "     Swing automatically", "hangHover": "     Swing when mouse touches him",
                     "hangSing": "     Santa sings Jingle Bells (sound)", "saverOrn": "Ornaments on screensaver"]
        return "\(names[key] ?? key):  \(Prefs.flag(key) ? "ON" : "OFF")"
    }

    @objc func toggled(_ item: NSMenuItem) {
        guard let key = item.representedObject as? String else { return }
        let v = !Prefs.flag(key)
        Prefs.set(key, v); item.state = v ? .on : .off; item.title = label(key)
        NotificationCenter.default.post(name: .prefsChanged, object: nil)
        if key == "hang" && v { DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.hangSingNow() } }
        if key == "master" {
            windows.forEach { v ? $0.orderFrontRegardless() : $0.orderOut(nil) }
            statusItem.button?.title = v ? "🎄" : "🎄̶"
        }
    }

    func buildWindows() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { screen in
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.hasShadow = false
            w.ignoresMouseEvents = true                       // clicks pass through
            w.level = .statusBar                              // above menu bar & Dock
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
            w.contentView = FestiveView(screen: screen)
            w.setFrame(screen.frame, display: true)
            if Prefs.master { w.orderFrontRegardless() }
            return w
        }
    }
}

if CommandLine.arguments.contains("--snapsaver") {
    _ = NSApplication.shared
    let v = FestiveView(screen: NSScreen.screens[0], saver: true)
    v.setFrameSize(NSSize(width: 1672, height: 941)); v.layoutSaver()
    let out = NSTemporaryDirectory() + "saver.png"
    v.heights = Array(repeating: 0, count: 1672 / 4 + 2)
    for _ in 0..<600 { v.tick(1/60) }
    for i in v.ornaments.indices { v.ornaments[i].angle = 0.25 }
    v.plowActive = true; v.plowX = 900; v.pushed = 5000
    for c in v.heights.indices { v.heights[c] = CGFloat(c) * 4 >= 900 - 120 ? v.heights[c] : 0 }
    let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
    v.cacheDisplay(in: v.bounds, to: rep)
    try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
    exit(0)
}
if CommandLine.arguments.contains("--snap") {
    _ = NSApplication.shared
    let v = FestiveView(screen: NSScreen.screens[0])
    v.frame = NSRect(x: 0, y: 0, width: 900, height: 420)
    let keepOrn = v.ornaments.filter { $0.x < 880 }
    v.ornaments = []
    let outDir = NSTemporaryDirectory()
    func shot(_ name: String) {
        let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds)!
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outDir + name))
    }
    v.heights = (0..<230).map { 7 + 3 * sin(CGFloat($0) * 0.3) }
    for i in v.flakes.indices { v.flakes[i].y = CGFloat.random(in: 150...400); v.flakes[i].x = CGFloat.random(in: 0...900) }
    v.ornaments = keepOrn; for i in v.ornaments.indices { v.ornaments[i].angle = 0.1 }; v.flakes = []; shot("orn.png"); v.ornaments = []
    shot("pile.png")
    v.plowActive = true; v.plowX = 560; v.pushed = 6000
    for c in v.heights.indices where CGFloat(c) * v.colW >= 560 - 112 { v.heights[c] = 0 }
    shot("plow.png")
    v.plowActive = false; v.santaActive = true; v.santaT = 5; v.amp = 0; v.raise = 1; v.yaw = 0; v.santaX = 300
    v.phase = .ask; v.phaseT = 1; v.mood = 0; shot("ask.png")
    v.phase = .sad; v.phaseT = 1; v.mood = 2; v.raise = 0; shot("sad_s.png")
    v.phase = .happy; v.phaseT = 1; v.mood = 1; v.raise = 1; shot("happy.png")
    v.phase = .walkIn; v.mood = 0; v.raise = 0; v.amp = 1; v.yaw = 1; v.santaFacing = 1
    for (i, tt) in [CGFloat(0.0), 0.11, 0.22, 0.33].enumerated() { v.santaT = tt; shot("walk\(i).png") }
    v.santaFacing = -1; v.santaT = 0.2; shot("walkL.png")
    v.yaw = 0.5; v.santaFacing = 1; shot("turn.png")
    exit(0)
}
let app = NSApplication.shared
app.setActivationPolicy(.accessory)   // no Dock icon
let delegate = AppDelegate()
app.delegate = delegate
app.run()
