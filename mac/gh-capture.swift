// gh-capture: oyun penceresini ScreenCaptureKit ile yakalar, sol-ust HUD kirpmasini gh-mac'e akitir.
// Protokol: stdout'a "WINDOW <w> <h>\n" yazar; stdin'den "CROP <w> <h>\n" bekler; sonra her kare icin
// 16 bayt baslik (kirpma w, h, pencere w, h; UInt32 LE) + BGRA piksel verisi gonderir.
import Foundation
import ScreenCaptureKit
import AppKit
import CoreMedia
import CoreVideo
import Vision

// OCR modu: gh-capture --ocr <w> <h>; stdin'den BGRA ham veri okur, tanınan metni stdout'a yazar (bölge adı okumak için).
func runOCR(w: Int, h: Int) -> Never {
    let data = FileHandle.standardInput.readDataToEndOfFile()
    guard w > 0, h > 0, data.count >= w * h * 4, let provider = CGDataProvider(data: data as CFData),
          let cs = CGColorSpace(name: CGColorSpace.sRGB) else { exit(1) }
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    guard let img = CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4,
                            space: cs, bitmapInfo: info, provider: provider, decode: nil,
                            shouldInterpolate: false, intent: .defaultIntent) else { exit(1) }
    let req = VNRecognizeTextRequest()
    req.recognitionLevel = .accurate
    req.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: img, options: [:]).perform([req])
    let lines = (req.results ?? []).compactMap { $0.topCandidates(1).first?.string }
    print(lines.joined(separator: " "))
    exit(0)
}
if CommandLine.arguments.count >= 4 && CommandLine.arguments[1] == "--ocr" {
    runOCR(w: Int(CommandLine.arguments[2]) ?? 0, h: Int(CommandLine.arguments[3]) ?? 0)
}

func log(_ s: String) { FileHandle.standardError.write((s + "\n").data(using: .utf8)!) }
func emit(_ d: Data) { FileHandle.standardOutput.write(d) }

final class Sink: NSObject, SCStreamOutput {
    var cropW = 0
    var cropH = 0
    var yOff = 0   // pencere basligi varsa oyun alaninin ust kenari
    var frames = 0
    var lastFP: UInt64 = 0
    var sameSince = 0.0
    var stale = false
    var lastFrameAt = ProcessInfo.processInfo.systemUptime
    var mode = "akis"
    var lastBig = 0.0   // tam ekran (harita) kareleri en fazla 4 Hz akar

    // Tek kare (SCScreenshotManager) modu: akış donarsa kullanılır
    func emitImage(_ img: CGImage) {
        guard cropW > 0 else { return }
        if cropW > 1000 {
            let t = ProcessInfo.processInfo.systemUptime
            if t - lastBig < 0.25 { return }
            lastBig = t
        }
        let fullW = img.width, fullH = img.height
        let clientH = fullH - yOff
        guard clientH > 0 else { return }
        let w = min(cropW, fullW), h = min(cropH, clientH)
        let info = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        var ctxOpt: CGContext? = nil
        if let cs = img.colorSpace {
            ctxOpt = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info)
        }
        if ctxOpt == nil, let cs = CGColorSpace(name: CGColorSpace.sRGB) {
            ctxOpt = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: cs, bitmapInfo: info)
        }
        guard let ctx = ctxOpt, let base = ctx.data else { return }
        ctx.draw(img, in: CGRect(x: 0, y: h - fullH + yOff, width: fullW, height: fullH))
        var out = Data(capacity: 16 + w * h * 4)
        let hdr: [UInt32] = [UInt32(w), UInt32(h), UInt32(fullW), UInt32(clientH)]
        hdr.withUnsafeBytes { out.append(contentsOf: $0) }
        out.append(Data(bytes: base, count: w * h * 4))
        emit(out)
        frames += 1
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, cropW > 0, sampleBuffer.isValid else { return }
        guard let atts = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = atts.first?[.status] as? Int,
              raw == SCFrameStatus.complete.rawValue else { return }
        guard let pb = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(pb) else { return }
        let fullW = CVPixelBufferGetWidth(pb)
        let fullH = CVPixelBufferGetHeight(pb)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        // Donma tespiti: tüm karenin seyrek örneği 3 sn boyunca birebir aynıysa akış bayat demektir
        var fp: UInt64 = 1469598103934665603
        var sy = 0
        while sy < fullH {
            let row = base + sy * bpr
            var sx = 0
            while sx < fullW {
                fp = (fp ^ UInt64(row.load(fromByteOffset: sx * 4, as: UInt32.self))) &* 1099511628211
                sx += 97
            }
            sy += 89
        }
        let nowT = ProcessInfo.processInfo.systemUptime
        lastFrameAt = nowT
        if fp != lastFP { lastFP = fp; sameSince = nowT; stale = false }
        else if nowT - sameSince > 3.0 { stale = true }
        let clientH = fullH - yOff
        guard clientH > 0 else { return }
        if cropW > 1000 {
            if nowT - lastBig < 0.25 { return }
            lastBig = nowT
        }
        let w = min(cropW, fullW)
        let h = min(cropH, clientH)
        var out = Data(capacity: 16 + w * h * 4)
        let hdr: [UInt32] = [UInt32(w), UInt32(h), UInt32(fullW), UInt32(clientH)]
        hdr.withUnsafeBytes { out.append(contentsOf: $0) }
        for row in 0..<h {
            out.append(Data(bytes: base + (row + yOff) * bpr, count: w * 4))
        }
        emit(out)
        frames += 1
    }
}

