// Genshin Helper Mac: menü çubuğu uygulaması. gh-mac (takip + eklenti sunucusu) ve gh-capture'ı arka planda çalıştırır.
import AppKit
import Foundation
import Carbon.HIToolbox


// ---------- Tema ----------
enum Theme {
    static let bg = NSColor(calibratedRed: 0.06, green: 0.08, blue: 0.13, alpha: 0.86)
    static let bgSoft = NSColor(calibratedRed: 0.13, green: 0.16, blue: 0.24, alpha: 0.95)
    static let border = NSColor(calibratedRed: 0.95, green: 0.80, blue: 0.47, alpha: 0.5)
    static let gold = NSColor(calibratedRed: 0.95, green: 0.80, blue: 0.47, alpha: 1)
    static let primary = NSColor(calibratedWhite: 0.96, alpha: 1)
    static let secondary = NSColor(calibratedWhite: 0.70, alpha: 1)
    static let ok = NSColor(calibratedRed: 0.47, green: 0.87, blue: 0.56, alpha: 1)

    static func card(_ rect: NSRect, radius: CGFloat) {
        let p = NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius)
        bg.setFill()
        p.fill()
        let inner = NSBezierPath(roundedRect: rect.insetBy(dx: 1.5, dy: 1.5), xRadius: radius - 1.5, yRadius: radius - 1.5)
        NSColor(calibratedWhite: 1, alpha: 0.05).setStroke()
        inner.lineWidth = 1
        inner.stroke()
        border.setStroke()
        p.lineWidth = 1
        p.stroke()
    }

    static func dashed(_ path: NSBezierPath) {
        path.lineWidth = 2
        path.setLineDash([6, 4], count: 2, phase: 0)
        NSColor.systemOrange.setStroke()
        path.stroke()
    }

    static func label(_ s: String, at p: NSPoint, size: CGFloat, weight: NSFont.Weight, color: NSColor, mono: Bool = false) {
        let font = mono ? NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
                        : NSFont.systemFont(ofSize: size, weight: weight)
        (s as NSString).draw(at: p, withAttributes: [.font: font, .foregroundColor: color])
    }
}

// ---------- Oyun üstü gösterge ----------
final class HUDView: NSView {
    var editing = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var tracking = false
    var targetName = ""
    var hasTarget = false
    var dist = 0.0
    var delta = 0.0   // -180...180, 0 = tam karsida

    override var isFlipped: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        Theme.card(bounds, radius: 16)
        let midY = bounds.midY
        let ready = hasTarget && tracking
        let arrived = ready && dist < 8
        let accent = arrived ? Theme.ok : Theme.gold

        let badge = NSBezierPath(ovalIn: NSRect(x: 12, y: midY - 22, width: 44, height: 44))
        Theme.bgSoft.setFill()
        badge.fill()
        accent.withAlphaComponent(0.55).setStroke()
        badge.lineWidth = 1.5
        badge.stroke()

        if ready {
            NSGraphicsContext.saveGraphicsState()
            let t = NSAffineTransform()
            t.translateX(by: 34, yBy: midY)
            t.rotate(byRadians: CGFloat(-delta * Double.pi / 180))
            t.concat()
            let a = NSBezierPath()
            a.move(to: NSPoint(x: 0, y: 14))
            a.line(to: NSPoint(x: -10, y: -10))
            a.line(to: NSPoint(x: 0, y: -5))
            a.line(to: NSPoint(x: 10, y: -10))
            a.close()
            accent.setFill()
            a.fill()
            NSGraphicsContext.restoreGraphicsState()
            Theme.label("\(Int(dist.rounded())) m", at: NSPoint(x: 70, y: midY - 4), size: 22, weight: .semibold,
                        color: arrived ? Theme.ok : Theme.primary, mono: true)
            Theme.label(String(targetName.prefix(26)), at: NSPoint(x: 70, y: midY - 21), size: 11, weight: .regular,
                        color: Theme.secondary)
        } else {
            let dot = NSBezierPath(ovalIn: NSRect(x: 29, y: midY - 5, width: 10, height: 10))
            Theme.gold.withAlphaComponent(tracking ? 0.35 : 0.9).setFill()
            dot.fill()
            Theme.label(!tracking ? "Konum aranıyor…" : "Hedef seçilmedi", at: NSPoint(x: 70, y: midY + 1),
                        size: 13, weight: .semibold, color: Theme.primary)
            Theme.label("\(hkLabelFor(2)) sonraki · \(hkLabelFor(10)) en yakın", at: NSPoint(x: 70, y: midY - 17), size: 10, weight: .regular,
                        color: Theme.secondary)
        }
        if editing {
            Theme.dashed(NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 15, yRadius: 15))
        }
    }

}

var gController: Controller?
var hotKeyRefs: [EventHotKeyRef] = []

func hotKeyHandler(_ next: EventHandlerCallRef?, _ event: EventRef?, _ data: UnsafeMutableRawPointer?) -> OSStatus {
    var hk = EventHotKeyID()
    GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                      nil, MemoryLayout<EventHotKeyID>.size, nil, &hk)
    let id = hk.id
    DispatchQueue.main.async { gController?.hotkey(id) }
    return noErr
}


// ---------- Radar (kuzey yukarı, HoYoLAB harita parçaları) ----------
struct FloorInfo {
    let gid: Int
    let fid: Int
    let minLng: Double
    let maxLng: Double
    let minLat: Double
    let maxLat: Double
    let reflect: Bool
}

struct MapInfo { let z: Int; let ox: Double; let oy: Double; let maxTx: Int; let maxTy: Int }

func httpGet(_ url: String, _ done: @escaping (Data?) -> Void) {
    guard let u = URL(string: url) else { done(nil); return }
    var r = URLRequest(url: u)
    r.timeoutInterval = 3
    URLSession.shared.dataTask(with: r) { d, resp, _ in
        done((resp as? HTTPURLResponse)?.statusCode == 200 ? d : nil)
    }.resume()
}

final class RadarView: NSView {
    var editing = false
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    var mapId = 2
    var px = 0.0          // dünya x (lng)
    var py = 0.0          // dünya y (lat), aşağı doğru artar
    var heading = 0.0
    var viewHeading = 0.0
    var isRound = false
    var underground = false
    var floor: FloorInfo? = nil
    var ugImages: [String: NSImage] = [:]
    var ugPending: [String: Date] = [:]
    var hasPos = false
    var target: (Double, Double)? = nil
    var zoom = 0.5
    var showPins = false
    var pins: [(Double, Double, Int, Bool)] = []   // x(lng), y(lat), tür, aynı katman mı
    var info: [String: MapInfo] = [:]
    var infoPending: [String: Date] = [:]
    var tiles: [String: NSImage] = [:]
    var tilePending: [String: Date] = [:]

    // Düzenleme modunda: sürükle = taşı, sağ alt köşe = boyutlandır
    override var mouseDownCanMoveWindow: Bool { false }
    var dragStart = NSPoint.zero
    var startFrame = NSRect.zero
    var resizing = false
    override func mouseDown(with e: NSEvent) {
        guard editing, !isRound, let w = window else { return }
        dragStart = NSEvent.mouseLocation
        startFrame = w.frame
        let p = convert(e.locationInWindow, from: nil)
        resizing = p.x > bounds.width - 30 && p.y < 30
    }
    override func mouseDragged(with e: NSEvent) {
        guard editing, !isRound, let w = window else { return }
        let m = NSEvent.mouseLocation
        let dx = m.x - dragStart.x, dy = m.y - dragStart.y
        if resizing {
            let nw = max(160, min(720, startFrame.width + dx))
            let nh = max(150, min(720, startFrame.height - dy))
            w.setFrame(NSRect(x: startFrame.minX, y: startFrame.maxY - nh, width: nw, height: nh), display: true)
        } else {
            w.setFrameOrigin(NSPoint(x: startFrame.minX + dx, y: startFrame.minY + dy))
        }
        needsDisplay = true
    }

    func mapInfo(_ map: Int, _ z: Int) -> MapInfo? {
        let key = "\(map):\(z)"
        if let i = info[key] { return i }
        if let t = infoPending[key], Date().timeIntervalSince(t) < 2 { return nil }
        infoPending[key] = Date()
        httpGet("http://127.0.0.1:8777/mapinfo?map=\(map)&z=\(z)") { data in
            guard let d = data,
                  let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
                  let rz = (o["z"] as? NSNumber)?.intValue,
                  let ox = (o["ox"] as? NSNumber)?.doubleValue,
                  let oy = (o["oy"] as? NSNumber)?.doubleValue,
                  let mx = (o["max_tx"] as? NSNumber)?.intValue,
                  let my = (o["max_ty"] as? NSNumber)?.intValue else { return }
            DispatchQueue.main.async {
                self.info[key] = MapInfo(z: rz, ox: ox, oy: oy, maxTx: mx, maxTy: my)
                self.needsDisplay = true
            }
        }
        return nil
    }

    func ugImage(_ map: Int, _ gid: Int, _ fid: Int) -> NSImage? {
        let key = "\(map)/\(gid)/\(fid)"
        if let i = ugImages[key] { return i }
        if let t = ugPending[key], Date().timeIntervalSince(t) < 3 { return nil }
        ugPending[key] = Date()
        httpGet("http://127.0.0.1:8777/ug?map=\(map)&gid=\(gid)&fid=\(fid)") { data in
            guard let d = data, let img = NSImage(data: d) else { return }
            DispatchQueue.main.async {
                self.ugImages[key] = img
                self.needsDisplay = true
            }
        }
        return nil
    }

