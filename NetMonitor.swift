import ImageIO
import Cocoa
import Network
import SystemConfiguration
import Darwin
import QuartzCore

struct InterfaceInfo {
    var addresses: [String] = []
    var up = false
}
func interfaces() -> [String: InterfaceInfo] {
    var result: [String: InterfaceInfo] = [:]
    var head: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&head) == 0, let first = head else { return result }
    defer { freeifaddrs(first) }
    var cursor: UnsafeMutablePointer<ifaddrs>? = first
    while let p = cursor {
        let item = p.pointee; cursor = item.ifa_next
        let name = String(cString: item.ifa_name)
        var entry = result[name] ?? InterfaceInfo()
        entry.up = (item.ifa_flags & UInt32(IFF_UP)) != 0 && (item.ifa_flags & UInt32(IFF_RUNNING)) != 0
        if let addr = item.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) || addr.pointee.sa_family == UInt8(AF_INET6) {
            var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
            if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &buf, socklen_t(buf.count), nil, 0, NI_NUMERICHOST) == 0 {
                entry.addresses.append(String(cString: buf))
            }
        }
        result[name] = entry
    }
    return result
}
func command(_ path: String, _ args: [String]) -> String {
    let p = Process(); p.executableURL = URL(fileURLWithPath: path); p.arguments = args
    let pipe = Pipe(); p.standardOutput = pipe; p.standardError = FileHandle.nullDevice
    do { try p.run() } catch { return "" }
    let data = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
    return String(data: data, encoding: .utf8) ?? ""
}
func routeValue(_ route: String, _ key: String) -> String? {
    for line in route.components(separatedBy: .newlines) {
        let s = line.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix(key + ":") { return s.dropFirst(key.count + 1).trimmingCharacters(in: .whitespaces) }
    }
    return nil
}
func counters() -> [String: (UInt64, UInt64)] {
    let lines = command("/usr/sbin/netstat", ["-ibn"]).split(separator: "\n")
    guard let first = lines.first else { return [:] }
    let header = first.split(whereSeparator: { $0.isWhitespace })
    guard let input = header.firstIndex(of: "Ibytes"), let output = header.firstIndex(of: "Obytes") else { return [:] }
    var result: [String: (UInt64, UInt64)] = [:]
    for line in lines.dropFirst() {
        let parts = line.split(whereSeparator: { $0.isWhitespace })
        guard parts.count > max(2, max(input, output)), parts[2].hasPrefix("<Link#"), let a = UInt64(parts[input]), let b = UInt64(parts[output]) else { continue }
        result[String(parts[0]).replacingOccurrences(of: "*", with: "")] = (a, b)
    }
    return result
}
func bytes(_ n: Double, rate: Bool = false) -> String {
    let units = ["B", "KB", "MB", "GB", "TB"]
    var x = max(0,n); var i = 0
    while x >= 1024 && i < units.count-1 { x /= 1024; i += 1 }
    return String(format: i == 0 ? "%.0f %@%@" : "%.2f %@%@", x, units[i], rate ? "/s" : "")
}
func proxyDescription() -> String {
    guard let p = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return "未知" }
    let names = [("HTTPEnable","HTTP"), ("HTTPSEnable","HTTPS"), ("SOCKSEnable","SOCKS"), ("ProxyAutoConfigEnable","PAC"), ("ProxyAutoDiscoveryEnable","自动发现")]
    let enabled = names.compactMap { key, name in (p[key] as? NSNumber)?.boolValue == true ? name : nil }
    return enabled.isEmpty ? "系统未启用" : enabled.joined(separator: " / ")
}
final class Graph: NSView {
    var down: [Double] = []; var up: [Double] = []
    var downColor: NSColor = NSColor(calibratedRed: 0.12, green: 0.58, blue: 0.30, alpha: 1)
    var upColor: NSColor = NSColor(calibratedRed: 0.43, green: 0.26, blue: 0.70, alpha: 1)
    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor.quaternaryLabelColor.withAlphaComponent(0.28).setStroke()
        let grid = NSBezierPath()
        for k in 1...3 { let y = bounds.height * CGFloat(k) / 4; grid.move(to: NSPoint(x: 0, y: y)); grid.line(to: NSPoint(x: bounds.width, y: y)) }
        grid.lineWidth = 0.5; grid.stroke()
        let peak = max(1024, (down + up).max() ?? 0)
        for (values, color) in [(down, downColor), (up, upColor)] {
            guard values.count > 1 else { continue }
            let line = NSBezierPath(); line.lineWidth = 1.8; line.lineCapStyle = .round; line.lineJoinStyle = .round
            let fill = NSBezierPath()
            var firstX: CGFloat = 0; var lastX: CGFloat = 0
            for (i, v) in values.enumerated() {
                let point = NSPoint(x: bounds.width * CGFloat(i) / CGFloat(max(59, values.count-1)), y: 2 + (bounds.height-4) * CGFloat(v / peak))
                if i == 0 { firstX = point.x; line.move(to: point); fill.move(to: NSPoint(x: point.x, y: 0)); fill.line(to: point) }
                else { line.line(to: point); fill.line(to: point) }
                lastX = point.x
            }
            fill.line(to: NSPoint(x: lastX, y: 0)); fill.line(to: NSPoint(x: firstX, y: 0)); fill.close()
            if let grad = NSGradient(starting: color.withAlphaComponent(0.24), ending: color.withAlphaComponent(0.0)) {
                grad.draw(in: fill, angle: -90)
            }
            color.setStroke(); line.stroke()
        }
    }
}
final class FeatheredGlassView: NSView {
    private let effectView = NSVisualEffectView()
    private let tintView = NSView()
    private var lastKey = ""
    var feather: CGFloat = 24
    var cornerRadius: CGFloat = 25
    var topRGB: (CGFloat, CGFloat, CGFloat) = (0.97, 0.95, 1.00)
    var botRGB: (CGFloat, CGFloat, CGFloat) = (0.86, 0.80, 0.99)
    var rimRGB: (CGFloat, CGFloat, CGFloat) = (1.00, 0.99, 1.00)
    var coreAlpha: CGFloat = 0.68
    var rimStrength: CGFloat = 0.22

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        effectView.material = .popover
        effectView.blendingMode = .behindWindow
        effectView.state = .active
        effectView.autoresizingMask = [.width, .height]
        effectView.frame = bounds
        addSubview(effectView)
        tintView.wantsLayer = true
        tintView.layer?.contentsGravity = .resize
        tintView.autoresizingMask = [.width, .height]
        tintView.frame = bounds
        addSubview(tintView)
    }
    required init?(coder: NSCoder) { fatalError() }

    override func layout() {
        super.layout()
        effectView.frame = bounds
        tintView.frame = bounds
        rebuildIfNeeded()
    }

    func updateStyle(feather: CGFloat, cornerRadius: CGFloat, topRGB: (CGFloat, CGFloat, CGFloat), botRGB: (CGFloat, CGFloat, CGFloat), rimRGB: (CGFloat, CGFloat, CGFloat), coreAlpha: CGFloat = 0.68, rimStrength: CGFloat = 0.22) {
        self.feather = feather; self.cornerRadius = cornerRadius
        self.topRGB = topRGB; self.botRGB = botRGB; self.rimRGB = rimRGB
        self.coreAlpha = coreAlpha; self.rimStrength = rimStrength
        rebuildIfNeeded()
    }

    private func rebuildIfNeeded() {
        let bw = bounds.width, bh = bounds.height
        guard bw >= 2, bh >= 2 else { return }
        let scale = min(2.0, max(1.0, window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0))
        let pw = max(2, Int(ceil(bw * scale)))
        let ph = max(2, Int(ceil(bh * scale)))
        let key = "\(pw)x\(ph)_\(Int(feather))_\(Int(cornerRadius))_\(Int(topRGB.0*100))_\(Int(botRGB.0*100))_\(Int(botRGB.2*100))_\(Int(rimRGB.0*100))_\(Int(rimRGB.1*100))_\(Int(rimStrength*100))"
        guard key != lastKey else { return }
        lastKey = key

        var maskBuf = [UInt8](repeating: 0, count: pw * ph * 4)
        var tintBuf = [UInt8](repeating: 0, count: pw * ph * 4)
        let cx = Double(pw) * 0.5
        let cy = Double(ph) * 0.5
        let f = max(1.0, Double(feather * scale))
        let r = max(0.0, min(Double(cornerRadius * scale), min(cx - f, cy - f)))
        let halfW = max(0.0, cx - f - r)
        let halfH = max(0.0, cy - f - r)
        let invH = ph > 1 ? 1.0 / Double(ph - 1) : 0.0

        for y in 0..<ph {
            let ny = Double(y) * invH
            let dy = max(0.0, abs(Double(y) + 0.5 - cy) - halfH)
            let br = Double(topRGB.0) * (1.0 - ny) + Double(botRGB.0) * ny
            let bg = Double(topRGB.1) * (1.0 - ny) + Double(botRGB.1) * ny
            let bb = Double(topRGB.2) * (1.0 - ny) + Double(botRGB.2) * ny

            for x in 0..<pw {
                let dx = max(0.0, abs(Double(x) + 0.5 - cx) - halfW)
                let dist = max(0.0, sqrt(dx * dx + dy * dy) - r)
                if dist >= f { continue }
                let idx = (y * pw + x) * 4
                let u = 1.0 - dist / f
                let s = u * u * (3.0 - 2.0 * u)
                let glassA = pow(s, 1.85)
                let tintFade = pow(s, 1.35)

                let ma = UInt8(max(0, min(255, Int(round(glassA * 255.0)))))
                maskBuf[idx] = ma; maskBuf[idx + 1] = ma; maskBuf[idx + 2] = ma; maskBuf[idx + 3] = ma

                let rimDist = (u - 0.80) / 0.18
                let rim = exp(-rimDist * rimDist) * Double(rimStrength)
                let a = min(1.0, (Double(coreAlpha) + rim * 0.28) * tintFade)
                let cr = min(1.0, br * (1.0 - rim) + Double(rimRGB.0) * rim)
                let cg = min(1.0, bg * (1.0 - rim) + Double(rimRGB.1) * rim)
                let cb = min(1.0, bb * (1.0 - rim) + Double(rimRGB.2) * rim)

                tintBuf[idx]     = UInt8(max(0, min(255, Int(round(cr * a * 255.0)))))
                tintBuf[idx + 1] = UInt8(max(0, min(255, Int(round(cg * a * 255.0)))))
                tintBuf[idx + 2] = UInt8(max(0, min(255, Int(round(cb * a * 255.0)))))
                tintBuf[idx + 3] = UInt8(max(0, min(255, Int(round(a * 255.0)))))
            }
        }

        let cs = CGColorSpaceCreateDeviceRGB()
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue).rawValue
        if let mCtx = CGContext(data: &maskBuf, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4, space: cs, bitmapInfo: info),
           let mImg = mCtx.makeImage() {
            let maskNS = NSImage(cgImage: mImg, size: bounds.size)
            maskNS.isTemplate = false
            effectView.maskImage = maskNS
        }
        if let tCtx = CGContext(data: &tintBuf, width: pw, height: ph, bitsPerComponent: 8, bytesPerRow: pw * 4, space: cs, bitmapInfo: info),
           let tImg = tCtx.makeImage() {
            CATransaction.begin(); CATransaction.setDisableActions(true)
            tintView.layer?.contentsScale = scale
            tintView.layer?.contents = tImg
            CATransaction.commit()
        }
    }
}
final class AnimatedFairyView: NSView {
    private let rigLayer = CALayer()
    private let wingPlane = CALayer()
    private let leftWingLayer = CALayer()
    private let rightWingLayer = CALayer()
    private let bodyLayer = CALayer()
    private let bodyMask = CAShapeLayer()
    private let smileLayer = CALayer()
    private let leftSmileEye = CALayer()
    private let rightSmileEye = CALayer()
    // Artwork uses top-left pixel coordinates on the original 698 × 242 canvas.
    // The new wing has a complete outline; its narrow root stays behind the arms.
    private static let artworkSize = CGSize(width: 698, height: 242)
    private static let wingCrop = CGRect(x: 90, y: 50, width: 1410, height: 820)
    private static let wingAnchor = CGPoint(x: 1398.0 / 1410.0, y: 1.0 - 698.0 / 820.0)
    private static let leftRoot = CGPoint(x: 358, y: 202)
    private static let rightRoot = CGPoint(x: 449, y: 202)
    private var bodyOpenImg: CGImage?
    private var bodyHalfImg: CGImage?
    private var bodyBlinkImg: CGImage?
    private var blinkTimer: Timer?
    private var smileTimer: Timer?
    private var blinkToken = 0
    private var expressionMotionEnabled = false
    private var isSmiling = false
    private let portrait = CALayer()
    private let gestureLayer = CALayer()
    private var spiritID = "butterfly"
    private lazy var catFrames = ["A", "B", "C", "D"].compactMap { Self.loadCGImage("CatEar" + $0) }
    private struct Clip: Decodable {
        let sequence: [Int]
        let holds: [Double]
        let count: Int
    }
    private static let clips: [String: Clip] = {
        guard let url = Bundle.main.url(forResource: "clips", withExtension: "json", subdirectory: "Motion"),
              let data = try? Data(contentsOf: url) else { return [:] }
        return (try? JSONDecoder().decode([String: Clip].self, from: data)) ?? [:]
    }()
    private var poses: [CGImage] = []
    private var nextGesture = Date.distantFuture
    private var hoverTimer: Timer?
    private var hoverArea: NSTrackingArea?
    private var gestureEnabled = false
    private var previousGesture = Date.distantPast