let titleArg = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Genshin Impact"
let ownerArg = CommandLine.arguments.count > 2 ? CommandLine.arguments[2] : "wine"   // uygulama adı bunu içermeli
let sink = Sink()
var keepAlive: SCStream?

func findWindow() async -> SCWindow? {
    guard CGPreflightScreenCaptureAccess() else { return nil }
    guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return nil }
    return content.windows.first { w in
        (w.title ?? "").localizedCaseInsensitiveContains(titleArg)
            && (ownerArg.isEmpty || (w.owningApplication?.applicationName ?? "").localizedCaseInsensitiveContains(ownerArg))
            && w.frame.width >= 400 && w.frame.height >= 300
    }
}

func start() async throws {
    var found: SCWindow? = nil
    while found == nil {
        found = await findWindow()
        if found == nil {
            log("Pencere bekleniyor: \(titleArg) (Ekran Kaydi iznini ve oyunun acik oldugunu kontrol et)")
            try await Task.sleep(nanoseconds: 2_000_000_000)
        }
    }
    let win = found!
    let filter = SCContentFilter(desktopIndependentWindow: win)
    let scale = Double(filter.pointPixelScale)
    let pw = Int((Double(win.frame.width) * scale).rounded())
    let ph = Int((Double(win.frame.height) * scale).rounded())
    // Pencere modunda macOS basligi eklenir (~28 px). Oyun 16:9 oldugundan fazlalik basliktir.
    var yOff = 0
    var clientH = ph
    let idealH = Int((Double(pw) * 9.0 / 16.0).rounded())
    if ph > idealH && ph - idealH <= 64 {
        yOff = ph - idealH
        clientH = idealH
    }
    sink.yOff = yOff
    emit("WINDOW \(pw) \(clientH)\n".data(using: .utf8)!)

    guard let line = readLine(), line.hasPrefix("CROP") else {
        log("CROP satiri gelmedi")
        exit(1)
    }
    let parts = line.split(separator: " ")
    sink.cropW = parts.count > 1 ? (Int(parts[1]) ?? 0) : 0
    sink.cropH = parts.count > 2 ? (Int(parts[2]) ?? 0) : 0

    // Sonradan gelen CROP satırları kırpma boyutunu canlı değiştirir (harita açılınca tam ekran, kapanınca HUD)
    Thread.detachNewThread {
        while let l = readLine() {
            let p = l.split(separator: " ")
            if p.count >= 3, p[0] == "CROP", let cw = Int(p[1]), let ch = Int(p[2]), cw > 0, ch > 0 {
                sink.cropW = cw
                sink.cropH = ch
            }
        }
    }

    let cfg = SCStreamConfiguration()
    cfg.width = pw
    cfg.height = ph
    cfg.pixelFormat = kCVPixelFormatType_32BGRA
    cfg.colorSpaceName = CGColorSpace.sRGB   // Mac ekranı geniş renkli (P3); orijinal uygulama sRGB bekliyor
    cfg.minimumFrameInterval = CMTime(value: 1, timescale: 20)   // az kaynak: 20 kare/sn yeterli
    cfg.queueDepth = 4
    cfg.showsCursor = false

    let stream = SCStream(filter: filter, configuration: cfg, delegate: nil)
    try stream.addStreamOutput(sink, type: .screen, sampleHandlerQueue: DispatchQueue(label: "gh.capture"))
    try await stream.startCapture()
    keepAlive = stream
    log("Yakalama basladi: \(pw)x\(clientH) (baslik payi: \(yOff))")

    // Teşhis: 5 sn'de kaç kare geldi (donma varsa 0 görünür)
    Task.detached {
        var last = 0
        while true {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            let now = sink.frames
            log("YAKALAMA kare/5sn: \(now - last) mod=\(sink.mode)")
            last = now
        }
    }

    // Pencere kapanir ya da boyutu degisirse cik; gh-mac yeniden baslatir.
    Task.detached {
        while true {
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if sink.mode == "akis" && sink.cropW > 0 && (sink.stale || ProcessInfo.processInfo.systemUptime - sink.lastFrameAt > 3.0) {
                sink.mode = "tek-kare"
                log("Akis donmasi algilandi: tek kare moduna geciliyor")
                try? await stream.stopCapture()
                Task.detached {
                    while true {
                        let t0 = DispatchTime.now().uptimeNanoseconds
                        if let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg) {
                            sink.emitImage(img)
                        }
                        let dt = DispatchTime.now().uptimeNanoseconds - t0
                        if dt < 50_000_000 { try? await Task.sleep(nanoseconds: 50_000_000 - dt) }
                    }
                }
            }
            guard let cur = await findWindow() else {
                log("Pencere kapandi/gizlendi")
                exit(3)
            }
            let nw = Int((Double(cur.frame.width) * scale).rounded())
            let nh = Int((Double(cur.frame.height) * scale).rounded())
            if nw != pw || nh != ph {
                log("Pencere boyutu degisti: \(nw)x\(nh)")
                exit(3)
            }
        }
    }
}

// Arka planda App Nap bu yardımcıyı yavaşlatmasın
let napBlock = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Oyun penceresi yakalama")
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
_ = CGMainDisplayID()

Task {
    do {
        try await start()
    } catch {
        log("Hata: \(error)")
        exit(1)
    }
}
RunLoop.main.run()