    func tile(_ map: Int, _ z: Int, _ x: Int, _ y: Int) -> NSImage? {
        let key = "\(map)/\(z)/\(x)/\(y)"
        if let i = tiles[key] { return i }
        if let t = tilePending[key], Date().timeIntervalSince(t) < 2 { return nil }
        tilePending[key] = Date()
        httpGet("http://127.0.0.1:8777/tile?map=\(map)&z=\(z)&x=\(x)&y=\(y)") { data in
            guard let d = data, let img = NSImage(data: d) else { return }
            DispatchQueue.main.async {
                if self.tiles.count > 150 { self.tiles.removeAll() }
                self.tiles[key] = img
                self.needsDisplay = true
            }
        }
        return nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let w = Double(bounds.width), h = Double(bounds.height)
        let cx = w / 2, cy = h / 2
        let shape: NSBezierPath = isRound
            ? NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
            : NSBezierPath(roundedRect: bounds, xRadius: 16, yRadius: 16)
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        NSColor(calibratedRed: 0.07, green: 0.09, blue: 0.14, alpha: 0.95).setFill()
        bounds.fill()
        let scale = pow(2.0, zoom)
        let theta = isRound ? viewHeading * Double.pi / 180 : 0      // saat yönünün tersine
        let cosT = cos(theta), sinT = sin(theta)
        func rot(_ dx: Double, _ dyDown: Double) -> (Double, Double) {
            let x = dx, y = -dyDown
            return (x * cosT - y * sinT, x * sinT + y * cosT)         // y yukarı
        }

        if hasPos, let mi = mapInfo(mapId, Int(ceil(zoom))) {
            let tzScale = pow(2.0, Double(mi.z))
            let tileWorld = 256.0 / tzScale
            let reach = isRound ? hypot(w, h) / 2 : 0
            let halfW = (isRound ? reach : w / 2) / scale
            let halfH = (isRound ? reach : h / 2) / scale
            let tx0 = max(0, Int(Foundation.floor((px - halfW + mi.ox) * tzScale / 256.0)))
            let tx1 = min(mi.maxTx, Int(Foundation.floor((px + halfW + mi.ox) * tzScale / 256.0)))
            let ty0 = max(0, Int(Foundation.floor((py - halfH + mi.oy) * tzScale / 256.0)))
            let ty1 = min(mi.maxTy, Int(Foundation.floor((py + halfH + mi.oy) * tzScale / 256.0)))
            let dst = tileWorld * scale
            NSGraphicsContext.saveGraphicsState()
            let tr = NSAffineTransform()
            tr.translateX(by: CGFloat(cx), yBy: CGFloat(cy))
            tr.rotate(byDegrees: CGFloat(isRound ? viewHeading : 0))
            tr.translateX(by: CGFloat(-cx), yBy: CGFloat(-cy))
            tr.concat()
            if tx0 <= tx1 && ty0 <= ty1 {
                for ty in ty0...ty1 {
                    for tx in tx0...tx1 {
                        let wx = Double(tx) * 256.0 / tzScale - mi.ox
                        let wy = Double(ty) * 256.0 / tzScale - mi.oy
                        let sx = cx + (wx - px) * scale
                        let syDown = cy + (wy - py) * scale
                        let rect = NSRect(x: sx, y: h - syDown - dst, width: dst + 0.6, height: dst + 0.6)
                        tile(mapId, mi.z, tx, ty)?.draw(in: rect)
                    }
                }
            }
            // Yeraltı/kat: yüzey haritasını karart, o katın haritasını üstüne çiz
            if underground {
                NSColor(calibratedRed: 10.0 / 255, green: 12.0 / 255, blue: 18.0 / 255, alpha: 0.56).setFill()
                NSRect(x: -w, y: -h, width: w * 3, height: h * 3).fill()
                if let f = floor, let img = ugImage(mapId, f.gid, f.fid) {
                    let dx = cx + (f.minLng - px) * scale
                    let dyTop = cy + (f.minLat - py) * scale
                    let dw = (f.maxLng - f.minLng) * scale
                    let dh = (f.maxLat - f.minLat) * scale
                    let box = NSRect(x: dx, y: h - dyTop - dh, width: dw, height: dh)
                    NSGraphicsContext.saveGraphicsState()
                    if f.reflect {
                        let t = NSAffineTransform()
                        t.translateX(by: 0, yBy: box.minY + box.maxY)
                        t.scaleX(by: 1, yBy: -1)
                        t.concat()
                    }
                    img.draw(in: box, from: .zero, operation: .sourceOver, fraction: 0.96)
                    NSGraphicsContext.restoreGraphicsState()
                }
            }
            NSGraphicsContext.restoreGraphicsState()
        }

        if hasPos {
            let rimR = min(w, h) / 2
            if showPins {
                for pin in pins {
                    let (rx, ry) = rot((pin.0 - px) * scale, (pin.1 - py) * scale)
                    if isRound {
                        if hypot(rx, ry) > rimR - 7 { continue }
                    } else if abs(rx) > w / 2 - 5 || abs(ry) > h / 2 - 5 { continue }
                    let col = NSColor(calibratedHue: CGFloat((pin.2 &* 37) % 360) / 360.0, saturation: 0.75, brightness: 0.95, alpha: 1)
                    let o = NSBezierPath(ovalIn: NSRect(x: cx + rx - 4, y: cy + ry - 4, width: 8, height: 8))
                    if pin.3 {
                        col.setFill(); o.fill()
                        NSColor.black.withAlphaComponent(0.6).setStroke(); o.lineWidth = 1; o.stroke()
                    } else {
                        col.setStroke(); o.lineWidth = 1.8; o.stroke()
                    }
                }
            }
            if let t = target {
                var (rx, ry) = rot((t.0 - px) * scale, (t.1 - py) * scale)
                if isRound {
                    let maxR = rimR - 13
                    let d = hypot(rx, ry)
                    if d > maxR { rx *= maxR / d; ry *= maxR / d }
                } else {
                    let k = min((w / 2 - 12) / max(abs(rx), 0.001), (h / 2 - 12) / max(abs(ry), 0.001), 1.0)
                    rx *= k; ry *= k
                }
                let dot = NSBezierPath(ovalIn: NSRect(x: cx + rx - 6, y: cy + ry - 6, width: 12, height: 12))
                Theme.gold.setFill(); dot.fill()
                NSColor.white.setStroke(); dot.lineWidth = 1.5; dot.stroke()
            }
            // oyuncu oku
            let angle = isRound ? heading - viewHeading : heading
            NSGraphicsContext.saveGraphicsState()
            let tr = NSAffineTransform()
            tr.translateX(by: CGFloat(cx), yBy: CGFloat(cy))
            tr.rotate(byDegrees: CGFloat(-angle))
            tr.concat()
            let a = NSBezierPath()
            a.move(to: NSPoint(x: 0, y: 12))
            a.line(to: NSPoint(x: -8, y: -9))
            a.line(to: NSPoint(x: 0, y: -4))
            a.line(to: NSPoint(x: 8, y: -9))
            a.close()
            NSColor.white.setFill(); a.fill()
            Theme.gold.setStroke(); a.lineWidth = 1.5; a.stroke()
            NSGraphicsContext.restoreGraphicsState()
            // kuzey işareti
            let nr = isRound ? rimR - 11 : h / 2 - 11
            Theme.label("N", at: NSPoint(x: cx - 4 + (-sinT) * nr, y: cy - 7 + cosT * nr), size: 11, weight: .bold,
                        color: Theme.gold)
        } else {
            Theme.label("Konum aranıyor…", at: NSPoint(x: cx - 48, y: cy - 7), size: 12, weight: .regular,
                        color: Theme.secondary)
        }
        NSGraphicsContext.restoreGraphicsState()
        Theme.gold.withAlphaComponent(0.65).setStroke()
        shape.lineWidth = 1.5
        shape.stroke()
        if editing {
            Theme.dashed(isRound ? NSBezierPath(ovalIn: bounds.insetBy(dx: 3, dy: 3))
                                 : NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 15, yRadius: 15))
            if !isRound {
                let tri = NSBezierPath()
                tri.move(to: NSPoint(x: bounds.width - 4, y: 4))
                tri.line(to: NSPoint(x: bounds.width - 4, y: 22))
                tri.line(to: NSPoint(x: bounds.width - 22, y: 4))
                tri.close()
                NSColor.systemOrange.setFill()
                tri.fill()
            }
        }
    }

}


// ---------- Rehber kartı (⌥H: kapalı → yazı → yazı + görsel → kapalı) ----------
final class GuideView: NSView {
    var editing = false
    var title = ""
    var text = ""
    var image: NSImage?
    var imgH: CGFloat = 0
    var textH: CGFloat = 64
    var hasContent: Bool { !title.isEmpty }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        Theme.card(bounds, radius: 14)
        let pad: CGFloat = 14
        Theme.label(String(title.prefix(40)), at: NSPoint(x: pad, y: bounds.height - 30), size: 14, weight: .semibold,
                    color: Theme.gold)
        let y0 = bounds.height - 38
        let line = NSBezierPath()
        line.move(to: NSPoint(x: pad, y: y0))
        line.line(to: NSPoint(x: bounds.width - pad, y: y0))
        Theme.border.withAlphaComponent(0.35).setStroke()
        line.lineWidth = 1
        line.stroke()
        var cursor = y0 - 8
        if let img = image, imgH > 0, img.size.width > 0, img.size.height > 0 {
            let box = NSRect(x: pad, y: cursor - imgH, width: bounds.width - 2 * pad, height: imgH)
            let sc = min(box.width / img.size.width, box.height / img.size.height)
            let w = img.size.width * sc, h = img.size.height * sc
            let dst = NSRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
            NSGraphicsContext.saveGraphicsState()
            NSBezierPath(roundedRect: dst, xRadius: 10, yRadius: 10).addClip()
            img.draw(in: dst)
            NSGraphicsContext.restoreGraphicsState()
            cursor = box.minY - 10
        }
        let ps = NSMutableParagraphStyle()
        ps.lineSpacing = 3
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 12.5),
            .foregroundColor: NSColor(calibratedWhite: 0.9, alpha: 1),
            .paragraphStyle: ps,
        ]
        (text as NSString).draw(in: NSRect(x: pad, y: cursor - textH, width: bounds.width - 2 * pad, height: textH),
                                withAttributes: attrs)
        if editing {
            Theme.dashed(NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 13, yRadius: 13))
        }
    }

}

func httpGetJSON(_ url: String, _ done: @escaping (Any) -> Void) {
    httpGet(url) { data in
        guard let d = data, let o = try? JSONSerialization.jsonObject(with: d) else { return }
        DispatchQueue.main.async { done(o) }
    }
}