    private func restorePortrait() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        gestureLayer.isHidden = true
        let butterfly = spiritID == "butterfly"
        portrait.isHidden = butterfly
        bodyLayer.isHidden = !butterfly
        wingPlane.isHidden = !butterfly
    }

    func showSpirit(_ id: String, name: String) {
        guard spiritID != id || poses.isEmpty else { return }
        spiritID = id
        needsLayout = true
        currentTempo = ""
        previousGesture = .distantPast
        nextGesture = Date().addingTimeInterval(1)
        hoverTimer?.invalidate()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        gestureLayer.removeAllAnimations()
        portrait.removeAllAnimations()
        poses = (0..<(Self.clips[id]?.count ?? 0)).compactMap { index in
            guard let url = Bundle.main.url(forResource: "\(id)-\(index)", withExtension: "png", subdirectory: "Motion"),
                  let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            return CGImageSourceCreateImageAtIndex(source, 0, nil)
        }
        let idle = Self.clips[id]?.sequence.first ?? 0
        portrait.contents = poses.indices.contains(idle) ? poses[idle] : Self.loadCGImage(id)
        restorePortrait()
        CATransaction.commit()
        setAccessibilityLabel(name + "，展开或收起监控面板")
    }

    private func playGesture() {
        guard gestureEnabled, window?.isVisible == true,
              Date().timeIntervalSince(previousGesture) > 4,
              let clip = Self.clips[spiritID], poses.count == clip.count else { return }
        let duration = clip.holds.reduce(0, +)
        let animation = CAKeyframeAnimation(keyPath: "contents")
        animation.values = clip.sequence.map { poses[$0] } + [poses[clip.sequence[0]]]
        var elapsed = 0.0
        animation.keyTimes = [NSNumber(value: 0)] + clip.holds.map { hold in
            elapsed += hold
            return NSNumber(value: elapsed / duration)
        }
        animation.duration = duration
        animation.calculationMode = .discrete
        previousGesture = Date()
        nextGesture = Date().addingTimeInterval(duration + Double.random(in: 15...34))
        let started = previousGesture
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        // Keep a real image on the layer before the first frame and after CA removes the clip.
        gestureLayer.contents = poses[clip.sequence.last!]
        CATransaction.setCompletionBlock { [weak self] in
            guard let self = self, self.previousGesture == started else { return }
            self.restorePortrait()
        }
        portrait.isHidden = true
        gestureLayer.isHidden = false
        wingPlane.isHidden = true
        bodyLayer.isHidden = true
        gestureLayer.add(animation, forKey: "gesture")
        CATransaction.commit()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area = hoverArea { removeTrackingArea(area) }
        let area = NSTrackingArea(rect: .zero, options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }
    override func mouseEntered(with event: NSEvent) {
        hoverTimer?.invalidate()
        hoverTimer = Timer.scheduledTimer(withTimeInterval: 0.45, repeats: false) { [weak self] _ in self?.playGesture() }
    }
    override func mouseExited(with event: NSEvent) { hoverTimer?.invalidate() }
    private var currentTempo = ""
    private var isSleeping = false
    private var downPoint: NSPoint = .zero
    private var didDrag = false
    var onClick: (() -> Void)?

    private static func loadCGImage(_ name: String) -> CGImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "png"),
              let img = NSImage(contentsOf: url) else { return nil }
        return img.cgImage(forProposedRect: nil, context: nil, hints: nil)
    }

    private static func eyePatchMask() -> CGImage? {
        // Feather the edges of the original smile's skin patches into this face.
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let edge = min(x, y, side - 1 - x, side - 1 - y)
                let t = min(1.0, Double(edge) / 12.0)
                let alpha = UInt8((t * t * (3 - 2 * t) * 255).rounded())
                for channel in 0..<4 { pixels[(y * side + x) * 4 + channel] = alpha }
            }
        }
        return pixels.withUnsafeMutableBytes { buffer in
            CGContext(data: buffer.baseAddress, width: side, height: side,
                      bitsPerComponent: 8, bytesPerRow: side * 4, space: CGColorSpaceCreateDeviceRGB(),
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        rigLayer.masksToBounds = false
        leftWingLayer.masksToBounds = false
        rightWingLayer.masksToBounds = false
        bodyLayer.masksToBounds = false

        let scale = NSScreen.main?.backingScaleFactor ?? 2.0
        // Flatten all 3D wing motion into one surface behind the character.
        // Sibling ordering alone does not constrain the wings' animated Z depth.
        wingPlane.shouldRasterize = true
        wingPlane.rasterizationScale = scale
        wingPlane.zPosition = -1
        bodyLayer.zPosition = 1
        for l in [leftWingLayer, rightWingLayer, bodyLayer] {
            l.contentsGravity = .resizeAspect
            l.contentsScale = scale
            l.magnificationFilter = .trilinear
            l.minificationFilter = .trilinear
        }

        let completeWing = Self.loadCGImage("WingComplete")?.cropping(to: Self.wingCrop)
        leftWingLayer.contents = completeWing
        // Mirror the artwork inside a wrapper, keeping the flap pivot stationary.
        let mirroredWing = CALayer()
        mirroredWing.contents = completeWing
        mirroredWing.contentsGravity = .resizeAspect
        mirroredWing.contentsScale = scale
        mirroredWing.minificationFilter = .trilinear
        mirroredWing.magnificationFilter = .trilinear
        mirroredWing.transform = CATransform3DMakeScale(-1, 1, 1)
        rightWingLayer.contents = nil
        rightWingLayer.addSublayer(mirroredWing)
        bodyOpenImg = Self.loadCGImage("FairyBody") ?? Self.loadCGImage("Fairy")
        bodyHalfImg = Self.loadCGImage("FairyBodyHalf") ?? bodyOpenImg
        bodyBlinkImg = Self.loadCGImage("FairyBodyBlink") ?? bodyOpenImg
        bodyLayer.contents = bodyOpenImg

        // Reuse the exact curved, happy eyes from the original illustration.
        let originalSmile = Self.loadCGImage("Fairy")
        let eyeMask = Self.eyePatchMask()
        for (eye, crop) in [(leftSmileEye, CGRect(x: 237, y: 119, width: 43, height: 28)),
                            (rightSmileEye, CGRect(x: 294, y: 99, width: 34, height: 29))] {
            eye.contents = originalSmile?.cropping(to: crop)
            eye.contentsGravity = .resize
            eye.contentsScale = scale
            eye.minificationFilter = .trilinear
            let mask = CALayer(); mask.contents = eyeMask
            eye.mask = mask
            smileLayer.addSublayer(eye)
        }
        smileLayer.isHidden = true
        bodyLayer.addSublayer(smileLayer)

        leftWingLayer.anchorPoint = Self.wingAnchor
        rightWingLayer.anchorPoint = CGPoint(x: 1 - Self.wingAnchor.x, y: Self.wingAnchor.y)
        bodyLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        bodyMask.fillColor = NSColor.white.cgColor
        bodyLayer.mask = bodyMask
        rigLayer.anchorPoint = CGPoint(x: 0.5, y: 0.5)

        wingPlane.addSublayer(leftWingLayer)
        wingPlane.addSublayer(rightWingLayer)
        rigLayer.addSublayer(wingPlane)
        rigLayer.addSublayer(bodyLayer)
        portrait.contentsGravity = .resizeAspect
        portrait.isHidden = true
        rigLayer.addSublayer(portrait)
        gestureLayer.contentsGravity = .resizeAspect
        gestureLayer.isHidden = true
        rigLayer.addSublayer(gestureLayer)
        layer?.addSublayer(rigLayer)

        toolTip = "点击仙子展开或收起，拖动可移动浮窗"
        setAccessibilityRole(.button)
        setAccessibilityLabel("蝶灵，展开或收起监控面板")
    }
    required init?(coder: NSCoder) { fatalError() }

    deinit { blinkTimer?.invalidate(); smileTimer?.invalidate() }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func layout() {
        super.layout()
        CATransaction.begin(); CATransaction.setDisableActions(true)
        let fit = min(bounds.width / Self.artworkSize.width, bounds.height / Self.artworkSize.height)
        let canvas = CGSize(width: Self.artworkSize.width * fit, height: Self.artworkSize.height * fit)
        rigLayer.bounds = CGRect(origin: .zero, size: canvas)
        rigLayer.position = CGPoint(x: bounds.midX, y: canvas.height / 2)
        // Optical sizing uses visible fur, fins and petals, anchored at the paws.
        // Keep the same scale throughout a clip so crouching never inflates the pet.
        let visibleHeight: CGFloat
        switch spiritID {
        case "butterfly": visibleHeight = 246
        case "peony": visibleHeight = 292
        case "rooster": visibleHeight = 311
        case "cloud-bunny", "moon-cat": visibleHeight = 302
        case "cloud-alpaca": visibleHeight = 296
        default: visibleHeight = 312
        }
        let spriteScale = min(bounds.height / visibleHeight, bounds.width / 420)
        let spriteSize = CGSize(width: 420 * spriteScale, height: 320 * spriteScale)
        let spriteFrame = CGRect(x: canvas.width / 2 - spriteSize.width / 2, y: 0,
                                 width: spriteSize.width, height: spriteSize.height)
        portrait.frame = spriteFrame
        gestureLayer.frame = spriteFrame
        wingPlane.frame = rigLayer.bounds
        for (wing, root, width) in [(leftWingLayer, Self.leftRoot, CGFloat(338)),
                                    (rightWingLayer, Self.rightRoot, CGFloat(244))] {
            wing.bounds = CGRect(x: 0, y: 0, width: width * fit,
                                 height: width * Self.wingCrop.height / Self.wingCrop.width * fit)
            wing.position = CGPoint(x: root.x * fit, y: (Self.artworkSize.height - root.y) * fit)
        }
        rightWingLayer.sublayers?.first?.bounds = rightWingLayer.bounds
        rightWingLayer.sublayers?.first?.position = CGPoint(x: rightWingLayer.bounds.midX, y: rightWingLayer.bounds.midY)
        bodyLayer.bounds = rigLayer.bounds
        bodyLayer.position = CGPoint(x: canvas.width / 2, y: canvas.height / 2)
        smileLayer.frame = bodyLayer.bounds
        for (eye, rect) in [(leftSmileEye, CGRect(x: 367, y: 143, width: 52, height: 34)),
                            (rightSmileEye, CGRect(x: 439, y: 123, width: 41, height: 35))] {
            eye.frame = CGRect(x: rect.minX * fit,
                               y: (Self.artworkSize.height - rect.maxY) * fit,
                               width: rect.width * fit, height: rect.height * fit)
            eye.mask?.frame = eye.bounds
        }
        // Remove the wedge of the old static wing beside the left ear. The same
        // contour applies to every expression so blinking cannot reveal it again.
        let contour = CGMutablePath()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: x * fit, y: (Self.artworkSize.height - y) * fit)
        }
        contour.move(to: point(0, 0))
        contour.addLine(to: point(698, 0)); contour.addLine(to: point(698, 242))
        contour.addLine(to: point(0, 242)); contour.addLine(to: point(0, 211))
        contour.addLine(to: point(255, 211))
        contour.addCurve(to: point(291, 193), control1: point(270, 211), control2: point(285, 202))
        contour.addLine(to: point(298, 188)); contour.addLine(to: point(288, 177))
        contour.addLine(to: point(286, 163)); contour.addLine(to: point(270, 150))
        contour.addLine(to: point(0, 150)); contour.closeSubpath()
        bodyMask.frame = bodyLayer.bounds
        bodyMask.path = contour
        CATransaction.commit()
    }

    private func wingTransform(rotZDeg: CGFloat, rotYDeg: CGFloat) -> CATransform3D {
        var t = CATransform3DIdentity
        t.m34 = -1.0 / 520.0
        t = CATransform3DRotate(t, rotYDeg * .pi / 180.0, 0, 1, 0)
        t = CATransform3DRotate(t, rotZDeg * .pi / 180.0, 0, 0, 1)
        return t
    }

    func updateAnimation(online: Bool?, hasTunnel: Bool, highTraffic: Bool, accent: NSColor, visible: Bool) {
        let offline = (online == false)
        alphaValue = offline ? 0.58 : 1.0

        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        gestureEnabled = visible && !reduceMotion && !offline
        if !gestureEnabled { gestureLayer.removeAnimation(forKey: "gesture") }
        if gestureLayer.animation(forKey: "gesture") == nil {
            restorePortrait()
            if Date() >= nextGesture { playGesture() }
        }
        let animateExpressions = visible && !reduceMotion && !offline && spiritID == "butterfly"
        if offline != isSleeping || animateExpressions != expressionMotionEnabled {
            isSleeping = offline
            expressionMotionEnabled = animateExpressions
            cancelExpressions()
            setBodyImage(offline ? bodyBlinkImg : bodyOpenImg)
            if animateExpressions {
                scheduleNextBlink()
                scheduleNextSmile(first: true)
            }
        }
        let tempoKey = (!visible || reduceMotion) ? "paused" : offline ? "slow" : highTraffic ? "fast" : "normal"
        if tempoKey != currentTempo {
            currentTempo = tempoKey
            leftWingLayer.removeAnimation(forKey: "wingFlap")
            rightWingLayer.removeAnimation(forKey: "wingFlap")
            rigLayer.removeAnimation(forKey: "breathe")

            portrait.removeAnimation(forKey: "earTwitch")
            if spiritID == "moon-cat", tempoKey != "paused", !offline,
               let open = portrait.contents, catFrames.count == 4 {
                let twitch = CAKeyframeAnimation(keyPath: "contents")
                twitch.values = [open, catFrames[0], catFrames[1], open, catFrames[2], catFrames[3], open, catFrames[2], open, open]
                twitch.keyTimes = [0, 0.02, 0.04, 0.06, 0.18, 0.20, 0.22, 0.67, 0.69, 1]
                twitch.calculationMode = .discrete
                twitch.duration = 4.8
                twitch.repeatCount = .infinity
                portrait.add(twitch, forKey: "earTwitch")
            }
            if tempoKey != "paused" {
                if spiritID == "butterfly" {
                    let dur: CFTimeInterval = tempoKey == "fast" ? 1.55 : tempoKey == "slow" ? 4.4 : 2.65
                    let ampZ: CGFloat = tempoKey == "fast" ? 5.5 : tempoKey == "slow" ? 2.0 : 4.0
                    let ampY: CGFloat = tempoKey == "fast" ? 22.0 : tempoKey == "slow" ? 9.0 : 17.0

                    let lAnim = CAKeyframeAnimation(keyPath: "transform")
                    lAnim.values = [
                        NSValue(caTransform3D: wingTransform(rotZDeg: 0, rotYDeg: 0)),
                        NSValue(caTransform3D: wingTransform(rotZDeg: -ampZ, rotYDeg: ampY)),
                        NSValue(caTransform3D: wingTransform(rotZDeg: ampZ * 0.45, rotYDeg: -ampY * 0.35)),
                        NSValue(caTransform3D: wingTransform(rotZDeg: -ampZ * 0.65, rotYDeg: ampY * 0.65)),
                        NSValue(caTransform3D: wingTransform(rotZDeg: 0, rotYDeg: 0))
                    ]
                    lAnim.keyTimes = [0.0, 0.24, 0.52, 0.76, 1.0]
                    lAnim.timingFunctions = (0..<4).map { _ in CAMediaTimingFunction(name: .easeInEaseOut) }
                    lAnim.duration = dur; lAnim.repeatCount = .infinity; lAnim.isRemovedOnCompletion = false
                    leftWingLayer.add(lAnim, forKey: "wingFlap")

                    let rAnim = CAKeyframeAnimation(keyPath: "transform")
                    rAnim.values = [
                        NSValue(caTransform3D: wingTransform(rotZDeg: 0, rotYDeg: 0)),
                        NSValue(caTransform3D: wingTransform(rotZDeg: ampZ, rotYDeg: -ampY)),
                        NSValue(caTransform3D: wingTransform(rotZDeg: -ampZ * 0.45, rotYDeg: ampY * 0.35)),
                        NSValue(caTransform3D: wingTransform(rotZDeg: ampZ * 0.65, rotYDeg: -ampY * 0.65)),
                        NSValue(caTransform3D: wingTransform(rotZDeg: 0, rotYDeg: 0))
                    ]
                    rAnim.keyTimes = lAnim.keyTimes
                    rAnim.timingFunctions = lAnim.timingFunctions
                    rAnim.duration = dur; rAnim.repeatCount = .infinity; rAnim.isRemovedOnCompletion = false
                    rightWingLayer.add(rAnim, forKey: "wingFlap")

                }
                let breathe = CABasicAnimation(keyPath: "transform.translation.y")
                breathe.fromValue = -1.2; breathe.toValue = 1.6
                breathe.duration = tempoKey == "fast" ? 2.0 : 3.2
                breathe.autoreverses = true; breathe.repeatCount = .infinity
                breathe.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                breathe.isRemovedOnCompletion = false
                rigLayer.add(breathe, forKey: "breathe")
            }
        }

        if online == true && hasTunnel && !reduceMotion && visible {
            rigLayer.shadowColor = accent.cgColor
            rigLayer.shadowRadius = 11
            rigLayer.shadowOffset = .zero
            if rigLayer.animation(forKey: "fairyGlow") == nil {
                rigLayer.shadowOpacity = 0.75
                let pulse = CABasicAnimation(keyPath: "shadowOpacity")
                pulse.fromValue = 0.22; pulse.toValue = 0.75; pulse.duration = 2.0
                pulse.autoreverses = true; pulse.repeatCount = .infinity; pulse.isRemovedOnCompletion = false
                rigLayer.add(pulse, forKey: "fairyGlow")
            }
        } else {
            rigLayer.removeAnimation(forKey: "fairyGlow")
            rigLayer.shadowOpacity = 0
        }
    }

    private func setBodyImage(_ img: CGImage?, smiling: Bool = false) {
        CATransaction.begin(); CATransaction.setDisableActions(true)
        bodyLayer.contents = img
        smileLayer.isHidden = !smiling
        CATransaction.commit()
    }

    private func cancelExpressions() {
        blinkTimer?.invalidate(); blinkTimer = nil
        smileTimer?.invalidate(); smileTimer = nil
        blinkToken += 1
        isSmiling = false
    }

    private func scheduleNextBlink() {
        blinkTimer?.invalidate()
        guard expressionMotionEnabled, !isSmiling else { return }
        let delay = Double.random(in: 2.6...5.4)
        blinkTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.performBlink(allowDouble: true)
        }
    }

    private func scheduleNextSmile(first: Bool = false) {
        smileTimer?.invalidate()
        guard expressionMotionEnabled else { return }
        let delay = first ? Double.random(in: 4.5...7.0) : Double.random(in: 9.0...15.0)
        smileTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.performSmile()
        }
    }

    func triggerCheerfulSmile() {
        guard spiritID == "butterfly", !isSleeping else { return }
        performSmile()
    }

    private func performSmile() {
        guard !isSleeping, window?.isVisible == true else { return }
        // Invalidate pending blink frames so they cannot replace the held smile.
        cancelExpressions()
        isSmiling = true
        let token = blinkToken
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        if reduceMotion {
            setBodyImage(bodyBlinkImg, smiling: true)
        } else {
            setBodyImage(bodyHalfImg)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.07) { [weak self] in
                guard let self = self, self.blinkToken == token, !self.isSleeping else { return }
                self.setBodyImage(self.bodyBlinkImg, smiling: true)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
            guard let self = self, self.blinkToken == token, !self.isSleeping else { return }
            self.setBodyImage(reduceMotion ? self.bodyOpenImg : self.bodyHalfImg)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.88) { [weak self] in
            guard let self = self, self.blinkToken == token, !self.isSleeping else { return }
            self.isSmiling = false
            self.setBodyImage(self.bodyOpenImg)
            self.scheduleNextBlink()
            self.scheduleNextSmile()
        }
    }

    private func performBlink(allowDouble: Bool) {
        guard !isSleeping, !isSmiling, expressionMotionEnabled else { return }
        blinkTimer?.invalidate()
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            scheduleNextBlink(); return
        }
        blinkToken += 1
        let token = blinkToken
        setBodyImage(bodyHalfImg)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.045) { [weak self] in
            guard let self = self, self.blinkToken == token, !self.isSleeping else { return }
            self.setBodyImage(self.bodyBlinkImg)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.135) { [weak self] in
            guard let self = self, self.blinkToken == token, !self.isSleeping else { return }
            self.setBodyImage(self.bodyHalfImg)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.180) { [weak self] in
            guard let self = self, self.blinkToken == token, !self.isSleeping else { return }
            self.setBodyImage(self.bodyOpenImg)
            if allowDouble && Double.random(in: 0...1) < 0.25 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in
                    guard let self = self, self.blinkToken == token, !self.isSleeping else { return }
                    self.performBlink(allowDouble: false)
                }
            } else {
                self.scheduleNextBlink()
            }
        }
    }

    override func mouseDown(with event: NSEvent) {
        downPoint = event.locationInWindow
        didDrag = false
    }
    override func mouseDragged(with event: NSEvent) {
        let p = event.locationInWindow
        if !didDrag && hypot(p.x - downPoint.x, p.y - downPoint.y) > 4 {
            didDrag = true
            window?.performDrag(with: event)
        }
    }
    override func mouseUp(with event: NSEvent) {
        if !didDrag {
            triggerCheerfulSmile()
            onClick?()
        }
    }
}
struct Snapshot {
    var infos: [String: InterfaceInfo]; var stats: [String: (UInt64,UInt64)]
    var route: String; var gateway: String; var dns: String; var proxy: String; var primary: String?
}
final class FairyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}
final class App: NSObject, NSApplicationDelegate {
    private let worker = DispatchQueue(label: "netmonitor.local")
    private let probeQueue = DispatchQueue(label: "netmonitor.probe")
    private let monitor = NWPathMonitor()
    private var statusItem: NSStatusItem!
    private var panel: NSPanel!
    private var fields: [String: NSTextField] = [:]
    private let graph = Graph()
    private var currentPath: NWPath?
    private var timer: Timer?; private var tick = 0; private var busy = false
    private var cachedRoute = ""; private var cachedDNS = ""; private var cachedPrimary: String?
    private var last: (name: String, rx: UInt64, tx: UInt64, time: TimeInterval)?
    private var totalRx: Double = 0; private var totalTx: Double = 0
    private var probeBusy = false; private var probeEnabled = false; private var probes: [Bool] = []
    private var publicBusy = false
    private var top = true; private var compact = true
    private var miniRoot: NSStackView!; private var fullRoot: NSStackView!
    private var miniLayout: (top: NSLayoutConstraint, constraints: [NSLayoutConstraint])!
    private var fullLayout: (top: NSLayoutConstraint, constraints: [NSLayoutConstraint])!
    private var spiritHeadroom: CGFloat = 0
    private var backdrop: FeatheredGlassView!; private var backdropTop: NSLayoutConstraint!
    private var fairyView: AnimatedFairyView!; private var fairyWidth: NSLayoutConstraint!; private var fairyHeight: NSLayoutConstraint!
    private var uploadCard: NSStackView?; private var uploadHeader: NSTextField?
    private var miniDown: NSTextField!; private var miniUp: NSTextField!; private var miniStatus: NSTextField!
    private var themeIndex = 0
    private var hasTunnel = false; private var onlineState: Bool?; private var currentDown = 0.0
    private let themeNames = ["蝶翼紫", "玫瑰粉", "牡丹暖白"]
    private let accents = [NSColor(calibratedRed: 0.43, green: 0.26, blue: 0.70, alpha: 1), NSColor(calibratedRed: 0.68, green: 0.24, blue: 0.41, alpha: 1), NSColor(calibratedRed: 0.55, green: 0.32, blue: 0.27, alpha: 1)]
    private let downGreen = NSColor(calibratedRed: 0.10, green: 0.56, blue: 0.28, alpha: 1)
    private let topRGBs: [(CGFloat, CGFloat, CGFloat)] = [(0.97, 0.95, 1.00), (1.00, 0.96, 0.98), (1.00, 0.98, 0.95)]
    private let botRGBs: [(CGFloat, CGFloat, CGFloat)] = [(0.86, 0.80, 0.99), (0.99, 0.83, 0.90), (0.98, 0.89, 0.81)]
    private let tunnelRimRGBs: [(CGFloat, CGFloat, CGFloat)] = [(0.74, 0.56, 0.98), (0.95, 0.52, 0.72), (0.88, 0.66, 0.55)]
    private let cardTints = [NSColor(calibratedRed: 0.91, green: 0.87, blue: 1.00, alpha: 0.52), NSColor(calibratedRed: 1.00, green: 0.89, blue: 0.94, alpha: 0.52), NSColor(calibratedRed: 1.00, green: 0.93, blue: 0.86, alpha: 0.52)]
    private let ink = NSColor(calibratedRed: 0.20, green: 0.15, blue: 0.29, alpha: 1)
    private var details: NSStackView!
    private var compactButton: NSButton!
    private var probeButton: NSButton!
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        makeWindow(); makeMenu()
        monitor.pathUpdateHandler = { [weak self] path in DispatchQueue.main.async { self?.currentPath = path; self?.refresh() } }
        monitor.start(queue: DispatchQueue(label: "netmonitor.path"))
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
        refresh()
    }
    func text(_ value: String, size: CGFloat = 12, color: NSColor = .labelColor, mono: Bool = false) -> NSTextField {
        let t = NSTextField(labelWithString: value); t.font = mono ? .monospacedDigitSystemFont(ofSize: size, weight: .medium) : .systemFont(ofSize: size)
        t.textColor = color; t.lineBreakMode = .byTruncatingTail; t.setContentCompressionResistancePriority(.defaultLow, for: .horizontal); return t
    }
    func button(_ title: String, _ selector: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: selector); b.bezelStyle = .rounded; b.controlSize = .small; return b
    }
    func stack(_ orientation: NSUserInterfaceLayoutOrientation, spacing: CGFloat = 7) -> NSStackView {
        let s = NSStackView(); s.orientation = orientation; s.spacing = spacing; s.alignment = orientation == .vertical ? .leading : .centerY; s.translatesAutoresizingMaskIntoConstraints = false; return s
    }
    func line(_ name: String, _ value: String = "—") -> NSStackView {
        let row = stack(.horizontal, spacing: 8); let key = text(name, color: .secondaryLabelColor); key.setContentHuggingPriority(.required, for: .horizontal); key.setContentCompressionResistancePriority(.required, for: .horizontal)
        let label = text(value, mono: true); label.alignment = .right; label.isSelectable = true; label.toolTip = value; fields[name] = label
        row.addArrangedSubview(key); row.addArrangedSubview(label); return row
    }
    func add(_ view: NSView, to parent: NSStackView) { parent.addArrangedSubview(view); view.widthAnchor.constraint(equalTo: parent.widthAnchor).isActive = true }
    func set(_ name: String, _ value: String, _ color: NSColor = .labelColor) {
        fields[name]?.stringValue = value; fields[name]?.toolTip = value; fields[name]?.textColor = color
        if name == "↓ 下载" { miniDown?.stringValue = "↓ " + value }
        if name == "↑ 上传" { miniUp?.stringValue = "↑ " + value }
    }
    func attach(_ root: NSStackView, to container: NSView, side: CGFloat, top: CGFloat) -> (top: NSLayoutConstraint, constraints: [NSLayoutConstraint]) {
        container.addSubview(root)
        let topConstraint = root.topAnchor.constraint(equalTo: container.topAnchor, constant: top)
        return (topConstraint, [
            root.leadingAnchor.constraint(equalTo: container.leadingAnchor, constant: side),
            root.trailingAnchor.constraint(equalTo: container.trailingAnchor, constant: -side),
            topConstraint
        ])
    }
    func applyLayoutMode() {
        NSLayoutConstraint.deactivate(compact ? fullLayout.constraints : miniLayout.constraints)
        miniRoot.isHidden = !compact; fullRoot.isHidden = compact
        // Grow the sprite area upward from the speed strip.
        backdropTop.constant = (compact ? 105 : 111) + spiritHeadroom
        fairyWidth.constant = compact ? 236 : 312
        fairyHeight.constant = (compact ? 124 : 134) + spiritHeadroom
        miniLayout.top.constant = 135 + spiritHeadroom
        fullLayout.top.constant = 146 + spiritHeadroom
        NSLayoutConstraint.activate(compact ? miniLayout.constraints : fullLayout.constraints)
    }
    func refreshFairy() {
        let accent = accents[themeIndex]
        let state: String; let color: NSColor
        if onlineState == nil { state = "● 正在检测"; color = .secondaryLabelColor }
        else if onlineState == false { state = "● 网络不可用"; color = .systemRed }
        else if hasTunnel { state = "● 已连接 · 发现隧道"; color = accent }
        else if currentDown > 5 * 1024 * 1024 { state = "● 网络畅通 · 高流量"; color = downGreen }
        else { state = "● 网络已连接"; color = downGreen }
        miniStatus.stringValue = state; miniStatus.textColor = color
        miniDown.textColor = downGreen; fields["↓ 下载"]?.textColor = downGreen
        miniUp.textColor = accent; fields["↑ 上传"]?.textColor = accent
        uploadHeader?.textColor = accent
        graph.downColor = downGreen; graph.upColor = accent; graph.needsDisplay = true
        let rimRGB: (CGFloat, CGFloat, CGFloat) = onlineState == false ? (0.96, 0.34, 0.34) : hasTunnel ? tunnelRimRGBs[themeIndex] : (1.00, 0.99, 1.00)
        let rimStrength: CGFloat = onlineState == false ? 0.38 : hasTunnel ? 0.28 : 0.20
        backdrop.updateStyle(
            feather: compact ? 24 : 28,
            cornerRadius: compact ? 25 : 28,
            topRGB: topRGBs[themeIndex],
            botRGB: botRGBs[themeIndex],
            rimRGB: rimRGB,
            coreAlpha: 0.68,
            rimStrength: rimStrength
        )
        CATransaction.begin(); CATransaction.setDisableActions(true)
        uploadCard?.layer?.backgroundColor = cardTints[themeIndex].cgColor
        CATransaction.commit()
        fairyView.updateAnimation(
            online: onlineState,
            hasTunnel: hasTunnel,
            highTraffic: currentDown > 2 * 1024 * 1024,
            accent: accent,
            visible: panel.isVisible
        )
    }
    @objc func cycleTheme() {
        themeIndex = (themeIndex + 1) % themeNames.count; UserDefaults.standard.set(themeIndex, forKey: "NetFairyTheme"); refreshFairy()
    }
    func makeWindow() {
        themeIndex = min(max(UserDefaults.standard.integer(forKey: "NetFairyTheme"), 0), themeNames.count-1)
        panel = FairyPanel(contentRect: NSRect(x: 0, y: 0, width: 306, height: 172), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "蝶灵 · NetFairy"; panel.isReleasedWhenClosed = false; panel.isFloatingPanel = true; panel.level = .floating; panel.hidesOnDeactivate = false; panel.isMovableByWindowBackground = true; panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isOpaque = false; panel.backgroundColor = .clear; panel.hasShadow = false; panel.appearance = NSAppearance(named: .aqua)
        let container = NSView(); container.wantsLayer = true; container.layer?.backgroundColor = NSColor.clear.cgColor; container.layer?.masksToBounds = false; panel.contentView = container
        backdrop = FeatheredGlassView(frame: container.bounds); backdrop.translatesAutoresizingMaskIntoConstraints = false; container.addSubview(backdrop)
        backdropTop = backdrop.topAnchor.constraint(equalTo: container.topAnchor, constant: 74)
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            backdrop.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            backdropTop,
            backdrop.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])
        miniRoot = stack(.vertical, spacing: 3); miniLayout = attach(miniRoot, to: container, side: 24, top: 135)
        miniStatus = text("● 正在检测", size: 11, color: .secondaryLabelColor); miniStatus.alignment = .center; add(miniStatus, to: miniRoot)
        let miniSpeed = stack(.horizontal, spacing: 8); miniSpeed.distribution = .fillEqually
        miniDown = text("↓ —", size: 13, color: downGreen, mono: true); miniDown.alignment = .center
        miniUp = text("↑ —", size: 13, color: accents[themeIndex], mono: true); miniUp.alignment = .center
        miniSpeed.addArrangedSubview(miniDown); miniSpeed.addArrangedSubview(miniUp); add(miniSpeed, to: miniRoot)
        let root = stack(.vertical, spacing: 7); fullRoot = root; fullLayout = attach(root, to: container, side: 44, top: 146)
        let heading = stack(.horizontal, spacing: 8); let name = text("七灵 · 网络监控", size: 17, color: ink); name.font = .systemFont(ofSize: 17, weight: .semibold); heading.addArrangedSubview(name)
        heading.addArrangedSubview(button("换色", #selector(cycleTheme))); heading.addArrangedSubview(button("隐藏", #selector(toggleWindow))); add(heading, to: root)
        add(line("网络状态", "检测中…"), to: root)
        let speed = stack(.horizontal, spacing: 12); speed.distribution = .fillEqually
        for (key, color, isUpload) in [("↓ 下载", downGreen, false), ("↑ 上传", accents[themeIndex], true)] {
            let col = stack(.vertical, spacing: 4); col.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8); col.wantsLayer = true; col.layer?.cornerRadius = 14
            col.layer?.backgroundColor = (isUpload ? cardTints[themeIndex] : NSColor(calibratedRed: 0.85, green: 0.98, blue: 0.90, alpha: 0.52)).cgColor
            let hdr = text(key, color: color); col.addArrangedSubview(hdr)
            let value = text("—", size: 21, color: color, mono: true); fields[key] = value; col.addArrangedSubview(value); speed.addArrangedSubview(col)
            if isUpload { uploadCard = col; uploadHeader = hdr }
        }
        add(speed, to: root); graph.translatesAutoresizingMaskIntoConstraints = false; graph.heightAnchor.constraint(equalToConstant: 46).isActive = true; add(graph, to: root)
        add(line("VPN / 隧道", "检测中…"), to: root)
        add(line("本地 IPv4"), to: root)
        details = stack(.vertical, spacing: 6); add(details, to: root)
        for name in ["本地 IPv6", "流量接口", "系统代理", "默认网关", "DNS", "公网 IP", "出口地区", "延迟 / 丢包", "会话下载", "会话上传"] { add(line(name), to: details) }
        let actions = stack(.horizontal, spacing: 5); actions.distribution = .fillEqually
        actions.addArrangedSubview(button("查公网 IP", #selector(fetchIP)))
        probeButton = button("开始探测", #selector(toggleProbe)); actions.addArrangedSubview(probeButton)
        actions.addArrangedSubview(button("置顶", #selector(toggleTop)))
        compactButton = button("迷你", #selector(toggleCompact)); actions.addArrangedSubview(compactButton)
        add(actions, to: root)
        let note = text("本机流量 · 1 秒采样 · 外部查询需手动开启", size: 10, color: .secondaryLabelColor); add(note, to: root)
        fairyView = AnimatedFairyView(frame: .zero); fairyView.translatesAutoresizingMaskIntoConstraints = false
        fairyView.onClick = { [weak self] in self?.toggleCompact() }
        container.addSubview(fairyView)
        fairyWidth = fairyView.widthAnchor.constraint(equalToConstant: 276)
        fairyHeight = fairyView.heightAnchor.constraint(equalToConstant: 96)
        NSLayoutConstraint.activate([
            fairyView.centerXAnchor.constraint(equalTo: container.centerXAnchor),
            fairyView.topAnchor.constraint(equalTo: container.topAnchor, constant: 6),
            fairyWidth, fairyHeight
        ])
        if let screen = NSScreen.main { panel.setFrameOrigin(NSPoint(x: screen.visibleFrame.maxX - 310, y: screen.visibleFrame.maxY - 176)) }
        resizeWindow(); panel.orderFrontRegardless(); refreshFairy()
    }
    func resizeWindow(topAdjustment: CGFloat = 0) {
        let previous = panel.frame; let width: CGFloat = compact ? 252 : 428
        applyLayoutMode()
        let root = compact ? miniRoot! : fullRoot!
        panel.contentView?.layoutSubtreeIfNeeded()
        let height: CGFloat = (compact ? 192 : max(660, 146 + root.fittingSize.height + 40)) + spiritHeadroom
        let screen = panel.screen ?? NSScreen.main
        let area = screen?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1200, height: 800)
        let x = max(area.minX, min(previous.maxX-width, area.maxX-width))
        let y = max(area.minY, min(previous.maxY + topAdjustment - height, area.maxY - height))
        panel.setFrame(NSRect(x: x, y: y, width: width, height: height), display: true)
        panel.contentView?.layoutSubtreeIfNeeded()
        backdrop.layoutSubtreeIfNeeded()
        fairyView.layoutSubtreeIfNeeded()
    }
    private let spirits = [("butterfly", "蝶灵"), ("peony", "牡丹灵"), ("rooster", "歪冠公鸡"), ("moon-cat", "月光猫灵"), ("cloud-bunny", "云朵兔灵"), ("cloud-alpaca", "云团羊驼灵"), ("little-fox", "小狐狸灵")]
    private let spiritMenu = NSMenu()
    private var displayedSpirit = ""
    private func syncSpirit() {
        let saved = UserDefaults.standard.string(forKey: "NetFairySpirit")
        let selection = saved.flatMap { ["starlight-jellyfish": "cloud-alpaca", "pearl-fish": "rooster"][$0] ?? $0 }
        let fixed = spirits.first { $0.0 == selection }
        let weekday = Calendar.autoupdatingCurrent.component(.weekday, from: Date())
        let today = spirits[(weekday + 5) % 7]
        let active = fixed ?? today
        for item in spiritMenu.items {
            item.state = item.representedObject as? String == (fixed?.0 ?? "auto") ? .on : .off
        }
        spiritMenu.items.first?.title = "按星期自动切换（今天：" + today.1 + "）"
        guard displayedSpirit != active.0 else { return }
        displayedSpirit = active.0
        fairyView.showSpirit(active.0, name: active.1)
        let headroom: CGFloat = active.0 == "cloud-alpaca" || active.0 == "little-fox" ? 20 : 0
        if headroom != spiritHeadroom {
            let heightChange = headroom - spiritHeadroom
            spiritHeadroom = headroom
            resizeWindow(topAdjustment: heightChange)
        }
        panel.title = active.1 + " · NetFairy"
        statusItem.button?.toolTip = panel.title
        refreshFairy()
    }
    @objc private func chooseSpirit(_ sender: NSMenuItem) {
        UserDefaults.standard.set(sender.representedObject as? String, forKey: "NetFairySpirit")
        syncSpirit()
    }
    func makeMenu() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "七灵"
        let menu = NSMenu(); menu.addItem(withTitle: "显示 / 隐藏浮窗", action: #selector(toggleWindow), keyEquivalent: "").target = self
        menu.addItem(withTitle: "置顶开关", action: #selector(toggleTop), keyEquivalent: "").target = self
        menu.addItem(withTitle: "透明度切换", action: #selector(toggleOpacity), keyEquivalent: "").target = self
        menu.addItem(withTitle: "紧凑 / 展开", action: #selector(toggleCompact), keyEquivalent: "").target = self
        menu.addItem(withTitle: "切换主题色", action: #selector(cycleTheme), keyEquivalent: "").target = self
        menu.addItem(withTitle: "重置会话流量", action: #selector(resetTotals), keyEquivalent: "").target = self
        menu.addItem(.separator()); menu.addItem(withTitle: "退出 NetFairy", action: #selector(quit), keyEquivalent: "q").target = self
        let chooser = menu.insertItem(withTitle: "选择精灵", action: nil, keyEquivalent: "", at: 1)
        chooser.submenu = spiritMenu
        for (id, name) in [("auto", "按星期自动切换")] + spirits {
            let item = spiritMenu.addItem(withTitle: name, action: #selector(chooseSpirit(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = id
        }
        statusItem.menu = menu
    }
    @objc func quit() { NSApp.terminate(nil) }
    @objc func toggleWindow() { if panel.isVisible { panel.orderOut(nil) } else { panel.orderFrontRegardless() }; refreshFairy() }
    @objc func toggleTop() { top.toggle(); panel.level = top ? .floating : .normal }
    @objc func toggleOpacity() { panel.alphaValue = panel.alphaValue < 0.9 ? 1 : 0.75 }
    @objc func toggleCompact() { compact.toggle(); resizeWindow(); refreshFairy() }
    @objc func resetTotals() { totalRx = 0; totalTx = 0; last = nil; set("会话下载", "0 B"); set("会话上传", "0 B") }
    func refresh() {
        syncSpirit()
        guard !busy else { return }; busy = true; tick += 1
        let slow = tick == 1 || tick % 5 == 0
        worker.async { [weak self] in
            guard let self = self else { return }
            if slow {
                self.cachedRoute = command("/sbin/route", ["-n", "get", "default"])
                if self.cachedRoute.isEmpty { self.cachedRoute = command("/sbin/route", ["-n", "get", "-inet6", "default"]) }
                let raw = command("/usr/sbin/scutil", ["--dns"])
                self.cachedDNS = raw.components(separatedBy: .newlines).first(where: { $0.contains("nameserver[") })?.components(separatedBy: " : ").last ?? "—"
                self.cachedPrimary = nil
                if let store = SCDynamicStoreCreate(nil, "NetMonitor" as CFString, nil, nil) {
                    for key in ["State:/Network/Global/IPv4", "State:/Network/Global/IPv6"] {
                        if let dict = SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any], let primary = dict["PrimaryInterface"] as? String { self.cachedPrimary = primary; break }
                    }
                }
            }
            let snap = Snapshot(infos: interfaces(), stats: counters(), route: routeValue(self.cachedRoute,"interface") ?? "", gateway: routeValue(self.cachedRoute,"gateway") ?? "—", dns: self.cachedDNS, proxy: proxyDescription(), primary: self.cachedPrimary)
            DispatchQueue.main.async { self.busy = false; self.apply(snap) }
        }
        if probeEnabled && tick % 5 == 0 { runProbe() }
    }
    func apply(_ s: Snapshot) {
        let path = currentPath; let online = path?.status == .satisfied
        onlineState = path.map { $0.status == .satisfied }; currentDown = 0
        let candidates = s.infos.keys.filter { $0.hasPrefix("en") && s.infos[$0]?.up == true && s.stats[$0] != nil }
        let pathNames = path?.availableInterfaces.filter { $0.type == .wifi || $0.type == .wiredEthernet }.map { $0.name } ?? []
        let preferred = [s.primary, Optional(s.route)] + pathNames.map { Optional($0) }
        let chosen = preferred.compactMap { $0 }.first(where: { candidates.contains($0) }) ?? candidates.sorted().first(where: { name in s.infos[name]?.addresses.contains(where: { !$0.contains(":") && !$0.hasPrefix("169.254.") }) == true }) ?? candidates.sorted().first
        let type = path?.usesInterfaceType(.wifi) == true ? "Wi-Fi" : path?.usesInterfaceType(.wiredEthernet) == true ? "有线" : "其他接口"
        set("网络状态", path == nil ? "检测中…" : online ? "已连接 · \(type)" : "不可用", path == nil ? .secondaryLabelColor : online ? downGreen : .systemRed)
        let tunnel = s.infos.keys.filter { name in
            guard name.hasPrefix("utun") || name.hasPrefix("tun") || name.hasPrefix("ppp") || name.hasPrefix("ipsec") else { return false }
            return s.infos[name]?.up == true && (s.infos[name]?.addresses.contains(where: { !$0.hasPrefix("fe80:") }) == true || s.route == name)
        }.sorted()
        hasTunnel = !tunnel.isEmpty
        set("VPN / 隧道", tunnel.isEmpty ? "未发现有效地址隧道" : tunnel.joined(separator: ", "), tunnel.isEmpty ? .secondaryLabelColor : .systemOrange)
        let addresses = chosen.flatMap { s.infos[$0]?.addresses } ?? []
        set("本地 IPv4", addresses.first(where: { !$0.contains(":") }) ?? "—")
        set("本地 IPv6", addresses.first(where: { $0.contains(":") && !$0.hasPrefix("fe80:") }) ?? addresses.first(where: { $0.contains(":") }) ?? "—")
        set("流量接口", chosen.map { "\($0)（仅此接口）" } ?? "无可用 en 接口")
        set("系统代理", s.proxy); set("默认网关", s.gateway); set("DNS", s.dns)
        let now = ProcessInfo.processInfo.systemUptime
        if let name = chosen, let (rx, tx) = s.stats[name] {
            if let old = last, old.name == name, rx >= old.rx, tx >= old.tx, now > old.time, now-old.time < 10 {
                let a = Double(rx-old.rx), b = Double(tx-old.tx); totalRx += a; totalTx += b
                let down = a/(now-old.time), up = b/(now-old.time); currentDown = down
                set("↓ 下载", bytes(down, rate: true), .systemGreen); set("↑ 上传", bytes(up, rate: true), .systemBlue)
                graph.down.append(down); graph.up.append(up); graph.down = Array(graph.down.suffix(60)); graph.up = Array(graph.up.suffix(60)); graph.needsDisplay = true
                statusItem.button?.title = "↓ \(bytes(down, rate: true)) ↑ \(bytes(up, rate: true))"
            } else {
                statusItem.button?.title = "采样中"
                set("↓ 下载", "采样中", .systemGreen); set("↑ 上传", "采样中", .systemBlue)
                graph.down = []; graph.up = []; graph.needsDisplay = true
            }
            last = (name,rx,tx,now)
        } else { graph.down = []; graph.up = []; graph.needsDisplay = true; last = nil; set("↓ 下载", "—", .systemGreen); set("↑ 上传", "—", .systemBlue); statusItem.button?.title = "七灵" }
        set("会话下载", bytes(totalRx)); set("会话上传", bytes(totalTx)); refreshFairy()
    }
    @objc func fetchIP() {
        guard !publicBusy else { return }; publicBusy = true; set("公网 IP", "查询中…"); set("出口地区", "查询中…")
        var request = URLRequest(url: URL(string: "https://ipinfo.io/json")!); request.timeoutInterval = 8; request.cachePolicy = .reloadIgnoringLocalCacheData
        URLSession.shared.dataTask(with: request) { [weak self] data, response, _ in
            let ok = (response as? HTTPURLResponse).map { (200..<300).contains($0.statusCode) } ?? false
            let dict = ok ? data.flatMap { (try? JSONSerialization.jsonObject(with: $0)) as? [String: Any] } : nil
            DispatchQueue.main.async { guard let self = self else { return }; self.publicBusy = false; self.set("公网 IP", dict?["ip"] as? String ?? "查询失败"); let region = ["country","region","city"].compactMap { dict?[$0] as? String }.joined(separator: " · "); self.set("出口地区", region.isEmpty ? "—" : region) }
        }.resume()
    }
    @objc func toggleProbe() { probeEnabled.toggle(); probeButton.title = probeEnabled ? "停止探测" : "开始探测"; probes = []; if probeEnabled { runProbe() } else { set("延迟 / 丢包", "已停止") } }
    func runProbe() {
        guard probeEnabled, !probeBusy else { return }; probeBusy = true
        probeQueue.async { [weak self] in
            let output = command("/sbin/ping", ["-n", "-c", "1", "-W", "1000", "1.1.1.1"])
            let delay = output.range(of: #"time[=<][0-9.]+"#, options: .regularExpression).map { String(output[$0]).replacingOccurrences(of: "time=", with: "").replacingOccurrences(of: "time<", with: "<") }
            DispatchQueue.main.async { guard let self = self else { return }; self.probeBusy = false; guard self.probeEnabled else { return }; self.probes.append(delay != nil); self.probes = Array(self.probes.suffix(20)); let loss = Double(self.probes.filter { !$0 }.count) / Double(self.probes.count) * 100; self.set("延迟 / 丢包", "\(delay.map { $0 + " ms" } ?? "超时") / \(String(format: "%.0f%%", loss))", delay == nil ? .systemOrange : .labelColor) }
        }
    }
}
let app = NSApplication.shared
let delegate = App(); app.delegate = delegate; app.run()