// ---------- Kısayol tanımları (değiştirilebilir) ----------
struct HKDef { let id: UInt32; let title: String; let code: Int; let mods: UInt32 }
let hkDefs: [HKDef] = [
    HKDef(id: 2, title: "Sonraki hedef", code: kVK_ANSI_E, mods: UInt32(optionKey)),
    HKDef(id: 6, title: "Önceki hedef", code: kVK_ANSI_Q, mods: UInt32(optionKey)),
    HKDef(id: 3, title: "İşaretle", code: kVK_ANSI_F, mods: UInt32(optionKey)),
    HKDef(id: 4, title: "Geri al", code: kVK_ANSI_T, mods: UInt32(optionKey)),
    HKDef(id: 10, title: "En yakını yenile", code: kVK_ANSI_W, mods: UInt32(optionKey)),
    HKDef(id: 11, title: "Hedefi atla", code: kVK_ANSI_N, mods: UInt32(optionKey)),
    HKDef(id: 13, title: "Hedefi kilitle / kilidi aç", code: kVK_ANSI_L, mods: UInt32(optionKey)),
    HKDef(id: 5, title: "Rehber (kapalı / yazı / görsel)", code: kVK_ANSI_H, mods: UInt32(optionKey)),
    HKDef(id: 1, title: "Göstergeyi aç / kapat", code: kVK_ANSI_X, mods: UInt32(optionKey)),
    HKDef(id: 7, title: "Radarı aç / kapat", code: kVK_ANSI_R, mods: UInt32(optionKey)),
    HKDef(id: 8, title: "Radar yakınlığı", code: kVK_ANSI_Z, mods: UInt32(optionKey)),
    HKDef(id: 9, title: "Tüm noktalar", code: kVK_ANSI_P, mods: UInt32(optionKey)),
    HKDef(id: 12, title: "Tanılama paketi", code: kVK_F12, mods: UInt32(optionKey)),
]

let keyNames: [Int: String] = [
    kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
    kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
    kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
    kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
    kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
    kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
    kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
    kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
    kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
    kVK_Space: "Boşluk", kVK_Return: "Enter", kVK_Tab: "Tab", kVK_LeftArrow: "←", kVK_RightArrow: "→",
    kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
    kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".", kVK_ANSI_Slash: "/", kVK_ANSI_Semicolon: ";",
    kVK_ANSI_Quote: "'", kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_Grave: "`",
]
let fKeys: Set<Int> = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]

func hkBinding(_ id: UInt32) -> (code: Int, mods: UInt32) {
    if let a = UserDefaults.standard.array(forKey: "hk\(id)") as? [Int], a.count == 2 { return (a[0], UInt32(a[1])) }
    let d = hkDefs.first { $0.id == id }
    return (d?.code ?? 0, d?.mods ?? UInt32(optionKey))
}

func hkLabelFor(_ id: UInt32) -> String {
    let b = hkBinding(id)
    var t = ""
    if b.mods & UInt32(controlKey) != 0 { t += "⌃" }
    if b.mods & UInt32(optionKey) != 0 { t += "⌥" }
    if b.mods & UInt32(shiftKey) != 0 { t += "⇧" }
    if b.mods & UInt32(cmdKey) != 0 { t += "⌘" }
    return t + (keyNames[b.code] ?? "#\(b.code)")
}

func carbonMods(_ f: NSEvent.ModifierFlags) -> UInt32 {
    var m: UInt32 = 0
    if f.contains(.command) { m |= UInt32(cmdKey) }
    if f.contains(.option) { m |= UInt32(optionKey) }
    if f.contains(.control) { m |= UInt32(controlKey) }
    if f.contains(.shift) { m |= UInt32(shiftKey) }
    return m
}

func playSound(_ name: String) {
    let ud = UserDefaults.standard
    if ud.object(forKey: "soundOn") != nil && !ud.bool(forKey: "soundOn") { return }
    let v = ud.object(forKey: "soundVol") as? Double ?? 0.5
    let snd = NSSound(named: name)
    snd?.volume = Float(v)
    snd?.play()
}

final class ToastView: NSView {
    var text = "" { didSet { needsDisplay = true } }
    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 10, yRadius: 10)
        Theme.bg.setFill()
        path.fill()
        Theme.border.setStroke()
        path.lineWidth = 1
        path.stroke()
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .semibold),
                                                    .foregroundColor: Theme.primary]
        let s = text as NSString
        let sz = s.size(withAttributes: attrs)
        s.draw(at: NSPoint(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2), withAttributes: attrs)
    }
}

final class Overlay {
    let win: NSWindow
    let hud = HUDView(frame: NSRect(x: 0, y: 0, width: 240, height: 64))
    var enabled = true
    var pose: [String: Any] = [:]
    var target: [String: Any]? = nil
    var tick = 0

    let radar = RadarView(frame: NSRect(x: 0, y: 0, width: 250, height: 230))
    let radarWin: NSWindow
    let guide = GuideView(frame: NSRect(x: 0, y: 0, width: 340, height: 130))
    let guideWin: NSWindow
    let toastView = ToastView(frame: NSRect(x: 0, y: 0, width: 200, height: 36))
    let toastWin: NSWindow
    var toastTimer: Timer?
    var lostSince: Date? = nil
    var lastLostHint = Date.distantPast
    var toastOn = UserDefaults.standard.object(forKey: "toastOn") as? Bool ?? true
    var hudPos = UserDefaults.standard.integer(forKey: "hudPos")   // 0 minimap altı, 1 minimap sağı, 2 üst orta, 3 alt orta
    var radarOpacity = UserDefaults.standard.object(forKey: "radarOpacity") as? Double ?? 1.0
    var showInCapture = UserDefaults.standard.bool(forKey: "showInCapture")
    var lockedTarget: [String: Any]? = nil
    var lastTrackAt = Date.distantPast
    var radarStale = false
    var winOwner = UserDefaults.standard.string(forKey: "winOwner") ?? ""   // boş = otomatik (Wine / Genshin)
    var winTitle = UserDefaults.standard.string(forKey: "winTitle") ?? ""
    var guideMode = 0
    var guideImgURL = ""
    var pureNearest = UserDefaults.standard.object(forKey: "pureNearest") as? Bool ?? true
    var layerMode = UserDefaults.standard.object(forKey: "layerMode") as? Int ?? 1   // 0 yalnız mevcut, 1 mevcut öncelikli, 2 hepsi eşit
    var radarRound = UserDefaults.standard.bool(forKey: "radarRound")
    var normalSize = CGSize(width: 250, height: 230)
    var radarEnabled = true
    var saved: [String: CGPoint] = [:]
    var editing = false {
        didSet {
            win.ignoresMouseEvents = !editing
            radarWin.ignoresMouseEvents = !editing
            guideWin.ignoresMouseEvents = !editing
            guide.editing = editing
            guide.needsDisplay = true
            hud.editing = editing
            radar.editing = editing
            hud.needsDisplay = true
            radar.needsDisplay = true
        }
    }

    func toast(_ s: String) {
        guard toastOn, let r = gameRect() else { return }
        toastView.text = s
        let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 14, weight: .semibold)]
        let w = max(140, (s as NSString).size(withAttributes: a).width + 36)
        toastWin.setContentSize(NSSize(width: w, height: 36))
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        toastWin.setFrameOrigin(NSPoint(x: r.midX - w / 2, y: primaryH - r.minY - 120 - 36))
        toastWin.orderFrontRegardless()
        toastTimer?.invalidate()
        toastTimer = Timer.scheduledTimer(withTimeInterval: 1.6, repeats: false) { [weak self] _ in self?.toastWin.orderOut(nil) }
    }

    func resetLayout() {
        saved.removeAll()
        UserDefaults.standard.removeObject(forKey: "hudOff")
        UserDefaults.standard.removeObject(forKey: "radarOff")
    }

    func place(_ w: NSWindow, key: String, defaultOff: CGPoint, r: CGRect, primaryH: CGFloat, show: Bool) {
        guard show || editing else { w.orderOut(nil); return }
        if editing && w.isVisible {
            let o = CGPoint(x: w.frame.minX - r.minX, y: (primaryH - w.frame.maxY) - r.minY)
            saved[key] = o
            UserDefaults.standard.set([Double(o.x), Double(o.y)], forKey: key)
        } else {
            let o = saved[key] ?? defaultOff
            w.setFrameOrigin(NSPoint(x: r.minX + o.x, y: primaryH - (r.minY + o.y) - w.frame.height))
        }
        w.orderFrontRegardless()
    }

    static func makeWindow(_ v: NSView) -> NSWindow {
        let w = NSWindow(contentRect: v.frame, styleMask: .borderless, backing: .buffered, defer: false)
        w.isOpaque = false
        w.backgroundColor = .clear
        w.hasShadow = false
        w.ignoresMouseEvents = true
        w.isMovableByWindowBackground = true
        w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
        w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        w.contentView = v
        return w
    }

    init() {
        win = Overlay.makeWindow(hud)
        radarWin = Overlay.makeWindow(radar)
        guideWin = Overlay.makeWindow(guide)
        toastWin = Overlay.makeWindow(toastView)
        let ud = UserDefaults.standard
        if let a = ud.array(forKey: "radarSize") as? [Double], a.count == 2 {
            radarWin.setContentSize(NSSize(width: a[0], height: a[1]))
            normalSize = CGSize(width: a[0], height: a[1])
        }
        if ud.object(forKey: "radarZoom") != nil { radar.zoom = ud.double(forKey: "radarZoom") }
        radar.showPins = ud.bool(forKey: "radarPins")
        for key in ["hudOff", "radarOff"] {
            if let a = UserDefaults.standard.array(forKey: key) as? [Double], a.count == 2 {
                saved[key] = CGPoint(x: a[0], y: a[1])
            }
        }
        let t = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.step() }
        RunLoop.main.add(t, forMode: .common)
    }

    func fetch(_ url: String, _ done: @escaping ([String: Any]) -> Void) {
        guard let u = URL(string: url) else { return }
        var req = URLRequest(url: u)
        req.timeoutInterval = 1
        URLSession.shared.dataTask(with: req) { data, _, _ in
            if let d = data, let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                DispatchQueue.main.async { done(o) }
            }
        }.resume()
    }

    func gameWindow() -> (CGRect, CGWindowID)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for w in list {
            let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
            let name = (w[kCGWindowName as String] as? String) ?? ""
            let match: Bool
            if winTitle.isEmpty {
                match = owner.lowercased().contains("wine") && name.contains("Genshin")
            } else {
                match = owner == winOwner && name.localizedCaseInsensitiveContains(winTitle)
            }
            if match,
               let d = w[kCGWindowBounds as String] as? NSDictionary,
               let r = CGRect(dictionaryRepresentation: d as CFDictionary) {
                let id = (w[kCGWindowNumber as String] as? NSNumber)?.uint32Value ?? 0
                return (r, id)
            }
        }
        return nil
    }

    func gameRect() -> CGRect? { gameWindow()?.0 }

    func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    func step() {
        tick += 1
        fetch("http://127.0.0.1:8777/pose") { self.pose = $0; self.refresh() }
        if tick == 20 || tick % 100 == 0 { sendSettings() }
        if radar.showPins && tick % 10 == 0 {
            httpGetJSON("http://127.0.0.1:8777/pins") { any in
                if let arr = any as? [[String: Any]] { self.updatePins(arr) }
            }
        }
        guard CGPreflightScreenCaptureAccess(), let r = gameRect() else {
            win.orderOut(nil); radarWin.orderOut(nil); return
        }
        let ideal = r.width * 9.0 / 16.0
        let off = (r.height - ideal >= 0 && r.height - ideal <= 64) ? r.height - ideal : 0
        let primaryH = NSScreen.screens.first?.frame.height ?? 0
        let sc = r.width / 1920.0
        var hudDef = CGPoint(x: 20, y: off + 330)
        switch hudPos {
        case 1: hudDef = CGPoint(x: 290 * sc, y: off + 40 * sc)
        case 2: hudDef = CGPoint(x: (r.width - hud.frame.width) / 2, y: off + 14)
        case 3: hudDef = CGPoint(x: (r.width - hud.frame.width) / 2, y: r.height - hud.frame.height - 110)
        default: break
        }
        for w in [win, radarWin, guideWin, toastWin] { w.sharingType = showInCapture ? .readOnly : .none }
        radarWin.alphaValue = CGFloat(radarOpacity) * (radarStale ? 0.55 : 1.0)
        place(win, key: "hudOff", defaultOff: hudDef, r: r, primaryH: primaryH, show: enabled)
        radar.isRound = radarRound
        if radarRound {
            // oyunun kendi minimap'inin (1920x1080'de merkez 168,124; çap ~212) tam üstüne oturur
            let f = r.width / 1920.0
            let d = 212.0 * f
            if abs(radarWin.frame.width - d) > 0.5 { radarWin.setContentSize(NSSize(width: d, height: d)) }
            let topCG = r.minY + off + (124.0 - 106.0) * f
            radarWin.setFrameOrigin(NSPoint(x: r.minX + (168.0 - 106.0) * f, y: primaryH - topCG - d))
            if radarEnabled { radarWin.orderFrontRegardless() } else { radarWin.orderOut(nil) }
        } else {
            if !editing && radarWin.frame.size != normalSize { radarWin.setContentSize(normalSize) }
            place(radarWin, key: "radarOff", defaultOff: CGPoint(x: 20, y: r.height - radar.frame.height - 90),
                  r: r, primaryH: primaryH, show: radarEnabled)
        }
        place(guideWin, key: "guideOff", defaultOff: CGPoint(x: 20, y: off + 402), r: r, primaryH: primaryH,
              show: guideMode > 0 && guide.hasContent)
        if editing && !radarRound {
            normalSize = radar.frame.size
            UserDefaults.standard.set([Double(radar.frame.width), Double(radar.frame.height)], forKey: "radarSize")
        }
    }

    func sendSettings() {
        httpGet("http://127.0.0.1:8777/setting?pure=\(pureNearest ? 1 : 0)&layer=\(layerMode)") { _ in }
    }

    func cycleGuide() {
        guideMode = (guideMode + 1) % 3
        layoutGuide()
    }

    func layoutGuide() {
        let withImage = guideMode == 2
        let w: CGFloat = withImage ? 440 : 340
        let imgH: CGFloat = (withImage && guide.image != nil) ? 220 : 0
        let textH: CGFloat = imgH > 0 ? 70 : 96
        guide.imgH = imgH
        guide.textH = textH
        let h = 46 + (imgH > 0 ? imgH + 10 : 0) + textH + 14
        guideWin.setContentSize(NSSize(width: w, height: h))
        guide.needsDisplay = true
    }

    func cleanText(_ html: String) -> String {
        var t = html.replacingOccurrences(of: "<br\\s*/?>", with: "\n", options: [.regularExpression, .caseInsensitive])
        t = t.replacingOccurrences(of: "</p>", with: "\n", options: .caseInsensitive)
        t = t.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: "&nbsp;", with: " ").replacingOccurrences(of: "&amp;", with: "&")
        t = t.replacingOccurrences(of: "\\n{3,}", with: "\n\n", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var detailCache: [String: (desc: String, img: String)] = [:]
    var detailPending = Set<String>()

    // HoYoLAB nokta ayrıntısı (açıklama + görsel): v1/map/point/info
    func fetchDetail(_ id: String, _ map: Int) {
        guard !detailPending.contains(id), detailCache[id] == nil else { return }
        detailPending.insert(id)
        guard let u = URL(string: "https://sg-public-api.hoyolab.com/common/map_user/ys_obc/v1/map/point/info?point_id=\(id)&map_id=\(map)&app_sn=ys_obc&lang=en-us") else { return }
        var r = URLRequest(url: u)
        r.timeoutInterval = 8
        r.setValue("https://act.hoyolab.com", forHTTPHeaderField: "Origin")
        r.setValue("https://act.hoyolab.com/", forHTTPHeaderField: "Referer")
        URLSession.shared.dataTask(with: r) { data, _, _ in
            var desc = ""
            var img = ""
            if let d = data,
               let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any],
               let info = (o["data"] as? [String: Any])?["info"] as? [String: Any] {
                for k in ["content", "description", "desc", "remark"] {
                    if let s = info[k] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        desc = s
                        break
                    }
                }
                for k in ["picture", "pic", "image", "img", "cover", "images"] {
                    if let s = info[k] as? String, s.hasPrefix("http") { img = s; break }
                    if let a = info[k] as? [String], let f = a.first, f.hasPrefix("http") { img = f; break }
                }
                if img.isEmpty,
                   let re = try? NSRegularExpression(pattern: "https://[^\\s\"'<>)\\]]+\\.(png|jpe?g|webp|gif)[^\\s\"'<>)\\]]*",
                                                      options: [.caseInsensitive]) {
                    let ns = desc as NSString
                    if let m = re.firstMatch(in: desc, range: NSRange(location: 0, length: ns.length)) {
                        img = ns.substring(with: m.range)
                    }
                }
            }
            DispatchQueue.main.async {
                self.detailPending.remove(id)
                self.detailCache[id] = (desc, img)
                self.guideImgURL = "~"
                self.updateGuide()
            }
        }.resume()
    }

    func updateGuide() {
        guard let t = target else {
            if guide.hasContent { guide.title = ""; guide.text = ""; guide.image = nil; guideImgURL = "" }
            return
        }
        guide.title = (t["name"] as? String) ?? ""
        var descRaw = (t["description"] as? String) ?? ""
        var img = (t["image_url"] as? String) ?? ""
        let tid = (t["id"] as? String) ?? ""
        if (descRaw.isEmpty || img.isEmpty), !tid.isEmpty, tid.allSatisfy({ $0.isNumber }) {
            if let c = detailCache[tid] {
                if descRaw.isEmpty { descRaw = c.desc }
                if img.isEmpty { img = c.img }
            } else {
                fetchDetail(tid, Int(num(t["map_id"]) ?? 2))
            }
        }
        let desc = cleanText(descRaw)
        guide.text = desc.isEmpty ? "(Bu nokta için açıklama yok)" : desc
        if img != guideImgURL {
            guideImgURL = img
            guide.image = nil
            if !img.isEmpty, URL(string: img) != nil {
                httpGet(img) { data in
                    guard let d = data, let im = NSImage(data: d) else { return }
                    DispatchQueue.main.async {
                        if self.guideImgURL == img {
                            self.guide.image = im
                            self.layoutGuide()
                        }
                    }
                }
            }
            layoutGuide()
        }
        guide.needsDisplay = true
    }

    func updatePins(_ arr: [[String: Any]]) {
        let map = Int(num(pose["map_id"]) ?? 2)
        let pu = (pose["is_underground"] as? Bool) ?? false
        func fl(_ v: Any?) -> String? {
            guard let v = v, !(v is NSNull) else { return nil }
            return "\(v)"
        }
        let pf = fl(pose["floor_id"])
        var out: [(Double, Double, Int, Bool)] = []
        for p in arr {
            guard let lat = num(p["lat"]), let lng = num(p["lng"]) else { continue }
            if Int(num(p["m"]) ?? 2) != map { continue }
            let u = (p["u"] as? Bool) ?? false
            let f = fl(p["f"])
            let same = (u == pu) && (pf == nil || f == nil || pf == f)
            out.append((lng, lat, Int(num(p["k"]) ?? 0), same))
        }
        radar.pins = out
        radar.needsDisplay = true
    }

    func setPins(_ on: Bool) {
        radar.showPins = on
        UserDefaults.standard.set(on, forKey: "radarPins")
        if !on { radar.pins = [] }
        radar.needsDisplay = true
    }

    func cycleZoom() {
        let levels = [0.5, 1.0, 1.5, 0.0, -0.5]
        let idx = levels.firstIndex(where: { abs($0 - radar.zoom) < 0.01 }) ?? 0
        radar.zoom = levels[(idx + 1) % levels.count]
        UserDefaults.standard.set(radar.zoom, forKey: "radarZoom")
        radar.needsDisplay = true
    }

    func refresh() {
        target = lockedTarget ?? (pose["target"] as? [String: Any])
        updateGuide()
        let st = pose["state"] as? String ?? ""
        let lat = num(pose["lat"]), lng = num(pose["lng"])
        hud.tracking = (st == "TRACKING") && lat != nil && lng != nil
        hud.hasTarget = false
        if hud.tracking, let t = target, let tl = num(t["lat"]), let tg = num(t["lng"]), let la = lat, let ln = lng {
            let sameMap = (num(t["map_id"]) ?? 2) == (num(pose["map_id"]) ?? 2)
            if sameMap {
                let dx = tg - ln, dy = tl - la
                let bearing = (atan2(dx, -dy) * 180 / Double.pi).truncatingRemainder(dividingBy: 360)
                let heading = num(pose["view_heading"]) ?? num(pose["camera_heading"]) ?? num(pose["body_heading"]) ?? 0
                var d = (bearing - heading + 180).truncatingRemainder(dividingBy: 360)
                if d < 0 { d += 360 }
                hud.delta = d - 180
                hud.dist = hypot(dx, dy)
                hud.targetName = (lockedTarget != nil ? "🔒 " : "") + ((t["name"] as? String) ?? "")
                hud.hasTarget = true
            }
        }
        hud.needsDisplay = true

        if hud.tracking { lastTrackAt = Date() }
        // Konum uzun süre bulunamazsa haritayı açıp kapatmayı hatırlat (M ile otomatik eşitleme)
        let mapOpen = (pose["map_open"] as? Bool) ?? false
        let waitingFix = st == "RELOCATING" || (st == "LOST" && (pose["reason"] as? String) == "no_anchor")
        if waitingFix && !mapOpen {
            if lostSince == nil { lostSince = Date() }
            if let ls = lostSince, Date().timeIntervalSince(ls) > 4, Date().timeIntervalSince(lastLostHint) > 25 {
                lastLostHint = Date()
                toast("Konum bulunamadı — M ile haritayı açıp kapat")
            }
        } else if st != "LOST" || mapOpen {
            lostSince = nil
        }
        // konum kaybolunca (su altı vb.) radar son bilinen yerde 90 sn kadar kalır; takip dönünce hemen güncellenir
        radarStale = !hud.tracking && Date().timeIntervalSince(lastTrackAt) < 90
        radar.hasPos = hud.tracking || radarStale
        radar.underground = (pose["is_underground"] as? Bool) ?? false
        if let f = pose["floor"] as? [String: Any],
           let gid = num(f["gid"]), let fid = num(f["fid"]),
           let a = num(f["min_lng"]), let b = num(f["max_lng"]),
           let c = num(f["min_lat"]), let d = num(f["max_lat"]) {
            radar.floor = FloorInfo(gid: Int(gid), fid: Int(fid), minLng: a, maxLng: b, minLat: c, maxLat: d,
                                    reflect: (f["reflect"] as? Bool) ?? false)
        } else {
            radar.floor = nil
        }
        if hud.tracking, let la = lat, let ln = lng {
            radar.px = ln
            radar.py = la
            radar.mapId = Int(num(pose["map_id"]) ?? 2)
            radar.heading = num(pose["body_heading"]) ?? num(pose["camera_heading"]) ?? num(pose["view_heading"]) ?? 0
            radar.viewHeading = num(pose["view_heading"]) ?? num(pose["camera_heading"]) ?? num(pose["body_heading"]) ?? 0
            if let t = target, let tl = num(t["lat"]), let tg = num(t["lng"]),
               (num(t["map_id"]) ?? 2) == (num(pose["map_id"]) ?? 2) {
                radar.target = (tg, tl)
            } else { radar.target = nil }
        }
        radar.needsDisplay = true
    }
}

final class Controller: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    var logLines: [String] = []
    var winChoices: [(String, String)] = []
    var item: NSStatusItem!
    var core: Process?
    var quitting = false
    var pinsItem = NSMenuItem()
    var roundItem = NSMenuItem()
    var pureItem = NSMenuItem()
    var layerItem = NSMenuItem()
    var paused = false
    var activity: NSObjectProtocol?
    let overlay = Overlay()
    let statusLine = NSMenuItem(title: "Başlatılıyor…", action: nil, keyEquivalent: "")
    let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("GenshinHelperMac")

    func applicationDidFinishLaunching(_ n: Notification) {
        // Arka plana alınınca macOS'un uygulamayı uyutmasını (App Nap) engelle
        activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiatedAllowingIdleSystemSleep, .latencyCritical],
                                                         reason: "Oyun konumu takibi")
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "GH ○"
        let menu = NSMenu()
        statusLine.isEnabled = false
        menu.addItem(statusLine)
        menu.addItem(.separator())
        func add(_ title: String, _ sel: Selector, _ key: String = "") {
            let it = NSMenuItem(title: title, action: sel, keyEquivalent: key)
            it.target = self
            menu.addItem(it)
        }
        add("Pencereyi göster", #selector(showPanel))
        menu.addItem(.separator())
        add("Göstergeyi aç / kapat", #selector(toggleHUD))
        add("Radarı aç / kapat", #selector(toggleRadar))
        add("Hedefi kilitle / kilidi aç", #selector(toggleLock))
        add("Takibi duraklat", #selector(togglePause(_:)))
        menu.addItem(.separator())
        add("Çıkış", #selector(Controller.quit), "q")
        item.menu = menu
        gController = self
        if !CGPreflightScreenCaptureAccess() { _ = CGRequestScreenCaptureAccess() }
        let mainMenu = NSMenu()
        let appItem = NSMenuItem()
        mainMenu.addItem(appItem)
        let appMenu = NSMenu()
        let qi = NSMenuItem(title: "Genshin Helper Mac'ten çık", action: #selector(Controller.quit), keyEquivalent: "q")
        qi.target = self
        appMenu.addItem(qi)
        appMenu.addItem(NSMenuItem(title: "Pencereyi kapat (menü çubuğuna küçült)", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        appItem.submenu = appMenu
        NSApp.mainMenu = mainMenu
        installHotKeys()
        showPanel()
        DispatchQueue.global().async { self.prepareData(); self.startCore() }
    }

    func setStatus(_ text: String, tracking: Bool) {
        DispatchQueue.main.async {
            self.statusLine.title = text
            self.item.button?.title = tracking ? "GH ●" : "GH ○"
        }
    }

    func run(_ path: String, _ args: [String]) -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        try? p.run()
        p.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    }

    // Harita verisi: ilk açılışta Wine'daki Genshin-Helper klasöründen kopyalanır.
    func prepareData() {
        let data = support.appendingPathComponent("data")
        if FileManager.default.fileExists(atPath: data.appendingPathComponent("multimap_v4.json").path) { return }
        setStatus("Harita verisi aranıyor…", tracking: false)
        let prefixes = NSHomeDirectory() + "/Library/Application Support/MacGacha/Prefixes"
        let found = run("/usr/bin/find", [prefixes, "-name", "multimap_v4.json", "-path", "*GenshinHelper*"])
            .split(separator: "\n").first.map(String.init)
        guard let f = found else {
            try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
            setStatus("Harita verisi indiriliyor (ilk açılış, birkaç dakika sürebilir)…", tracking: false)
            return
        }
        try? FileManager.default.createDirectory(at: data, withIntermediateDirectories: true)
        _ = run("/bin/cp", ["-R", (f as NSString).deletingLastPathComponent + "/.", data.path])
    }

    @objc func toggleHUD() { overlay.enabled.toggle() }
    @objc func toggleRadar() { overlay.radarEnabled.toggle() }
    @objc func togglePins() {
        overlay.setPins(!overlay.radar.showPins)
        pinsItem.state = overlay.radar.showPins ? .on : .off
    }
    @objc func cycleRadarZoom() { overlay.cycleZoom() }
    @objc func toggleRound() {
        overlay.radarRound.toggle()
        UserDefaults.standard.set(overlay.radarRound, forKey: "radarRound")
        roundItem.state = overlay.radarRound ? .on : .off
    }
    @objc func togglePure() {
        overlay.pureNearest.toggle()
        UserDefaults.standard.set(overlay.pureNearest, forKey: "pureNearest")
        pureItem.state = overlay.pureNearest ? .on : .off
        overlay.sendSettings()
    }
    func layerTitle(_ m: Int) -> String {
        ["Katman: yalnız bulunduğum katman", "Katman: bulunduğum katman öncelikli", "Katman: tüm katmanlar eşit"][max(0, min(2, m))]
    }
    @objc func toggleLayer() {
        overlay.layerMode = (overlay.layerMode + 1) % 3
        UserDefaults.standard.set(overlay.layerMode, forKey: "layerMode")
        layerItem.title = layerTitle(overlay.layerMode)
        overlay.sendSettings()
    }
    @objc func toggleEdit(_ sender: NSMenuItem) {
        overlay.editing.toggle()
        sender.state = overlay.editing ? .on : .off
        sender.title = overlay.editing ? "Yerleşimi düzenle: BİTİR (tıkla)" : "Yerleşimi düzenle (sürükle)"
    }
    @objc func resetLayout() { overlay.resetLayout() }

    // ⌥ + tus: yalnizca oyun (wine) onde iken etkin
    func installHotKeys() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &spec, nil, nil)
        NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                          object: nil, queue: .main) { [weak self] _ in self?.syncHotKeys() }
        syncHotKeys()
    }

    func syncHotKeys() {
        let front = NSWorkspace.shared.frontmostApplication?.localizedName?.lowercased() ?? ""
        let sel = overlay.winOwner.lowercased()
        let isGame = sel.isEmpty ? front.contains("wine") : (front == sel)
        if isGame {
            guard hotKeyRefs.isEmpty else { return }
            for d in hkDefs {
                let b = hkBinding(d.id)
                var ref: EventHotKeyRef?
                let hid = EventHotKeyID(signature: 0x47484D43, id: d.id)
                if RegisterEventHotKey(UInt32(b.code), b.mods, hid, GetApplicationEventTarget(), 0, &ref) == noErr, let r = ref {
                    hotKeyRefs.append(r)
                }
            }
        } else {
            for r in hotKeyRefs { UnregisterEventHotKey(r) }
            hotKeyRefs.removeAll()
        }
    }

    func hotkey(_ id: UInt32) {
        let actions: [UInt32: (String, String)] = [2: ("next", "Pop"), 3: ("mark", "Glass"), 4: ("undo", "Funk"),
                                                    6: ("prev", "Pop"), 10: ("refresh", "Pop"), 11: ("skip", "Pop")]
        if id == 12 { saveDiagnostics(); return }
        if id == 13 { toggleLock(); playSound("Tink"); return }
        if id == 1 { overlay.enabled.toggle(); playSound("Tink"); overlay.toast(overlay.enabled ? "Gösterge açık" : "Gösterge gizli"); return }
        if id == 5 { overlay.cycleGuide(); playSound("Tink"); overlay.toast(["Rehber kapalı", "Rehber: yazı", "Rehber: yazı + görsel"][overlay.guideMode]); return }
        if id == 7 { overlay.radarEnabled.toggle(); playSound("Tink"); overlay.toast(overlay.radarEnabled ? "Radar açık" : "Radar gizli"); return }
        if id == 8 { overlay.cycleZoom(); playSound("Tink"); overlay.toast("Radar yakınlığı değişti"); return }
        if id == 9 { togglePins(); playSound("Tink"); overlay.toast(overlay.radar.showPins ? "Tüm noktalar gösteriliyor" : "Noktalar gizli"); return }
        guard let (action, sound) = actions[id] else { return }
        act(action, sound: sound)
    }

    // Hedef eylemleri (kısayol ve pencere düğmeleri ortak kullanır)
    func act(_ action: String, sound: String = "Pop") {
        if overlay.lockedTarget != nil, ["next", "prev", "skip", "refresh"].contains(action) {
            overlay.lockedTarget = nil
            overlay.toast("Hedef kilidi açıldı")
        }
        guard let url = URL(string: "http://127.0.0.1:8765/nav_command") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["action": action]
        // işaretle: ekranda gösterilen (kilitliyse kilitli) hedefi işaretle
        if action == "mark", let pid = overlay.target?["id"] as? String, !pid.isEmpty { body["pin_id"] = pid }
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        req.timeoutInterval = 2
        URLSession.shared.dataTask(with: req).resume()
        playSound(sound)
        if action == "mark", overlay.lockedTarget != nil {
            overlay.lockedTarget = nil
            overlay.toast("İşaretlendi · kilit açıldı")
            return
        }
        let toasts = ["next": "Sonraki hedef", "prev": "Önceki hedef", "mark": "İşaretlendi", "undo": "Son işaret geri alındı",
                      "refresh": "En yakın hedef yenilendi", "skip": "Hedef atlandı"]
        if let t = toasts[action] { overlay.toast(t) }
    }

    @objc func toggleLock() {
        if overlay.lockedTarget != nil {
            overlay.lockedTarget = nil
            overlay.toast("Hedef kilidi açıldı")
        } else if let t = overlay.target {
            overlay.lockedTarget = t
            overlay.toast("Hedef kilitlendi: " + String(((t["name"] as? String) ?? "").prefix(24)))
        } else {
            overlay.toast("Kilitlenecek hedef yok")
        }
        overlay.refresh()
    }

    @objc func restartCore() {
        core?.terminate()
    }

    func startCore() {
        guard !quitting else { return }
        let res = Bundle.main.resourceURL!
        let p = Process()
        p.executableURL = res.appendingPathComponent("gh-mac")
        p.arguments = ["--data-dir", support.appendingPathComponent("data").path,
                       "--capture", res.appendingPathComponent("gh-capture").path,
                       "--title", overlay.winTitle.isEmpty ? "Genshin Impact" : overlay.winTitle,
                       "--owner", overlay.winTitle.isEmpty ? "wine" : overlay.winOwner]
        let err = Pipe()
        p.standardError = err
        err.fileHandleForReading.readabilityHandler = { h in
            let d = h.availableData
            guard !d.isEmpty, let s = String(data: d, encoding: .utf8) else { return }
            let lines = s.split(separator: "\n").map(String.init)
            DispatchQueue.main.async {
                self.logLines.append(contentsOf: lines)
                if self.logLines.count > 400 { self.logLines.removeFirst(self.logLines.count - 400) }
            }
            if let last = s.split(separator: "\n").last {
                let line = String(last)
                let tracking = line.contains("| TRACKING")
                if tracking || line.contains("| LOST") || line.contains("bekleniyor") || line.contains("hazir") {
                    self.setStatus(String(line.suffix(70)), tracking: tracking)
                }
            }
        }
        p.terminationHandler = { _ in
            err.fileHandleForReading.readabilityHandler = nil
            if self.quitting || self.paused { return }
            self.setStatus("Yeniden başlatılıyor…", tracking: false)
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) { self.startCore() }
        }
        do {
            try p.run()
            core = p
        } catch {
            setStatus("Başlatılamadı: \(error.localizedDescription)", tracking: false)
        }
    }

    @objc func pick(_ s: NSMenuItem) {
        let p = ((s.representedObject as? String) ?? "").split(separator: ":").map(String.init)
        guard p.count == 2 else { return }
        let ud = UserDefaults.standard
        switch p[0] {
        case "hudpos":
            overlay.hudPos = Int(p[1]) ?? 0
            ud.set(overlay.hudPos, forKey: "hudPos")
            overlay.saved.removeValue(forKey: "hudOff")
            ud.removeObject(forKey: "hudOff")
        case "opac":
            overlay.radarOpacity = Double(p[1]) ?? 1.0
            ud.set(overlay.radarOpacity, forKey: "radarOpacity")
        case "vol":
            ud.set(Double(p[1]) ?? 0.5, forKey: "soundVol")
            playSound("Pop")
        default: break
        }
        if let items = s.menu?.items { for it in items { it.state = (it === s) ? .on : .off } }
    }
    @objc func toggleSound(_ s: NSMenuItem) {
        let on = !(UserDefaults.standard.object(forKey: "soundOn") == nil || UserDefaults.standard.bool(forKey: "soundOn"))
        UserDefaults.standard.set(on, forKey: "soundOn")
        s.state = on ? .on : .off
        if on { playSound("Tink") }
    }
    @objc func toggleToast(_ s: NSMenuItem) {
        overlay.toastOn.toggle()
        UserDefaults.standard.set(overlay.toastOn, forKey: "toastOn")
        s.state = overlay.toastOn ? .on : .off
    }
    @objc func toggleCapture(_ s: NSMenuItem) {
        overlay.showInCapture.toggle()
        UserDefaults.standard.set(overlay.showInCapture, forKey: "showInCapture")
        s.state = overlay.showInCapture ? .on : .off
    }
    @objc func togglePause(_ s: Any?) {
        paused.toggle()
        for it in item.menu?.items ?? [] where it.action == #selector(togglePause(_:)) {
            it.title = paused ? "Takibi sürdür" : "Takibi duraklat"
        }
        if paused {
            core?.terminate()
            setStatus("Duraklatıldı", tracking: false)
        } else {
            DispatchQueue.global().async { self.startCore() }
        }
    }
    @objc func openMap() {
        if let u = URL(string: "https://act.hoyolab.com/ys/app/interactive-map/index.html") { NSWorkspace.shared.open(u) }
    }
    @objc func openData() { NSWorkspace.shared.open(support) }

    // ---- Oyun penceresi seçici ----
    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        winChoices.removeAll()
        let auto = NSMenuItem(title: "Otomatik (Wine / MacGacha)", action: #selector(pickWindow(_:)), keyEquivalent: "")
        auto.target = self
        auto.tag = -1
        auto.state = overlay.winTitle.isEmpty ? .on : .off
        menu.addItem(auto)
        menu.addItem(.separator())
        let me = ProcessInfo.processInfo.processName
        if let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] {
            for w in list {
                let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
                let name = (w[kCGWindowName as String] as? String) ?? ""
                guard !name.isEmpty, owner != me, (w[kCGWindowLayer as String] as? Int) == 0,
                      let d = w[kCGWindowBounds as String] as? NSDictionary,
                      let r = CGRect(dictionaryRepresentation: d as CFDictionary),
                      r.width >= 400, r.height >= 300 else { continue }
                let it = NSMenuItem(title: "\(owner) — \(name)", action: #selector(pickWindow(_:)), keyEquivalent: "")
                it.target = self
                it.tag = winChoices.count
                it.state = (owner == overlay.winOwner && name == overlay.winTitle) ? .on : .off
                winChoices.append((owner, name))
                menu.addItem(it)
            }
        }
    }

    @objc func pickWindow(_ s: NSMenuItem) {
        let ud = UserDefaults.standard
        if s.tag < 0 || s.tag >= winChoices.count {
            overlay.winOwner = ""
            overlay.winTitle = ""
        } else {
            overlay.winOwner = winChoices[s.tag].0
            overlay.winTitle = winChoices[s.tag].1
        }
        ud.set(overlay.winOwner, forKey: "winOwner")
        ud.set(overlay.winTitle, forKey: "winTitle")
        for r in hotKeyRefs { UnregisterEventHotKey(r) }
        hotKeyRefs.removeAll()
        syncHotKeys()
        overlay.toast(overlay.winTitle.isEmpty ? "Pencere: otomatik" : "Pencere: \(overlay.winTitle)")
        core?.terminate()   // yeni başlıkla otomatik yeniden başlar
    }

    // ---- Tanılama paketi ----
    @objc func saveDiagnostics() {
        let fm = FileManager.default
        let df = DateFormatter()
        df.dateFormat = "yyyyMMdd-HHmmss"
        let dir = support.appendingPathComponent("diagnostics/diag-" + df.string(from: Date()))
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        overlay.toast("Tanılama hazırlanıyor…")
        try? logLines.joined(separator: "\n").write(to: dir.appendingPathComponent("log.txt"), atomically: true, encoding: .utf8)
        let ud = UserDefaults.standard
        var info = "macOS: \(ProcessInfo.processInfo.operatingSystemVersionString)\n"
        info += "Ekran Kaydi izni: \(CGPreflightScreenCaptureAccess())\n"
        info += "Pencere secimi: \(overlay.winTitle.isEmpty ? "otomatik (wine)" : overlay.winOwner + " / " + overlay.winTitle)\n"
        let gw = overlay.gameWindow()
        if let g = gw { info += "Oyun penceresi: \(g.0) id=\(g.1)\n" } else { info += "Oyun penceresi bulunamadi\n" }
        info += "Ayarlar: hudPos=\(overlay.hudPos) radarRound=\(overlay.radarRound) layerMode=\(overlay.layerMode) pureNearest=\(overlay.pureNearest) radarOpacity=\(overlay.radarOpacity) showInCapture=\(overlay.showInCapture)\n"
        info += "Kayitli konumlar: hudOff=\(String(describing: ud.array(forKey: "hudOff"))) radarOff=\(String(describing: ud.array(forKey: "radarOff")))\n"
        try? info.write(to: dir.appendingPathComponent("info.txt"), atomically: true, encoding: .utf8)
        let g = DispatchGroup()
        for (u, f) in [("http://127.0.0.1:8777/pose", "pose.json"), ("http://127.0.0.1:8765/status", "status.json")] {
            g.enter()
            httpGet(u) { d in
                if let d = d { try? d.write(to: dir.appendingPathComponent(f)) }
                g.leave()
            }
        }
        g.notify(queue: .global()) {
            if let (_, id) = gw {
                let png = dir.appendingPathComponent("oyun.png")
                _ = self.run("/usr/sbin/screencapture", ["-x", "-o", "-l", String(id), png.path])
                // oyuncu UID'si (sağ alt) karartılır
                if let data = try? Data(contentsOf: png), let rep = NSBitmapImageRep(data: data),
                   let ctx = NSGraphicsContext(bitmapImageRep: rep) {
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = ctx
                    NSColor.black.setFill()
                    NSRect(x: rep.size.width * 0.76, y: 0, width: rep.size.width * 0.24, height: rep.size.height * 0.055).fill()
                    NSGraphicsContext.restoreGraphicsState()
                    if let out = rep.representation(using: .png, properties: [:]) { try? out.write(to: png) }
                }
            }
            let zip = dir.path + ".zip"
            _ = self.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", dir.path, zip])
            try? fm.removeItem(at: dir)
            DispatchQueue.main.async {
                self.overlay.toast("Tanılama kaydedildi")
                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: zip)])
            }
        }
    }

    // ---------- Küçük uygulama penceresi ----------
    var panel: NSWindow?
    var panelTimer: Timer?
    var ctl: [String: NSControl] = [:]
    var panelWins: [(String, String)] = []
    var recordingId: UInt32? = nil
    var recMonitor: Any? = nil
    let statusLbl = NSTextField(labelWithString: "")
    let targetLbl = NSTextField(labelWithString: "")
    let vols: [Double] = [0.25, 0.5, 0.75, 1.0]
    let opacs: [Double] = [0.5, 0.7, 0.85, 1.0]

    func mkLabel(_ t: String, bold: Bool = false) -> NSTextField {
        let l = NSTextField(labelWithString: t)
        l.font = bold ? NSFont.boldSystemFont(ofSize: 12) : NSFont.systemFont(ofSize: 12)
        return l
    }
    func mkButton(_ title: String, _ id: String) -> NSButton {
        let b = NSButton(title: title, target: self, action: #selector(pn(_:)))
        b.bezelStyle = .rounded
        b.identifier = NSUserInterfaceItemIdentifier(id)
        ctl[id] = b
        return b
    }
    func mkCheck(_ title: String, _ id: String) -> NSButton {
        let b = NSButton(checkboxWithTitle: title, target: self, action: #selector(pn(_:)))
        b.identifier = NSUserInterfaceItemIdentifier(id)
        ctl[id] = b
        return b
    }
    func mkPopup(_ items: [String], _ id: String) -> NSPopUpButton {
        let p = NSPopUpButton(frame: .zero, pullsDown: false)
        for t in items { p.menu?.addItem(NSMenuItem(title: t, action: nil, keyEquivalent: "")) }
        p.target = self
        p.action = #selector(pn(_:))
        p.identifier = NSUserInterfaceItemIdentifier(id)
        ctl[id] = p
        return p
    }
    func mkRow(_ vs: [NSView]) -> NSStackView {
        let r = NSStackView(views: vs)
        r.orientation = .horizontal
        r.spacing = 8
        return r
    }

    let statusDot = NSView()

    func mkCard(_ title: String, _ views: [NSView]) -> NSView {
        let box = NSBox()
        box.boxType = .custom
        box.cornerRadius = 10
        box.borderWidth = 1
        box.borderColor = NSColor.separatorColor
        box.fillColor = NSColor.controlBackgroundColor
        box.titlePosition = .noTitle
        box.contentViewMargins = .zero
        let head = NSTextField(labelWithString: title.uppercased())
        head.font = NSFont.systemFont(ofSize: 10.5, weight: .semibold)
        head.textColor = NSColor.secondaryLabelColor
        let st = NSStackView(views: [head] + views)
        st.orientation = .vertical
        st.alignment = .leading
        st.spacing = 9
        st.translatesAutoresizingMaskIntoConstraints = false
        let content = NSView()
        content.addSubview(st)
        NSLayoutConstraint.activate([
            st.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            st.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -12),
            st.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 14),
            st.trailingAnchor.constraint(lessThanOrEqualTo: content.trailingAnchor, constant: -14),
        ])
        box.contentView = content
        box.translatesAutoresizingMaskIntoConstraints = false
        box.widthAnchor.constraint(equalToConstant: 508).isActive = true
        return box
    }

    func symbolButton(_ title: String, _ id: String, _ sym: String) -> NSButton {
        let b = mkButton(title, id)
        if let img = NSImage(systemSymbolName: sym, accessibilityDescription: title) {
            b.image = img
            b.imagePosition = .imageLeading
        }
        return b
    }

    func buildPanel() {
        let tabs = NSTabView()
        tabs.translatesAutoresizingMaskIntoConstraints = false
        func tab(_ title: String, _ cards: [NSView]) {
            let ti = NSTabViewItem(identifier: title)
            ti.label = title
            let box = NSView()
            let st = NSStackView(views: cards)
            st.orientation = .vertical
            st.alignment = .leading
            st.spacing = 12
            st.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(st)
            NSLayoutConstraint.activate([
                st.topAnchor.constraint(equalTo: box.topAnchor, constant: 12),
                st.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 12),
            ])
            ti.view = box
            tabs.addTabViewItem(ti)
        }
        statusLbl.lineBreakMode = .byTruncatingTail
        statusLbl.maximumNumberOfLines = 1
        statusLbl.font = NSFont.systemFont(ofSize: 12)
        statusLbl.textColor = NSColor.secondaryLabelColor
        statusLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        targetLbl.lineBreakMode = .byTruncatingTail
        targetLbl.maximumNumberOfLines = 1
        targetLbl.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        targetLbl.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        targetLbl.widthAnchor.constraint(lessThanOrEqualToConstant: 470).isActive = true

        tab("Genel", [
            mkCard("Hedef", [
                targetLbl,
                mkRow([symbolButton("Önceki", "prev", "chevron.left"), symbolButton("Sonraki", "next", "chevron.right"),
                       symbolButton("Atla", "skip", "forward.end"), symbolButton("Yenile", "refresh", "arrow.clockwise")]),
                mkRow([symbolButton("İşaretle", "mark", "checkmark.circle"), symbolButton("Geri al", "undo", "arrow.uturn.backward"),
                       symbolButton("Rehber", "guide", "map"), symbolButton("Kilitle", "lock", "lock")]),
            ]),
            mkCard("Göstergeler", [
                mkCheck("Gösterge (pusula)", "hud"), mkCheck("Radar", "radar"),
                mkCheck("Tüm seçili noktaları radarda göster", "pins"),
            ]),
            mkCard("Hedef seçimi", [
                mkCheck("Sadece en yakın (öncelik yok)", "pure"),
                mkRow([mkLabel("Katman:"), mkPopup(["Yalnız bulunduğum katman", "Bulunduğum katman öncelikli", "Tüm katmanlar eşit"], "layer")]),
                mkCheck("Takip çalışıyor", "run"),
            ]),
        ])
        tab("Görünüm", [
            mkCard("Radar ve gösterge", [
                mkCheck("Yuvarlak radar (oyunun minimap'i üstünde)", "round"),
                mkRow([mkLabel("Gösterge konumu:"), mkPopup(["Minimap altı", "Minimap sağı", "Üst orta", "Alt orta"], "hudpos")]),
                mkRow([mkLabel("Radar saydamlığı:"), mkPopup(["%50", "%70", "%85", "%100"], "opac")]),
                mkRow([symbolButton("Yerleşimi düzenle (sürükle)", "edit", "arrow.up.and.down.and.arrow.left.and.right"),
                       symbolButton("Sıfırla", "reset", "arrow.counterclockwise")]),
            ]),
            mkCard("Bildirim ve ses", [
                mkCheck("Ekran bildirimleri (toast)", "toast"),
                mkCheck("Ses", "sound"),
                mkRow([mkLabel("Ses seviyesi:"), mkPopup(["%25", "%50", "%75", "%100"], "vol")]),
            ]),
            mkCard("Kayıt / yayın", [mkCheck("Yayında / ekran kaydında göster", "capture")]),
        ])
        let hint = mkLabel("Bir kutuya tıkla, sonra yeni tuş kombinasyonuna bas. Esc iptal. Kısayollar yalnız oyun öndeyken çalışır.")
        hint.maximumNumberOfLines = 0
        hint.lineBreakMode = .byWordWrapping
        hint.preferredMaxLayoutWidth = 470
        hint.textColor = NSColor.secondaryLabelColor
        var hkRows: [NSView] = [hint]
        for d in hkDefs {
            let l = mkLabel(d.title)
            l.widthAnchor.constraint(equalToConstant: 220).isActive = true
            let b = mkButton(hkLabelFor(d.id), "hk\(d.id)")
            b.widthAnchor.constraint(equalToConstant: 160).isActive = true
            hkRows.append(mkRow([l, b]))
        }
        hkRows.append(mkButton("Varsayılana döndür", "hkreset"))
        tab("Kısayollar", [mkCard("Kısayol tuşları", hkRows)])
        let winPop = mkPopup(["Otomatik (Wine / MacGacha)"], "win")
        winPop.widthAnchor.constraint(equalToConstant: 280).isActive = true
        tab("Araçlar", [
            mkCard("Oyun penceresi", [mkRow([winPop, mkButton("Listeyi yenile", "winrefresh")])]),
            mkCard("Araçlar", [
                symbolButton("Tanılama paketi kaydet", "diag", "stethoscope"),
                symbolButton("HoYoLAB haritasını aç", "map", "globe"),
                symbolButton("Veri klasörünü aç", "data", "folder"),
                symbolButton("Takibi yeniden başlat", "restart", "arrow.triangle.2.circlepath"),
            ]),
            mkCard("Uygulama", [
                symbolButton("Pencereyi menü çubuğuna küçült", "hide", "arrow.down.right.and.arrow.up.left"),
                symbolButton("Uygulamadan çık", "quit", "power"),
            ]),
        ])

        // Üst başlık: simge, ad, durum noktası + durum metni
        let header = NSView()
        header.translatesAutoresizingMaskIntoConstraints = false
        let icon = NSImageView()
        if let img = NSImage(systemSymbolName: "scope", accessibilityDescription: nil) {
            icon.image = img
            icon.contentTintColor = NSColor.controlAccentColor
            icon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 30, weight: .medium)
        }
        icon.translatesAutoresizingMaskIntoConstraints = false
        let title = NSTextField(labelWithString: "Genshin Helper")
        title.font = NSFont.systemFont(ofSize: 20, weight: .semibold)
        title.translatesAutoresizingMaskIntoConstraints = false
        statusDot.wantsLayer = true
        statusDot.layer?.cornerRadius = 5
        statusDot.layer?.backgroundColor = NSColor.systemGray.cgColor
        statusDot.translatesAutoresizingMaskIntoConstraints = false
        statusLbl.translatesAutoresizingMaskIntoConstraints = false
        header.addSubview(icon); header.addSubview(title); header.addSubview(statusDot); header.addSubview(statusLbl)
        NSLayoutConstraint.activate([
            icon.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 20),
            icon.centerYAnchor.constraint(equalTo: header.centerYAnchor),
            icon.widthAnchor.constraint(equalToConstant: 38), icon.heightAnchor.constraint(equalToConstant: 38),
            title.leadingAnchor.constraint(equalTo: icon.trailingAnchor, constant: 10),
            title.topAnchor.constraint(equalTo: header.topAnchor, constant: 8),
            statusDot.leadingAnchor.constraint(equalTo: title.leadingAnchor),
            statusDot.centerYAnchor.constraint(equalTo: statusLbl.centerYAnchor),
            statusDot.widthAnchor.constraint(equalToConstant: 10), statusDot.heightAnchor.constraint(equalToConstant: 10),
            statusLbl.leadingAnchor.constraint(equalTo: statusDot.trailingAnchor, constant: 6),
            statusLbl.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 2),
            statusLbl.trailingAnchor.constraint(lessThanOrEqualTo: header.trailingAnchor, constant: -20),
        ])
        let root = NSView(frame: NSRect(x: 0, y: 0, width: 560, height: 680))
        root.addSubview(header)
        root.addSubview(tabs)
        NSLayoutConstraint.activate([
            header.topAnchor.constraint(equalTo: root.topAnchor, constant: 30),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            header.heightAnchor.constraint(equalToConstant: 64),
            tabs.topAnchor.constraint(equalTo: header.bottomAnchor, constant: 4),
            tabs.leadingAnchor.constraint(equalTo: root.leadingAnchor, constant: 10),
            tabs.trailingAnchor.constraint(equalTo: root.trailingAnchor, constant: -10),
            tabs.bottomAnchor.constraint(equalTo: root.bottomAnchor, constant: -10),
        ])
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 680),
                         styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView], backing: .buffered, defer: false)
        w.title = "Genshin Helper Mac"
        w.titlebarAppearsTransparent = true
        w.isReleasedWhenClosed = false
        w.delegate = self
        w.contentView = root
        w.center()
        panel = w
        fillWinPopup()
    }

    @objc func showPanel() {
        if panel == nil { buildPanel() }
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        panel?.makeKeyAndOrderFront(nil)
        fillWinPopup()
        refreshPanel()
        if panelTimer == nil {
            panelTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in self?.refreshPanel() }
        }
    }

    func windowWillClose(_ notification: Notification) {
        stopRecord()
        NSApp.setActivationPolicy(.accessory)   // pencere kapanınca Dock'tan çekilip menü çubuğuna küçülür
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag { showPanel() }
        return true
    }

    func listWindows() -> [(String, String)] {
        var out: [(String, String)] = []
        let me = ProcessInfo.processInfo.processName
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return out }
        for w in list {
            let owner = (w[kCGWindowOwnerName as String] as? String) ?? ""
            let name = (w[kCGWindowName as String] as? String) ?? ""
            guard !name.isEmpty, owner != me, (w[kCGWindowLayer as String] as? Int) == 0,
                  let d = w[kCGWindowBounds as String] as? NSDictionary,
                  let r = CGRect(dictionaryRepresentation: d as CFDictionary),
                  r.width >= 400, r.height >= 300 else { continue }
            out.append((owner, name))
        }
        return out
    }

    func fillWinPopup() {
        guard let p = ctl["win"] as? NSPopUpButton else { return }
        panelWins = listWindows()
        p.removeAllItems()
        p.menu?.addItem(NSMenuItem(title: "Otomatik (Wine / MacGacha)", action: nil, keyEquivalent: ""))
        for w in panelWins { p.menu?.addItem(NSMenuItem(title: "\(w.0) — \(w.1)", action: nil, keyEquivalent: "")) }
        var sel = 0
        if !overlay.winTitle.isEmpty, let i = panelWins.firstIndex(where: { $0.0 == overlay.winOwner && $0.1 == overlay.winTitle }) { sel = i + 1 }
        p.selectItem(at: sel)
    }

    func refreshPanel() {
        guard let p = panel, p.isVisible else { return }
        let ud = UserDefaults.standard
        func chk(_ id: String, _ v: Bool) { (ctl[id] as? NSButton)?.state = v ? .on : .off }
        func sel(_ id: String, _ i: Int, _ n: Int) { (ctl[id] as? NSPopUpButton)?.selectItem(at: max(0, min(n - 1, i))) }
        chk("hud", overlay.enabled)
        chk("radar", overlay.radarEnabled)
        chk("pins", overlay.radar.showPins)
        chk("pure", overlay.pureNearest)
        chk("round", overlay.radarRound)
        chk("toast", overlay.toastOn)
        chk("sound", ud.object(forKey: "soundOn") == nil || ud.bool(forKey: "soundOn"))
        chk("capture", overlay.showInCapture)
        chk("run", !paused)
        sel("layer", overlay.layerMode, 3)
        sel("hudpos", overlay.hudPos, 4)
        sel("opac", opacs.firstIndex(where: { abs($0 - overlay.radarOpacity) < 0.01 }) ?? 3, 4)
        sel("vol", vols.firstIndex(where: { abs($0 - (ud.object(forKey: "soundVol") as? Double ?? 0.5)) < 0.01 }) ?? 1, 4)
        for d in hkDefs where d.id != recordingId { (ctl["hk\(d.id)"] as? NSButton)?.title = hkLabelFor(d.id) }
        (ctl["lock"] as? NSButton)?.title = overlay.lockedTarget != nil ? "Kilidi aç" : "Kilitle"
        let st = overlay.pose["state"] as? String ?? ""
        let stText = ["TRACKING": "Konum: takip ediliyor", "LOST": "Konum: kayıp, aranıyor", "ACQUIRING": "Konum: aranıyor", "RELOCATING": "Konum: yeniden bulunuyor"][st]
        statusLbl.stringValue = paused ? "Takip duraklatıldı" : (stText ?? statusLine.title)
        let dotColor: NSColor = paused ? .systemGray : (st == "TRACKING" ? .systemGreen : .systemOrange)
        statusDot.layer?.backgroundColor = dotColor.cgColor
        if overlay.hud.hasTarget && overlay.hud.tracking {
            targetLbl.stringValue = "Hedef: \(overlay.hud.targetName) · \(Int(overlay.hud.dist.rounded())) m"
        } else {
            targetLbl.stringValue = "Hedef: yok"
        }
    }

    @objc func pn(_ s: NSControl) {
        let id = s.identifier?.rawValue ?? ""
        let ud = UserDefaults.standard
        let on = (s as? NSButton)?.state == .on
        let idx = (s as? NSPopUpButton)?.indexOfSelectedItem ?? 0
        if id.hasPrefix("hk") && id != "hkreset" {
            if let n = UInt32(id.dropFirst(2)), let b = s as? NSButton { startRecord(n, b) }
            return
        }
        switch id {
        case "prev", "next", "skip", "refresh", "mark", "undo":
            act(id, sound: id == "mark" ? "Glass" : (id == "undo" ? "Funk" : "Pop"))
        case "guide": hotkey(5)
        case "lock": toggleLock()
        case "hud": overlay.enabled = on
        case "radar": overlay.radarEnabled = on
        case "pins": if overlay.radar.showPins != on { togglePins() }
        case "pure": if overlay.pureNearest != on { togglePure() }
        case "round": if overlay.radarRound != on { toggleRound() }
        case "layer":
            overlay.layerMode = idx
            ud.set(idx, forKey: "layerMode")
            layerItem.title = layerTitle(idx)
            overlay.sendSettings()
        case "run": if paused == on { togglePause(nil) }
        case "toast": overlay.toastOn = on; ud.set(on, forKey: "toastOn")
        case "sound": ud.set(on, forKey: "soundOn"); if on { playSound("Tink") }
        case "capture": overlay.showInCapture = on; ud.set(on, forKey: "showInCapture")
        case "hudpos":
            overlay.hudPos = idx
            ud.set(idx, forKey: "hudPos")
            overlay.saved.removeValue(forKey: "hudOff")
            ud.removeObject(forKey: "hudOff")
        case "opac":
            overlay.radarOpacity = opacs[max(0, min(3, idx))]
            ud.set(overlay.radarOpacity, forKey: "radarOpacity")
        case "vol":
            ud.set(vols[max(0, min(3, idx))], forKey: "soundVol")
            playSound("Pop")
        case "edit":
            overlay.editing.toggle()
            (s as? NSButton)?.title = overlay.editing ? "Düzenlemeyi bitir" : "Yerleşimi düzenle (sürükle)"
        case "reset": overlay.resetLayout()
        case "hkreset":
            for d in hkDefs { ud.removeObject(forKey: "hk\(d.id)") }
            reRegisterHotKeys()
            refreshPanel()
        case "win":
            winChoices = panelWins
            let mi = NSMenuItem()
            mi.tag = idx - 1
            pickWindow(mi)
        case "winrefresh": fillWinPopup()
        case "diag": saveDiagnostics()
        case "map": openMap()
        case "data": openData()
        case "restart": restartCore()
        case "hide": panel?.close()
        case "quit": quit()
        default: break
        }
        refreshPanel()
    }

    func reRegisterHotKeys() {
        for r in hotKeyRefs { UnregisterEventHotKey(r) }
        hotKeyRefs.removeAll()
        syncHotKeys()
    }

    func startRecord(_ id: UInt32, _ b: NSButton) {
        stopRecord()
        recordingId = id
        b.title = "Tuşa bas… (Esc iptal)"
        recMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self = self, let rid = self.recordingId else { return e }
            if e.keyCode == 53 { self.stopRecord(); return nil }
            let code = Int(e.keyCode)
            let mods = carbonMods(e.modifierFlags)
            let btn = self.ctl["hk\(rid)"] as? NSButton
            if mods == 0 && !fKeys.contains(code) { btn?.title = "⌥/⌃/⌘ ile birlikte bas"; return nil }
            for d in hkDefs where d.id != rid {
                let o = hkBinding(d.id)
                if o.code == code && o.mods == mods { btn?.title = "Zaten: " + d.title; return nil }
            }
            UserDefaults.standard.set([code, Int(mods)], forKey: "hk\(rid)")
            self.stopRecord()
            self.reRegisterHotKeys()
            return nil
        }
    }

    func stopRecord() {
        if let m = recMonitor { NSEvent.removeMonitor(m) }
        recMonitor = nil
        recordingId = nil
        refreshPanel()
    }

    @objc func quit() {
        quitting = true
        core?.terminate()
        NSApp.terminate(nil)
    }
}

let app = NSApplication.shared
let controller = Controller()
app.delegate = controller
app.setActivationPolicy(.regular)
app.run()
