// Выгрузка собственной переписки WeChat с экрана Мака: текст, фото, видео, файлы, аватарки.
//
// Как работает: снимает только окно WeChat, листает чаты вверх до самого начала, склеивает снимки
// по точному совпадению строк (поэтому видно, если где-то образовался пропуск) и распознаёт текст
// встроенным в macOS распознаванием. В сеть не ходит, базу WeChat не открывает и не расшифровывает,
// ничего не пишет собеседникам и ничего не удаляет.
//
// Сборка и запуск: ./run.command  (или swiftc -O wechat_export.swift -o wechat_export && ./wechat_export)
// Ключи: --check, --only "имя", --limit N, --mode auto|background|foreground, --minutes N,
//        --trial (проба на трёх чатах с самопроверкой), --out папка, --no-photos, --no-files, --no-copy, --redo, --census (только перепись чатов)
// Для проверки готовой выгрузки: --look-list (снимки списка чатов), --look N [--oldest] [--screens K]
//        (снимки начала или конца чата с номером N из base.csv). Ничего не выгружают и базу не меняют.
//
// Порядок: 1) перепись: открывает каждый чат, определяет, личный это чат, группа, канал или служебный, и
// собирает базу base.csv; 2) выгрузка каждого чата из базы; 3) сверка: повторные проходы, пока в базе есть неснятые.

import AppKit
import ApplicationServices
import Vision

setvbuf(stdout, nil, _IOLBF, 0)

// MARK: - Параметры

struct Options {
    var out = NSHomeDirectory() + "/wechat-export-full"
    var mode = "auto", only: String?, limit = Int.max, minutes = Double.infinity
    var photos = true, files = true, exact = true, redo = false, check = false, census = false
    var trial = false, look: Int?, lookList = false, oldest = false, screens = 2
}
var opt = Options()
do {
    var a = Array(CommandLine.arguments.dropFirst())
    func value(_ k: String) -> String {
        guard !a.isEmpty else { print("После \(k) нужно значение"); exit(2) }
        return a.removeFirst()
    }
    while !a.isEmpty {
        let k = a.removeFirst()
        switch k {
        case "--out": opt.out = (value(k) as NSString).expandingTildeInPath
        case "--mode": opt.mode = value(k)
        case "--only": opt.only = value(k)
        case "--limit": opt.limit = Int(value(k)) ?? .max
        case "--minutes": opt.minutes = Double(value(k)) ?? .infinity
        case "--no-photos": opt.photos = false
        case "--no-files": opt.files = false
        case "--no-copy": opt.exact = false
        case "--redo": opt.redo = true
        case "--check": opt.check = true
        case "--census": opt.census = true
        case "--trial": opt.trial = true; opt.limit = 3; opt.files = false
        case "--look": opt.look = Int(value(k)) ?? 0
        case "--look-list": opt.lookList = true
        case "--oldest": opt.oldest = true
        case "--screens": opt.screens = min(max(Int(value(k)) ?? 2, 1), 10)
        default: print("Неизвестный ключ \(k)"); exit(2)
        }
    }
}
let startTime = Date()
let fm = FileManager.default
let tmpDir = NSTemporaryDirectory() + "wechat-export-\(getpid())"
try! fm.createDirectory(atPath: opt.out, withIntermediateDirectories: true)
try! fm.createDirectory(atPath: tmpDir, withIntermediateDirectories: true)

let logPath = opt.out + "/log.txt"
if !fm.fileExists(atPath: logPath) { fm.createFile(atPath: logPath, contents: nil) }
let logHandle = FileHandle(forWritingAtPath: logPath)!
logHandle.seekToEndOfFile()
func log(_ s: String) {
    let f = DateFormatter(); f.dateFormat = "HH:mm:ss"
    let l = "\(f.string(from: Date())) \(s)"
    print(l); logHandle.write((l + "\n").data(using: .utf8)!)
}
func pause(_ s: Double) { usleep(UInt32(s * 1_000_000)) }
func die(_ s: String) -> Never { log("СТОП: " + s); exit(1) }

// MARK: - Картинка

struct RGB { var r: Int, g: Int, b: Int
    func far(_ o: RGB, _ t: Int = 14) -> Bool { abs(r - o.r) > t || abs(g - o.g) > t || abs(b - o.b) > t }
}

final class Img {
    let w: Int, h: Int, cg: CGImage
    private let d: UnsafeMutablePointer<UInt8>
    init?(_ image: CGImage) {
        w = image.width; h = image.height; cg = image
        d = .allocate(capacity: w * h * 4)
        guard let c = CGContext(data: d, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { d.deallocate(); return nil }
        c.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    }
    deinit { d.deallocate() }
    @inline(__always) func at(_ x: Int, _ y: Int) -> RGB {
        let p = d + (min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)) * 4
        return RGB(r: Int(p[0]), g: Int(p[1]), b: Int(p[2]))
    }
    @inline(__always) func lum(_ x: Int, _ y: Int) -> Int { let p = d + (min(max(y, 0), h - 1) * w + min(max(x, 0), w - 1)) * 4; return (Int(p[0]) * 3 + Int(p[1]) * 6 + Int(p[2])) / 10 }
    func crop(_ r: CGRect) -> CGImage? { cg.cropping(to: r.integral.intersection(CGRect(x: 0, y: 0, width: w, height: h))) }
}

func savePNG(_ i: CGImage, _ path: String) {
    try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
}
func saveJPG(_ i: CGImage, _ path: String) {
    try? NSBitmapImageRep(cgImage: i).representation(using: .jpeg, properties: [.compressionFactor: 0.85])?.write(to: URL(fileURLWithPath: path))
}

// MARK: - Окно WeChat

struct Win { let id: CGWindowID, frame: CGRect }

func windows(_ pid: pid_t) -> [Win] {
    return autoreleasepool { () -> [Win] in
    let l = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    return l.compactMap {
        guard ($0[kCGWindowOwnerPID as String] as? pid_t) == pid, let id = $0[kCGWindowNumber as String] as? CGWindowID,
              let b = $0[kCGWindowBounds as String] as? NSDictionary, let r = CGRect(dictionaryRepresentation: b as CFDictionary),
              ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0.1 else { return nil }
        return Win(id: id, frame: r)
    }
    }
}

/// Системные функции, которых нет в открытых заголовках новых SDK. Если их нет и в системе, работаем без них.
func system<T>(_ name: String, _ type: T.Type) -> T? {
    guard let p = dlsym(UnsafeMutableRawPointer(bitPattern: -2), name) else { return nil }
    return unsafeBitCast(p, to: type)
}
let fastCapture = system("CGWindowListCreateImage", (@convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?).self)
let setWindowPoint = system("CGEventSetWindowLocation", (@convention(c) (CGEvent, CGPoint) -> Void).self)

#if TEST_RETINA
/// Только для проверки: облачный Мак без Retina, поэтому снимок увеличивается вдвое.
func finish(_ i: CGImage) -> Img? {
    let c = CGContext(data: nil, width: i.width * 2, height: i.height * 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
    c.interpolationQuality = .high; c.draw(i, in: CGRect(x: 0, y: 0, width: i.width * 2, height: i.height * 2))
    return Img(c.makeImage()!)
}
#else
func finish(_ i: CGImage) -> Img? { Img(i) }
#endif

func capture(_ id: CGWindowID) -> Img? {
    if let i = fastCapture?(.null, 1 << 3, id, 1 | 1 << 3)?.takeRetainedValue(), i.width > 50 { return finish(i) }
    let p = tmpDir + "/w.png"
    try? fm.removeItem(atPath: p)
    let t = Process()
    t.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
    t.arguments = ["-x", "-o", "-l\(id)", p]
    t.standardError = FileHandle.nullDevice
    guard (try? t.run()) != nil else { return nil }
    t.waitUntilExit()
    guard let s = CGImageSourceCreateWithURL(URL(fileURLWithPath: p) as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let i = CGImageSourceCreateImageAtIndex(s, 0, nil) else { return nil }
    return finish(i)
}

func screenLocked() -> Bool {
    (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false
}

enum Trouble: Error { case disturbed(String) }

// MARK: - Управление окном

final class Driver {
    let pid: pid_t
    var win: Win, scale: CGFloat = 1, background: Bool
    private var lastCursor: CGPoint?
    init(pid: pid_t, win: Win, background: Bool) { self.pid = pid; self.win = win; self.background = background }

    /// Снимок окна; ждёт, если экран заблокирован.
    func shot() throws -> Img {
        for n in 0..<720 {
            if !screenLocked() {
                if let w = windows(pid).first(where: { $0.id == win.id }) {
                    if abs(w.frame.width - win.frame.width) > 1 || abs(w.frame.height - win.frame.height) > 1 { win = w; throw Trouble.disturbed("изменился размер окна WeChat") }
                    win = w
                    if let i = autoreleasepool(invoking: { capture(win.id) }) { scale = CGFloat(i.w) / win.frame.width; enlarge = scale < 1.5; return i }
                } else if n == 4 { throw Trouble.disturbed("окно WeChat закрыто или свёрнуто") }
            }
            if n == 0 { log("Окно WeChat сейчас не снять (экран заблокирован или окно свёрнуто), жду") }
            pause(5)
        }
        die("окно WeChat недоступно больше часа. Запусти ещё раз, продолжу с того же места")
    }

    /// Снимок, когда прокрутка и подгрузка успокоились.
    func settled(_ r: CGRect? = nil) throws -> Img {
        var a = try shot()
        for _ in 0..<8 {
            pause(0.12)
            let b = try shot()
            if still(a, b, r ?? CGRect(x: 0, y: 0, width: b.w, height: b.h)) { return b }
            a = b
        }
        return a
    }

    private func global(_ px: CGPoint) -> CGPoint { CGPoint(x: win.frame.minX + px.x / scale, y: win.frame.minY + px.y / scale) }

    /// На переднем плане ждём, пока человек отпустит мышь, и возвращаем WeChat вперёд.
    private func takeMouse(_ p: CGPoint) {
        if let l = lastCursor, let now = CGEvent(source: nil)?.location, hypot(now.x - l.x, now.y - l.y) > 25 {
            log("Мышь занята человеком, жду 20 секунд тишины")
            var q = now, quiet = Date()
            while Date().timeIntervalSince(quiet) < 20 {
                pause(0.5)
                if let c = CGEvent(source: nil)?.location, hypot(c.x - q.x, c.y - q.y) > 2 { q = c; quiet = Date() }
            }
        }
        RunLoop.current.run(mode: .default, before: Date())
        var f: CFTypeRef?, front: pid_t = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? 0
        if AXUIElementCopyAttributeValue(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute as CFString, &f) == .success, let e = f { AXUIElementGetPid(e as! AXUIElement, &front) }
        if front != pid {
            NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateIgnoringOtherApps]); pause(0.4)
        }
        CGWarpMouseCursorPosition(p); lastCursor = p; pause(0.03)
    }

    private func send(_ e: CGEvent?, _ to: Win? = nil) {
        guard let e = e else { return }
        if background {
            // привязываем событие к окну WeChat, чтобы оно дошло, даже если сверху другое окно
            let t = to ?? win
            for f in [51, 91, 92] { if let k = CGEventField(rawValue: UInt32(f)) { e.setIntegerValueField(k, value: Int64(t.id)) } }
            setWindowPoint?(e, CGPoint(x: e.location.x - t.frame.minX, y: e.location.y - t.frame.minY))
            e.postToPid(pid)
        } else { e.post(tap: .cghidEventTap) }
    }

    /// dy > 0 — к старым сообщениям. Величина в точках экрана.
    func scroll(_ px: CGPoint, _ dy: CGFloat) {
        let p = global(px)
        if !background { takeMouse(p) }
        var left = abs(dy)
        while left > 0 {
            let s = min(left, 60); left -= s
            let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: Int32(dy > 0 ? s : -s), wheel2: 0, wheel3: 0)
            e?.location = p; send(e); pause(0.006)
        }
        pause(0.06)
    }

    func click(_ px: CGPoint, right: Bool = false) { press(global(px), win, right: right); pause(0.15) }

    /// Нажатие в точке экрана; окно указывается, чтобы в фоне событие дошло именно до него.
    func press(_ p: CGPoint, _ w: Win, right: Bool = false) {
        if background {
            let local = NSPoint(x: p.x - w.frame.minX, y: w.frame.height - (p.y - w.frame.minY))
            for t in right ? [NSEvent.EventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                let down = t == .leftMouseDown || t == .rightMouseDown
                let e = NSEvent.mouseEvent(with: t, location: local, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: Int(w.id), context: nil, eventNumber: 0, clickCount: 1, pressure: down ? 1 : 0)?.cgEvent
                e?.location = p; send(e, w); pause(0.04)
            }
        } else {
            takeMouse(p)
            for t in right ? [CGEventType.rightMouseDown, .rightMouseUp] : [.leftMouseDown, .leftMouseUp] {
                CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: p, mouseButton: right ? .right : .left)?.post(tap: .cghidEventTap); pause(0.05)
            }
        }
    }

    func key(_ code: CGKeyCode, command: Bool = false) {
        for down in [true, false] {
            let e = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: down)
            e?.flags = command ? .maskCommand : []
            e?.postToPid(pid); pause(0.03)
        }
    }
}

// MARK: - Сравнение и склейка кадров

func sameFraction(_ a: Img, _ b: Img, _ r: CGRect) -> Double {
    guard a.w == b.w, a.h == b.h else { return 0 }
    var same = 0, all = 0
    for y in stride(from: Int(r.minY), to: Int(r.maxY), by: 3) {
        var ok = true
        for x in stride(from: Int(r.minX), to: Int(r.maxX), by: 5) where abs(a.lum(x, y) - b.lum(x, y)) > 10 { ok = false; break }
        same += ok ? 1 : 0; all += 1
    }
    return all == 0 ? 0 : Double(same) / Double(all)
}

/// Содержимое не сдвинулось: сравниваем только непустые строки, движущаяся картинка в чате не мешает.
func still(_ a: Img, _ b: Img, _ r: CGRect) -> Bool {
    guard a.w == b.w, a.h == b.h else { return false }
    let x = Rows(a, r), y = Rows(b, r)
    var hit = 0, all = 0
    for i in 0..<x.n where x.busy[i] || y.busy[i] {
        all += 1; var bad = 0
        for k in 0..<Rows.bins where abs(x.v[i * Rows.bins + k] - y.v[i * Rows.bins + k]) > 10 { bad += 1 }
        if bad <= 6 { hit += 1 }
    }
    return all < 12 || hit * 10 >= all * 6
}

/// Отпечаток каждой строки области переписки.
struct Rows {
    static let bins = 32
    let n: Int; var v: [Int16]; var busy: [Bool]
    init(_ i: Img, _ r: CGRect) {
        n = Int(r.height); v = [Int16](repeating: 0, count: n * Rows.bins); busy = [Bool](repeating: false, count: n)
        let bw = Int(r.width) / Rows.bins, x0 = Int(r.minX), y0 = Int(r.minY)
        for y in 0..<n {
            var lo = 999, hi = 0
            for b in 0..<Rows.bins {
                var s = 0, c = 0
                for x in stride(from: x0 + b * bw, to: x0 + (b + 1) * bw, by: 2) { let l = i.lum(x, y0 + y); s += l; c += 1; lo = min(lo, l); hi = max(hi, l) }
                v[y * Rows.bins + b] = Int16(s * 4 / max(c, 1))
            }
            busy[y] = hi - lo > 12
        }
    }
}

/// На сколько пикселей содержимое съехало вниз между кадрами. nil — общего куска нет.
func shift(_ old: Rows, _ new: Rows, expect: Int) -> (d: Int, score: Double)? {
    let n = old.n, minOverlap = n / 8
    var cand: [(Int, Double)] = []
    old.v.withUnsafeBufferPointer { o in new.v.withUnsafeBufferPointer { w in
        for d in 0..<(n - minOverlap) {
            var hit = 0, all = 0, y = 0
            while y < n - d {
                if old.busy[y] || new.busy[y + d] {
                    all += 1
                    var bad = 0
                    let a = y * Rows.bins, b = (y + d) * Rows.bins
                    for k in 0..<Rows.bins where abs(o[a + k] - w[b + k]) > 10 { bad += 1 }
                    if bad <= 6 { hit += 1 }
                }
                y += 2
            }
            if all >= 12 { cand.append((d, Double(hit) / Double(all))) }
        }
    } }
    guard let best = cand.max(by: { $0.1 < $1.1 }), best.1 >= 0.6 else { return nil }
    let c = cand.filter { $0.1 >= best.1 - 0.02 }.min { abs($0.0 - expect) < abs($1.0 - expect) }!
    return (c.0, c.1)
}

// MARK: - Распознавание

struct Line { var text: String, box: CGRect, conf: Float, words: [Word] = [] }   // box в пикселях, начало сверху слева
struct Word { var text: String, x0: CGFloat, x1: CGFloat, spaced = false }   // spaced: перед словом был пробел

func ocrPass(_ img: CGImage, _ langs: [String]) -> [Line] { autoreleasepool { ocrRaw(img, langs) } }
func ocrRaw(_ img: CGImage, _ langs: [String]) -> [Line] {
    let r = VNRecognizeTextRequest()
    r.recognitionLevel = .accurate; r.recognitionLanguages = langs; r.usesLanguageCorrection = false
    try? VNImageRequestHandler(cgImage: img, options: [:]).perform([r])
    let w = CGFloat(img.width), h = CGFloat(img.height)
    return (r.results ?? []).compactMap { (o: VNRecognizedTextObservation) -> Line? in
        guard let c = o.topCandidates(1).first else { return nil }
        let b = o.boundingBox
        return Line(text: c.string, box: CGRect(x: b.minX * w, y: (1 - b.maxY) * h, width: b.width * w, height: b.height * h), conf: c.confidence, words: split(c, b, w))
    }
}
/// Куски строки с их местом: подряд идущие иероглифы либо слово другим письмом.
func split(_ c: VNRecognizedText, _ b: CGRect, _ w: CGFloat) -> [Word] {
    let t = c.string
    var out: [Word] = [], i = t.startIndex
    func wide(_ x: Character) -> Bool { x.unicodeScalars.contains { (0x2e80...0x9fff).contains($0.value) } }
    // ширина знаков: иероглиф примерно вдвое шире буквы
    func units(_ r: Range<String.Index>) -> CGFloat { t[r].reduce(0) { $0 + (wide($1) ? 2 : 1) } }
    let all = max(units(t.startIndex..<t.endIndex), 1)
    while i < t.endIndex {
        if t[i] == " " { i = t.index(after: i); continue }
        let kind = wide(t[i])
        var j = i
        while j < t.endIndex, t[j] != " ", wide(t[j]) == kind { j = t.index(after: j) }
        var x0 = b.minX + b.width * units(t.startIndex..<i) / all, x1 = b.minX + b.width * units(t.startIndex..<j) / all
        // точное место, если распознавание его отдаёт не на всю строку сразу
        if let q = try? c.boundingBox(for: i..<j)?.boundingBox, q.width > 0, q.width < b.width * 0.98 || (i == t.startIndex && j == t.endIndex) { x0 = q.minX; x1 = q.maxX }
        out.append(Word(text: String(t[i..<j]), x0: x0 * w, x1: x1 * w, spaced: i > t.startIndex && t[t.index(before: i)] == " "))
        i = j
    }
    return out
}
/// Строка, где рядом русские слова и иероглифы: иероглифы берём из китайского прохода, остальное из русского.
func mixed(_ zh: Line, _ ru: Line) -> Line {
    let signs = zh.words.filter { han($0.text) > 0 }
    let rest = ru.words.filter { r in !signs.contains { min($0.x1, r.x1) - max($0.x0, r.x0) > 0.5 * (r.x1 - r.x0) } }
    guard !signs.isEmpty, rest.reduce(0, { $0 + cyr($1.text) }) >= 2 else { return zh }
    let all = (signs + rest).sorted { $0.x0 < $1.x0 }
    var t = ""
    for (k, a) in all.enumerated() {
        if a.text.hasPrefix("、") { while let c = t.last, c == "," || c == "." || c == " " { t.removeLast() } }
        else if k > 0, a.spaced || a.x0 - all[k - 1].x1 > zh.box.height * 0.18, !t.hasSuffix("、") { t += " " }
        t += a.text
    }
    return Line(text: t, box: zh.box.union(ru.box), conf: min(zh.conf, ru.conf), words: all)
}
func cyr(_ s: String) -> Int { s.unicodeScalars.filter { (0x400...0x4ff).contains($0.value) }.count }
func han(_ s: String) -> Int { s.unicodeScalars.filter { (0x3400...0x9fff).contains($0.value) }.count }

/// На экране без Retina мелкий текст читается плохо, поэтому увеличиваем.
var enlarge = false
func ocr(_ img: CGImage) -> [Line] {
    guard enlarge, let c = CGContext(data: nil, width: img.width * 2, height: img.height * 2, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return ocrBoth(img) }
    c.interpolationQuality = .high
    c.draw(img, in: CGRect(x: 0, y: 0, width: img.width * 2, height: img.height * 2))
    guard let big = c.makeImage() else { return ocrBoth(img) }
    return ocrBoth(big).map { Line(text: $0.text, box: CGRect(x: $0.box.minX / 2, y: $0.box.minY / 2, width: $0.box.width / 2, height: $0.box.height / 2), conf: $0.conf) }
}

/// Китайский и русский распознаются отдельными проходами, для каждой строки берётся подходящий.
func ocrBoth(_ img: CGImage) -> [Line] {
    var zh = ocrPass(img, ["zh-Hans", "en-US"])
    var extra: [Line] = []
    for r in ocrPass(img, ["ru-RU", "en-US"]) {
        let hit = zh.indices.filter { let i = zh[$0].box.intersection(r.box); return !i.isNull && i.height > 0.5 * min(r.box.height, zh[$0].box.height) && i.width > 0.3 * min(r.box.width, zh[$0].box.width) }
        if hit.isEmpty { extra.append(r); continue }
        if hit.contains(where: { han(zh[$0].text) > 0 }) {
            if cyr(r.text) >= 2 && hit.count == 1 { zh[hit[0]] = mixed(zh[hit[0]], r) }
            continue
        }
        if cyr(r.text) >= 2 || (hit.count == 1 && r.conf > zh[hit[0]].conf + 0.2) {
            zh[hit[0]] = r
            for k in hit.dropFirst().reversed() { zh.remove(at: k) }
        }
    }
    return zh + extra
}
func squash(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }

func distance(_ a: String, _ b: String) -> Int {
    let a = Array(a.lowercased()), b = Array(b.lowercased())
    if abs(a.count - b.count) > 3 || min(a.count, b.count) < 3 { return a == b ? 0 : 99 }
    var d = Array(0...b.count)
    for i in 0..<a.count { var p = d[0]; d[0] = i + 1; for j in 0..<b.count { let t = d[j + 1]; d[j + 1] = min(t + 1, d[j] + 1, p + (a[i] == b[j] ? 0 : 1)); p = t } }
    return d[b.count]
}

// MARK: - Разметка окна

struct Geometry { var listL: CGFloat, listR: CGFloat, pane: CGRect }   // в пикселях снимка

func mode(_ i: Img, _ r: CGRect) -> RGB {
    var n: [Int: Int] = [:]
    for y in stride(from: Int(r.minY), to: Int(r.maxY), by: 5) { for x in stride(from: Int(r.minX), to: Int(r.maxX), by: 5) {
        let c = i.at(x, y); n[c.r << 16 | c.g << 8 | c.b, default: 0] += 1
    } }
    let k = n.max { $0.value < $1.value }?.key ?? 0
    return RGB(r: k >> 16, g: k >> 8 & 255, b: k & 255)
}

func verticalEdge(_ i: Img, _ from: Int, _ to: Int) -> Int? {
    var best = (0, 0)
    for x in max(from, 1)..<min(to, i.w - 1) {
        var c = 0, y = 4
        while y < i.h - 4 { if i.at(x, y).far(i.at(x - 1, y), 2) { c += 1 }; y += 4 }
        if c > best.1 { best = (x, c) }
    }
    return best.1 > i.h / 4 / 2 ? best.0 : nil
}
func horizontalEdge(_ i: Img, _ x0: Int, _ x1: Int, _ ys: [Int]) -> Int? {
    for y in ys where y > 1 && y < i.h - 1 {
        var c = 0, n = 0, x = x0 + 6
        while x < x1 - 6 { if i.at(x, y).far(i.at(x, y - 1), 2) { c += 1 }; n += 1; x += 4 }
        if c > n * 8 / 10 { return y }
    }
    return nil
}

struct Row { var name: String, avatar: CGRect, center: CGPoint, key: String }

/// Непрерывные участки true с заделкой мелких дыр.
func runs(_ m: [Bool], gap: Int) -> [Range<Int>] {
    var out: [Range<Int>] = [], s = -1, last = -1
    for (i, b) in m.enumerated() where b {
        if s < 0 { s = i } else if i - last > gap + 1 { out.append(s..<last + 1); s = i }
        last = i
    }
    if s >= 0 { out.append(s..<last + 1) }
    return out
}

func dhash(_ i: Img, _ r: CGRect) -> UInt64 {
    var h: UInt64 = 0
    func cell(_ cx: Int, _ cy: Int) -> Int {
        var s = 0, n = 0
        let w = r.width / 9, hh = r.height / 8
        for y in stride(from: Int(r.minY + CGFloat(cy) * hh), to: Int(r.minY + CGFloat(cy + 1) * hh), by: 1) {
            for x in stride(from: Int(r.minX + CGFloat(cx) * w), to: Int(r.minX + CGFloat(cx + 1) * w), by: 1) where x < i.w && y < i.h && y >= 0 { s += i.lum(x, y); n += 1 }
        }
        return s / max(n, 1)
    }
    for y in 0..<8 { for x in 0..<8 { h = h << 1 | (cell(x, y) > cell(x + 1, y) + 2 ? 1 : 0) } }
    let c = i.at(Int(r.minX + r.width * 0.15), Int(r.minY + r.height * 0.15))
    return h ^ (UInt64((c.r >> 5) << 6 | (c.g >> 5) << 3 | (c.b >> 5)) << 55)
}

/// Сетка средних цветов аватарки, 4x4 по три цвета.
func face(_ i: Img, _ r: CGRect) -> String {
    var o = ""
    for cy in 0..<4 { for cx in 0..<4 {
        var a = [0, 0, 0], n = 0
        for y in stride(from: Int(r.minY) + cy * Int(r.height) / 4, to: Int(r.minY) + (cy + 1) * Int(r.height) / 4, by: 1) {
            for x in stride(from: Int(r.minX) + cx * Int(r.width) / 4, to: Int(r.minX) + (cx + 1) * Int(r.width) / 4, by: 1) { let c = i.at(x, y); a[0] += c.r; a[1] += c.g; a[2] += c.b; n += 1 }
        }
        for v in a { o += String(format: "%02x", v / max(n, 1)) }
    } }
    return o
}
func bytes(_ h: String) -> [Int] { let c = Array(h); return stride(from: 0, to: c.count - 1, by: 2).map { Int(String(c[$0...$0 + 1]), radix: 16) ?? 0 } }
/// Число для имени папки.
func short(_ s: String) -> String { var h: UInt64 = 1469598103934665603; for b in s.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }; return String(String(h, radix: 16).suffix(6)) }

var avatarColumn: CGFloat?
func listRows(_ i: Img, _ g: Geometry, _ s: CGFloat) -> [Row] {
    let x0 = Int(g.listL + 4 * s), x1 = Int(g.listL + 64 * s)
    var mask = [Bool](repeating: false, count: i.h)
    for y in 0..<i.h {
        let bg = i.at(x0, y); var c = 0
        for x in x0..<x1 where i.at(x, y).far(bg) { c += 1 }
        mask[y] = c > Int(18 * s)
    }
    let hits = runs(mask, gap: Int(4 * s)).filter { CGFloat($0.count) > 28 * s && CGFloat($0.count) < 60 * s }
    guard let size = hits.map({ $0.count }).sorted().dropFirst(hits.count / 2).first else { return [] }
    let tops = hits.filter { abs($0.count - size) <= Int(4 * s) }.map { $0.lowerBound }
    let steps = zip(tops.dropFirst(), tops).map { $0 - $1 }.sorted()
    let pitch = steps.isEmpty ? 0 : steps[steps.count / 4]
    var all = tops
    if pitch > size { for t in tops { for k in [t - pitch, t + pitch] where k > Int(44 * s) && k + size < i.h && !all.contains(where: { abs($0 - k) < size / 2 }) { all.append(k) } } }
    // столбцы аватарки
    var cols = [Int](repeating: 0, count: x1 - x0)
    for t in tops {
        let bg = i.at(x0, t + size / 2)
        for x in x0..<x1 where stride(from: t, to: t + size, by: 2).filter({ i.at(x, $0).far(bg) }).count * 5 > size { cols[x - x0] += 1 }
    }
    let ax = runs(cols.map { $0 * 2 > tops.count }, gap: Int(6 * s)).max { $0.count < $1.count } ?? 0..<size
    // в папке бывает одна-две строки, по ним столбец ненадёжен: берём найденный на длинном списке
    if tops.count >= 4 { avatarColumn = CGFloat(ax.lowerBound) / s }
    let left = x0 + (tops.count >= 4 ? ax.lowerBound : avatarColumn.map { Int($0 * s) } ?? ax.lowerBound)
    guard let strip = i.crop(CGRect(x: CGFloat(left + size), y: 0, width: g.listR - CGFloat(left + size), height: CGFloat(i.h))) else { return [] }
    let lines = ocr(strip)
    return all.sorted().compactMap { t in
        let mid = CGFloat(t) + CGFloat(size) / 2
        let near = lines.filter { $0.box.midY > CGFloat(t) - 6 * s && $0.box.midY < mid + 2 * s && $0.box.minX < CGFloat(strip.width) * 0.6 }
        guard let y = near.map({ $0.box.midY }).min() else {
            // аватарка есть, а имя не прочиталось (одни смайлики): чат всё равно надо открыть
            guard tops.contains(t), CGFloat(t) > 44 * s else { return nil }
            let a = CGRect(x: left, y: t, width: size, height: size)
            return Row(name: "", avatar: a, center: CGPoint(x: (g.listL + g.listR) / 2, y: mid), key: "#" + face(i, a.insetBy(dx: 3 * s, dy: 3 * s)))
        }
        let name = near.filter { abs($0.box.midY - y) < 7 * s }.sorted { $0.box.minX < $1.box.minX }.map { $0.text }.joined(separator: " ")
        guard !squash(name).isEmpty || !name.isEmpty else { return nil }
        let a = CGRect(x: left, y: t, width: size, height: size)
        return Row(name: name, avatar: a, center: CGPoint(x: (g.listL + g.listR) / 2, y: mid), key: squash(name) + "#" + face(i, a.insetBy(dx: 3 * s, dy: 3 * s)))
    }
}

// MARK: - Файлы состояния

let progressPath = opt.out + "/progress.json", basePath = opt.out + "/base.json", folderPath = opt.out + "/folder.json"
func readJSON(_ p: String) -> [String: Any] {
    guard let d = try? Data(contentsOf: URL(fileURLWithPath: p)) else { return [:] }
    guard let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { die("файл \(p) повреждён. Переименуй его и запусти снова") }
    return j
}
func writeJSON(_ v: Any, _ p: String) {
    do { try JSONSerialization.data(withJSONObject: v, options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: p), options: .atomic) }
    catch { die("не могу записать \(p): \(error.localizedDescription)") }
}
/// База переписи: ключ чата -> имя, тип, папка, отпечаток экрана.
var base: [String: [String: Any]] = (readJSON(basePath)["chats"] as? [String: [String: Any]]) ?? [:]
var baseComplete = readJSON(basePath)["complete"] as? Bool ?? false

/// Папка со свёрнутыми чатами, в которой мы сейчас. Записывается на диск, чтобы после обрыва не принять её за весь список.
var inFolder: (name: String, key: String, rows: [String])? = {
    let j = readJSON(folderPath)
    guard let n = j["name"] as? String, let k = j["key"] as? String, let r = j["rows"] as? [String] else { return nil }
    return (n, k, r)
}()
func setFolder(_ name: String, _ key: String, _ rows: [Row]) {
    inFolder = (name, key, rows.map { $0.key })
    writeJSON(["name": name, "key": key, "rows": rows.map { $0.key }], folderPath)
}
func clearFolder() { inFolder = nil; writeJSON([String: Any](), folderPath) }
/// Список сменился почти целиком.
func swapped(_ before: [Row], _ now: [Row]) -> Bool {
    before.count > 0 && !now.isEmpty && before.filter { b in now.contains { faceDistance($0.key, b.key) <= 5 } }.count * 3 < before.count
}
/// Возврат из папки в общий список: стрелка слева над списком.
func leaveFolder(_ g: Geometry) throws {
    guard let f = inFolder else { return }
    let main = f.rows + base.filter { ($0.value["folder"] as? String ?? "").isEmpty }.map { $0.key }
    func outside(_ rows: [Row]) -> Bool {
        if rows.contains(where: { sameKey($0.key, f.key) }) { return true }
        let seen = rows.filter { r in
            let a = plain(r.key)
            return main.contains { k in let b = plain(k); return faceDistance(k, r.key) <= 5 && (a.hasPrefix(b) || b.hasPrefix(a)) }
        }
        return !rows.isEmpty && seen.count * 2 >= rows.count
    }
    var rows = listRows(try drv.settled(), g, drv.scale)
    if outside(rows) { clearFolder(); return }
    for dx in [20, 14, 28, 40] as [CGFloat] {
        drv.click(CGPoint(x: g.listL + dx * drv.scale, y: max(g.pane.minY, 50 * drv.scale) * 0.5)); pause(0.6)
        let now = listRows(try drv.settled(), g, drv.scale)
        if outside(now) || swapped(rows, now) { clearFolder(); return }
        rows = now
    }
    throw Trouble.disturbed("не получается выйти из папки «\(f.name)», вернись к общему списку чатов вручную")
}

// MARK: - Запуск: права, окно, режим

if !CGPreflightScreenCaptureAccess() {
    CGRequestScreenCaptureAccess()
    die("нужно право «Запись экрана»: Системные настройки → Конфиденциальность и безопасность → Запись экрана → включи Терминал, перезапусти Терминал и запусти снова")
}
if !AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary) {
    die("нужно право «Универсальный доступ»: Системные настройки → Конфиденциальность и безопасность → Универсальный доступ → включи Терминал и запусти снова")
}
guard let wx = NSWorkspace.shared.runningApplications.first(where: {
    $0.bundleIdentifier == "com.tencent.xinWeChat" || ["wechat", "weixin", "微信"].contains(($0.localizedName ?? "").lowercased())
}) else { die("WeChat не запущен. Открой его, войди в аккаунт и запусти снова") }
guard let mainWin = windows(wx.processIdentifier).filter({ $0.frame.width > 500 && $0.frame.height > 400 })
    .max(by: { $0.frame.width * $0.frame.height < $1.frame.width * $1.frame.height })
else { die("не вижу главное окно WeChat. Разверни его на текущем рабочем столе и запусти снова") }
let awake = Process()
awake.executableURL = URL(fileURLWithPath: "/usr/bin/caffeinate"); awake.arguments = ["-dimsu", "-w", "\(getpid())"]
try? awake.run()

let drv = Driver(pid: wx.processIdentifier, win: mainWin, background: opt.mode != "foreground")

/// Находит границы списка и переписки: листаем переписку и смотрим, что сдвинулось.
func calibrate() throws -> Geometry? {
    let a = try drv.settled(), s = drv.scale
    let W = CGFloat(a.w), H = CGFloat(a.h)
    guard let r = verticalEdge(a, Int(170 * s), Int(min(460 * s, W * 0.6))) else { log("Не нашёл границу между списком чатов и перепиской"); return nil }
    let l = verticalEdge(a, Int(40 * s), Int(110 * s)) ?? Int(60 * s)
    let probe = CGPoint(x: (CGFloat(r) + W) / 2, y: H * 0.45)
    var changed = [Bool](repeating: false, count: a.h), prev = a, moved = false
    for d in [CGFloat(150), 150, -400] {
        drv.scroll(probe, d * 1); pause(0.3)
        let b = try drv.settled()
        for y in 0..<a.h {
            var c = 0
            for x in stride(from: r + 4, to: a.w - 4, by: 4) where abs(prev.lum(x, y) - b.lum(x, y)) > 10 { c += 1 }
            if c > 4 { changed[y] = true }
        }
        prev = b
    }
    let area = runs(changed, gap: Int(60 * s)).max { $0.count < $1.count }
    if let m = area, CGFloat(m.count) > H * 0.3 { moved = true }
    guard moved, let m = area else { return nil }
    let top = horizontalEdge(prev, r, a.w, Array(stride(from: m.lowerBound + 2, to: max(m.lowerBound - Int(70 * s), 1), by: -1))) ?? m.lowerBound
    let bottom = horizontalEdge(prev, r, a.w, Array(m.upperBound - 2..<min(m.upperBound + Int(70 * s), a.h - 1))) ?? (CGFloat(m.upperBound) > H - 70 * s ? a.h - Int(12 * s) : m.upperBound)
    return Geometry(listL: CGFloat(l), listR: CGFloat(r), pane: CGRect(x: r + 1, y: top + 1, width: a.w - r - 1, height: bottom - top - 2))
}

func header(_ i: Img, _ g: Geometry) -> CGRect { CGRect(x: g.listR + 2, y: 0, width: (CGFloat(i.w) - g.listR) * 0.75, height: g.pane.minY - 2) }

func prepare() throws -> Geometry? {
    // у канала нет поля ввода и переписка доходит до низа окна: по нему размечать нельзя, ищем обычный чат
    func usual(_ g: Geometry) -> Bool { g.pane.maxY < (drv.win.frame.height - 50) * drv.scale }
    var best = try calibrate()
    if let g = best, usual(g) { return g }
    let a = try drv.shot(), s = drv.scale
    guard let r = verticalEdge(a, Int(170 * s), Int(min(460 * s, CGFloat(a.w) * 0.6))) else { return best }
    let l = verticalEdge(a, Int(40 * s), Int(110 * s)) ?? Int(60 * s)
    let g = Geometry(listL: CGFloat(l), listR: CGFloat(r), pane: .zero), rows = listRows(a, g, s)
    for row in rows.prefix(10) {
        drv.click(row.center); pause(0.8)
        let now = listRows(try drv.settled(), g, s)
        if inFolder == nil && rows.count > 1 && swapped(rows, now) {
            setFolder(row.name, row.key, rows); try leaveFolder(g); continue
        }
        guard let c = try calibrate() else { continue }
        if usual(c) { return c }
        if best == nil || c.pane.maxY < best!.pane.maxY { best = c }
    }
    return best
}

var geo: Geometry
do {
    savePNG(try drv.shot().cg, opt.out + "/window.png")
    var g = try prepare()
    if g == nil && opt.mode == "auto" {
        log("В фоне WeChat не слушается, перехожу на передний план. Через 10 секунд займу мышь, руками её пока не трогай")
        pause(10); drv.background = false; g = try prepare()
    }
    guard let ok = g else { die("окно WeChat не прокручивается или его вид не распознан. Снимок окна: \(opt.out)/window.png") }
    geo = ok
} catch { die("\(error)") }
guard let first = try? drv.shot() else { die("окно WeChat пропало") }
savePNG(first.cg, opt.out + "/window.png")
var fitted = drv.win.frame.size
/// После помехи размечаем окно заново, только если его размер изменился.
func refit() {
    guard fitted != drv.win.frame.size, let g = try? prepare() else { return }
    geo = g; fitted = drv.win.frame.size
}
log("Окно \(Int(drv.win.frame.width))x\(Int(drv.win.frame.height)), масштаб \(drv.scale), режим: \(drv.background ? "в фоне, мышь свободна" : "на переднем плане, мышь занята")")
if opt.check {
    log("Чаты на экране: " + listRows(first, geo, drv.scale).map { $0.name }.joined(separator: " | "))
    log("Проверка прошла, можно запускать полностью"); exit(0)
}

// MARK: - Просмотр фото

var copyWorks: Bool? = nil, copyTries = 0, viewerBroken = false
let board = NSPasteboard.general

func closeViewer(_ before: Set<CGWindowID>) -> Bool {
    func extra() -> [Win] { windows(drv.pid).filter { !before.contains($0.id) } }
    for n in 0..<4 {
        let e = extra()
        if e.isEmpty { return true }
        if n % 2 == 0 {
            var v: CFTypeRef?
            AXUIElementCopyAttributeValue(AXUIElementCreateApplication(drv.pid), kAXWindowsAttribute as CFString, &v)
            for w in (v as? [AXUIElement]) ?? [] {
                var pv: CFTypeRef?, sv: CFTypeRef?, bv: CFTypeRef?
                AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pv); AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &sv)
                var p = CGPoint.zero, z = CGSize.zero
                if let pv = pv { AXValueGetValue(pv as! AXValue, .cgPoint, &p) }
                if let sv = sv { AXValueGetValue(sv as! AXValue, .cgSize, &z) }
                guard e.contains(where: { abs($0.frame.minX - p.x) < 3 && abs($0.frame.minY - p.y) < 3 && abs($0.frame.width - z.width) < 3 }) else { continue }
                if AXUIElementCopyAttributeValue(w, kAXCloseButtonAttribute as CFString, &bv) == .success, let b = bv { AXUIElementPerformAction(b as! AXUIElement, kAXPressAction as CFString) }
            }
        } else { drv.key(53) }
        for _ in 0..<8 { pause(0.1); if extra().isEmpty { return true } }
    }
    return false
}

/// Открывает фото, сохраняет оригинал через копирование либо снимок просмотрщика.
func grabMedia(_ px: CGPoint, _ path: String) -> String? {
    let before = Set(windows(drv.pid).map { $0.id })
    drv.click(px)
    var v: Win?
    for _ in 0..<25 { pause(0.1); if let w = windows(drv.pid).first(where: { !before.contains($0.id) && $0.frame.width > 150 && $0.frame.height > 150 }) { v = w; break } }
    guard let w = v else { return nil }
    defer { if !closeViewer(before) { viewerBroken = true; log("Просмотр фото не закрылся, дальше фото беру со снимков переписки") } }
    var last = capture(w.id)
    for _ in 0..<12 { pause(0.15); let n = capture(w.id); if let a = last, let b = n, sameFraction(a, b, CGRect(x: 0, y: 0, width: b.w, height: b.h)) > 0.98 { break }; last = n }
    if copyWorks != false {
        let saved = (board.pasteboardItems ?? []).map { it -> NSPasteboardItem in
            let c = NSPasteboardItem(); for t in it.types { if let d = it.data(forType: t) { c.setData(d, forType: t) } }; return c
        }
        let n = board.changeCount
        drv.key(8, command: true)
        for _ in 0..<10 where board.changeCount == n { pause(0.08) }
        if board.changeCount != n {
            var res: String?
            if let u = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL, fm.fileExists(atPath: u.path) {
                res = path + "." + (u.pathExtension.isEmpty ? "bin" : u.pathExtension)
                try? fm.removeItem(atPath: res!)
                if (try? fm.copyItem(atPath: u.path, toPath: res!)) == nil { res = nil }
            }
            if res == nil, let i = NSImage(pasteboard: board), let t = i.tiffRepresentation, let rep = NSBitmapImageRep(data: t), let d = rep.representation(using: .png, properties: [:]) {
                res = path + ".png"; try? d.write(to: URL(fileURLWithPath: res!))
            }
            board.clearContents(); if !saved.isEmpty { board.writeObjects(saved) }
            if let r = res { copyWorks = true; return r }
        }
        copyTries += 1
        if copyTries >= 3 && copyWorks == nil { copyWorks = false; log("Копирование из просмотрщика не работает, сохраняю фото снимком") }
    }
    guard let i = capture(w.id) else { return nil }
    savePNG(i.cg, path + "-screen.png")
    return path + "-screen.png"
}

// MARK: - Точный текст: правая кнопка, «Копировать»

let copyWords: Set<String> = ["copy", "复制", "複製", "拷贝", "копировать", "скопировать"]
var copyHits = 0, copyMisses = 0, exactOff = false
let linkWords: Set<String> = ["copylink", "copylinkaddress", "复制链接", "複製連結", "拷贝链接", "копироватьссылку", "скопироватьссылку"]
enum Clip { case text(String), file(String), link(String), absent }

/// Место пункта «Копировать» в уже виденных меню, чтобы не распознавать одно и то же тысячи раз.
struct MenuSpot { let w: Int, h: Int, box: CGRect, img: Img, link: Bool }
var menuSpots: [MenuSpot] = []
func knownSpot(_ i: Img) -> MenuSpot? {
    menuSpots.first { m in
        guard m.w == i.w, m.h == i.h else { return false }
        var bad = 0, n = 0
        for y in Int(m.box.minY)..<Int(m.box.maxY) { for x in Int(m.box.minX)..<Int(m.box.maxX) { n += 1; if abs(m.img.lum(x, y) - i.lum(x, y)) > 30 { bad += 1 } } }
        return bad * 100 <= n
    }
}

enum MenuPress { case pressed, link, absent, foreign }
/// Системное меню отдаёт названия пунктов само, своё меню WeChat нет: тогда читаем его со снимка.
func pressSystemMenu(_ m: Win) -> MenuPress {
    let a = AXUIElementCreateApplication(drv.pid)
    AXUIElementSetMessagingTimeout(a, 1)
    var found = false, n = 0, link: AXUIElement?
    for y in stride(from: m.frame.minY + 8, to: m.frame.maxY - 4, by: 10) {
        n += 1
        var e: AXUIElement?, role: CFTypeRef?, title: CFTypeRef?
        if AXUIElementCopyElementAtPosition(a, Float(m.frame.midX), Float(y), &e) == .success, let e = e {
            AXUIElementCopyAttributeValue(e, kAXRoleAttribute as CFString, &role)
            if role as? String == "AXMenuItem" {
                found = true
                AXUIElementCopyAttributeValue(e, kAXTitleAttribute as CFString, &title)
                if copyWords.contains(squash(title as? String ?? "")) { AXUIElementPerformAction(e, kAXPressAction as CFString); return .pressed }
                if link == nil && linkWords.contains(squash(title as? String ?? "")) { link = e }
            }
        }
        if n == 3 && !found { return .foreign }
    }
    if let l = link { AXUIElementPerformAction(l, kAXPressAction as CFString); return .link }
    return found ? .absent : .foreign
}

/// Копирует одно сообщение штатным пунктом меню WeChat. Нажимает только на строку, которая целиком читается как «Копировать».
func copyMessage(_ px: CGPoint) -> Clip? {
    let missed = copyMisses
    if let c = copyOnce(px) { return c }
    // прошлое меню или просмотр фото могли ещё закрываться: спокойно пробуем снова
    for wait in [0.3, 0.9] where copyHits > 0 && !exactOff { pause(wait); if let c = copyOnce(px) { copyMisses = missed; return c } }
    copyMisses = min(copyMisses, missed + 1)
    return nil
}
func copyOnce(_ px: CGPoint) -> Clip? {
    let before = Set(windows(drv.pid).map { $0.id }), n = board.changeCount
    func menus() -> [Win] { windows(drv.pid).filter { !before.contains($0.id) } }
    func menuWindow() -> Win? { menus().max { $0.frame.height < $1.frame.height } }
    let saved = (board.pasteboardItems ?? []).map { it -> NSPasteboardItem in
        let c = NSPasteboardItem(); for t in it.types { if let d = it.data(forType: t) { c.setData(d, forType: t) } }; return c
    }
    drv.click(px, right: true)
    var menu: Win?
    for _ in 0..<20 { if let m = menuWindow(), m.frame.height > 20 { menu = m; break }; pause(0.04) }
    guard menu != nil else { copyMisses += 1; return nil }
    defer {
        for k in 0..<30 where !menus().isEmpty { if k % 6 == 5 { drv.key(53) }; pause(0.04) }
        pause(0.06)
        if !menus().isEmpty { exactOff = true; log("Меню сообщения не закрывается, дальше беру текст распознаванием") }
    }
    pause(0.08)
    guard let m = menuWindow() else { copyMisses += 1; return nil }
    var isLink = false
    switch pressSystemMenu(m) {
    case .pressed: break
    case .link: isLink = true
    case .absent: drv.key(53); return .some(.absent)
    case .foreign:
        guard let i = capture(m.id) else { drv.key(53); copyMisses += 1; return nil }
        let spot: MenuSpot
        if let k = knownSpot(i) { spot = k } else {
            let found = ocr(i.cg), plain = found.first { copyWords.contains(squash($0.text)) }
            guard let b = plain ?? found.first(where: { linkWords.contains(squash($0.text)) }) else { drv.key(53); return .some(.absent) }
            spot = MenuSpot(w: i.w, h: i.h, box: b.box.insetBy(dx: -3, dy: -3).integral, img: i, link: plain == nil)
            if menuSpots.count < 12 { menuSpots.append(spot) }
        }
        isLink = spot.link
        let k = CGFloat(i.w) / m.frame.width
        drv.press(CGPoint(x: m.frame.minX + spot.box.midX / k, y: m.frame.minY + spot.box.midY / k), m)
    }
    for _ in 0..<25 where board.changeCount == n { pause(0.04) }
    guard board.changeCount != n else { copyMisses += 1; return nil }
    copyHits += 1
    var res: Clip?
    if let u = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])?.first as? URL { res = .file(u.path) }
    else if let t = board.string(forType: .string), !t.isEmpty { res = isLink ? .link(t) : .text(t) }
    board.clearContents(); if !saved.isEmpty { board.writeObjects(saved) }
    return res
}
/// Скопированное действительно от этого сообщения: сверяем с тем, что видно на снимке.
func alike(_ exact: String, _ seen: String) -> Bool {
    let a = Array(squash(exact)), b = Array(squash(seen))
    if a.isEmpty || b.isEmpty { return true }
    if a.count < 4 || b.count < 4 { return abs(a.count - b.count) <= 2 }
    let pairs = Set((0..<a.count - 1).map { String(a[$0...$0 + 1]) })
    let hit = (0..<b.count - 1).filter { pairs.contains(String(b[$0...$0 + 1])) }.count
    return hit * 10 >= (b.count - 1) * 4
}
/// Строка со снимка уже входит в скопированный текст.
func covered(_ line: String, _ exact: String) -> Bool {
    let l = squash(line)
    return l.isEmpty || squash(exact).contains(l) || (l.count >= 4 && alike(exact, line))
}

/// Отметка времени из переписки: «12/9 04:21», «Yesterday 02:34», «Monday 17:22», «07:23», «昨天 08:10», «2025/12/9 10:00».
/// Двоеточие на мелком сером тексте часто читается точкой, поэтому принимаем и такие.
func moment(_ raw: String, _ now: Date = Date()) -> (text: String, date: Date?)? {
    let t = raw.trimmingCharacters(in: CharacterSet(charactersIn: " |—-·•.,"))
    guard t.count <= 32, let c = t.range(of: "(上午|下午|凌晨|早上|中午|晚上)?\\s*\\d{1,2}\\s*[:：•·.÷∶]\\s*\\d{2}\\s*([AaPp][Mm])?$", options: .regularExpression) else { return nil }
    let clock = String(t[c]), num = clock.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
    guard num.count == 2, num[0] < 24, num[1] < 60 else { return nil }
    var hour = num[0]
    let low = clock.lowercased()
    if (low.contains("pm") || low.contains("下午") || low.contains("晚上")) && hour < 12 { hour += 12 }
    if (low.contains("am") || low.contains("凌晨")) && hour == 12 { hour = 0 }
    let day = String(t[..<c.lowerBound]).trimmingCharacters(in: CharacterSet(charactersIn: " ,，")), cal = Calendar.current, today = cal.startOfDay(for: now)
    func at(_ d: Date?) -> Date? { d.flatMap { cal.date(bySettingHour: hour, minute: num[1], second: 0, of: $0) } }
    func done(_ d: Date?) -> (text: String, date: Date?) {
        let hm = String(format: "%02d:%02d", hour, num[1])
        guard let d = at(d) else { return (day.isEmpty ? hm : day + " " + hm, nil) }
        let k = cal.dateComponents([.year, .month, .day], from: d)
        return (String(format: "%04d-%02d-%02d ", k.year!, k.month!, k.day!) + hm, d)
    }
    if day.isEmpty { return done(today) }
    let word = day.lowercased().filter { $0.isLetter }
    if ["yesterday", "вчера", "昨天"].contains(where: { near($0, word) }) { return done(cal.date(byAdding: .day, value: -1, to: today)) }
    let week = [["sunday", "воскресенье", "星期日", "星期天", "周日"], ["monday", "понедельник", "星期一", "周一"], ["tuesday", "вторник", "星期二", "周二"], ["wednesday", "среда", "星期三", "周三"],
                ["thursday", "четверг", "星期四", "周四"], ["friday", "пятница", "星期五", "周五"], ["saturday", "суббота", "星期六", "周六"]]
    if let k = week.firstIndex(where: { $0.contains { near($0, word) } }) {
        let back = (cal.component(.weekday, from: today) - 1 - k + 7) % 7
        return done(cal.date(byAdding: .day, value: -(back == 0 ? 7 : back), to: today))
    }
    let months = [["jan", "янв"], ["feb", "фев"], ["mar", "мар"], ["apr", "апр"], ["may", "мая", "май"], ["jun", "июн"], ["jul", "июл"], ["aug", "авг"], ["sep", "сен"], ["oct", "окт"], ["nov", "ноя"], ["dec", "дек"]]
    let digits = day.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
    if let k = months.firstIndex(where: { $0.contains { word.hasPrefix($0) } }), let n = digits.first(where: { $0 <= 31 }), (1...2).contains(digits.count), word.count <= 9 {
        let y = digits.first { $0 > 1999 } ?? cal.component(.year, from: now)
        let d = cal.date(from: DateComponents(year: y, month: k + 1, day: n))
        if digits.count == 1, let r = d, r > cal.date(byAdding: .day, value: 1, to: today)! { return done(cal.date(byAdding: .year, value: -1, to: r)) }
        return done(d)
    }
    // число и месяц, с годом или без
    guard day.range(of: "^\\d{1,4}\\s*[/年月.-]\\s*\\d{1,2}(\\s*[/月日.-]\\s*(\\d{1,2}|\\d{4})?\\s*日?)?$", options: .regularExpression) != nil else { return nil }
    let d = day.components(separatedBy: CharacterSet.decimalDigits.inverted).compactMap { Int($0) }
    let year = cal.component(.year, from: now)
    var y = year, m = d[0], n = d.count > 1 ? d[1] : 0
    if d.count == 2 && day.contains(".") { swap(&m, &n) }
    if d.count == 3 { if d[0] > 31 { y = d[0]; m = d[1]; n = d[2] } else { y = d[2] > 99 ? d[2] : 2000 + d[2] } }
    func make(_ y: Int) -> Date? { let k = DateComponents(year: y, month: m, day: n); guard (1...12).contains(m), (1...31).contains(n), let r = cal.date(from: k), cal.component(.month, from: r) == m else { return nil }; return r }
    if d.count == 2, let r = make(y), r > cal.date(byAdding: .day, value: 1, to: today)! { return done(make(year - 1)) }
    return done(make(y))
}
/// Слово дня недели с одной-двумя неверно прочитанными буквами: «Mondav», «Yesterdav».
func near(_ word: String, _ seen: String) -> Bool { word == seen || (word.count > 5 && distance(word, seen) <= 1) }

/// Расстояние между именами в долях длины: 0 — одно и то же.
func unlike(_ a: String, _ b: String) -> Double {
    let a = Array(squash(a)), b = Array(squash(b))
    if a.isEmpty || b.isEmpty { return 1 }
    var d = Array(0...b.count)
    for i in 0..<a.count { var p = d[0]; d[0] = i + 1; for j in 0..<b.count { let t = d[j + 1]; d[j + 1] = min(t + 1, d[j] + 1, p + (a[i] == b[j] ? 0 : 1)); p = t } }
    return Double(d[b.count]) / Double(max(a.count, b.count))
}

/// Сколько первых строк пузыря занимает сам скопированный текст: ниже могут идти перевод или цитата.
func ownLines(_ exact: String, _ lines: [String]) -> Int? {
    if lines.isEmpty || alike(exact, lines.joined()) && !lines.contains(where: isTranslated) { return lines.count }
    let a = Array(squash(exact))
    if a.count < 4 {
        guard let f = lines.first, squash(f).isEmpty || unlike(f, exact) <= 0.5 else { return nil }
        return 1
    }
    // каждая пара букв засчитывается один раз: артикулы повторяются и в переводе
    var pairs: [String: Int] = [:]
    for i in 0..<a.count - 1 { pairs[String(a[i...i + 1]), default: 0] += 1 }
    var sum = 0, best = 0, end = 0
    for (k, l) in lines.enumerated() {
        let b = Array(squash(l))
        if b.count > 1 { for i in 0..<b.count - 1 { let q = String(b[i...i + 1]); if pairs[q, default: 0] > 0 { pairs[q]! -= 1; sum += 3 } else { sum -= 2 } } }
        if sum > best { best = sum; end = k + 1 }
    }
    return end > 0 && alike(exact, lines[..<end].joined()) ? end : nil
}
func isTranslated(_ l: String) -> Bool {
    let t = squash(l)
    return t.hasSuffix("translatedbywechat") || t.hasSuffix("translatedbyweixin") || t.contains("由微信翻译") || t.contains("微信翻译") || (t.contains("переведено") && t.contains("wechat")) || (t.count > 14 && t.count < 24 && unlike(t, "translatedbywechat") < 0.3)
}

// MARK: - Один чат

struct Copied { var y: Int, h: Int, x: CGFloat, clip: Clip, tone: RGB }

struct Seen { var text: String, x: CGFloat, y: Int, w: CGFloat, h: CGFloat, fy: Int, frame: Int, conf: Float, plain: Bool, tone = RGB(r: 0, g: 0, b: 0) }
struct Face { var y: Int, me: Bool, file: String }
struct Media { var y: Int, h: Int, x: CGFloat, w: CGFloat, file: String?, kind: String }
struct ChatResult { var messages = 0, exact = 0, texts = 0, noCopy = 0, from = "", to = "", phone = false, cut = false, oneScreen = false, links = 0, empty = 0, first: Date?, gaps = 0, photos = 0, photosFull = 0, frames = 0 }

/// Столбец аватарок у левого (или правого) края переписки.
func faceColumn(_ i: Img, _ p: CGRect, _ bg: RGB, _ s: CGFloat, _ floor: Int, right: Bool) -> Range<Int>? {
    let n = Int(90 * s)
    var col = [Bool](repeating: false, count: n)
    for k in 0..<n {
        let x = right ? Int(p.maxX) - 1 - k : Int(p.minX) + k
        var c = 0
        for y in stride(from: Int(p.minY), to: Int(p.minY) + floor, by: 3) where i.at(x, y).far(bg) { c += 1 }
        col[k] = CGFloat(c * 3) > 14 * s
    }
    // полоса прокрутки у края тонкая, поэтому берём первый участок нужной ширины
    return runs(col, gap: 1).first { CGFloat($0.count) > 26 * s && CGFloat($0.count) < 56 * s }
}

let moreWords: Set<String> = ["viewmoremessages", "viewmore", "loadmore", "loadmoremessages", "viewearliermessages", "查看更多消息", "查看更早的消息", "查看更早消息", "点击加载更多", "加载更多", "показатьеще", "показатьещё", "загрузитьещё"]
/// В начале подгруженного куска иногда стоит надпись «Показать ещё», без нажатия история дальше не идёт.
func pressMore(_ i: Img, _ p: CGRect, _ res: inout ChatResult, _ channel: Bool) -> Bool {
    guard let c = i.crop(CGRect(x: p.minX, y: p.minY, width: p.width, height: min(p.height, 150 * drv.scale))) else { return false }
    for l in ocr(c) {
        let t = squash(l.text)
        if (t.contains("手机") && t.contains("查看")) || t.contains("onphone") || t.contains("onyourphone") { res.phone = true }
        if moreWords.contains(t) && (!channel || t.contains("messages") || t.contains("消息")) && abs(l.box.midX - p.width / 2) < 40 * drv.scale { drv.click(CGPoint(x: p.minX + l.box.midX, y: p.minY + l.box.midY)); return true }
    }
    return false
}

/// Прокрутка вообще работает? Проверяем на списке чатов. nil — список короткий, проверить не на чем.
func listListens() throws -> Bool? {
    let r = CGRect(x: geo.listL, y: geo.pane.minY, width: geo.listR - geo.listL - 4, height: drv.win.frame.height * drv.scale - geo.pane.minY), at = CGPoint(x: r.midX, y: r.midY)
    for d in [CGFloat(-150), 150] {
        let a = try drv.settled(r); drv.scroll(at, d); let b = try drv.settled(r)
        if !still(a, b, r) { drv.scroll(at, -d); _ = try drv.settled(r); return true }
    }
    return inFolder == nil && CGFloat(base.filter { ($0.value["folder"] as? String ?? "").isEmpty }.count) * 60 * drv.scale > r.height * 1.5 ? false : nil
}

func exportChat(_ row: Row, _ dir: String, channel: Bool = false) throws -> ChatResult {
    let s = drv.scale, p = geo.pane, H = Int(p.height), center = CGPoint(x: p.midX, y: p.midY)
    for d in ["pages", "photos", "avatars"] { try fm.createDirectory(atPath: dir + "/" + d, withIntermediateDirectories: true) }
    // к самым новым
    var img = try drv.settled(p)
    for _ in 0..<400 {
        drv.scroll(center, -CGFloat(H) * 3 / s)
        let n = try drv.settled(p)
        if still(img, n, p) { img = n; break }
        img = n
    }
    let head = header(img, geo), headImg = img
    // фон берём с левого края: там никогда нет ни пузырей, ни аватарок
    let bg = mode(img, CGRect(x: p.minX + 2 * s, y: p.minY, width: 9 * s, height: p.height))
    var res = ChatResult(), top = 0, frame = 0, anim = 0
    var faces: [Face] = [], media: [Media] = [], known: [(UInt64, String)] = []
    var texts: [Seen] = [], copied: [Copied] = [], tried: [(Int, CGFloat)] = []
    let lock = NSLock(), queue = DispatchQueue(label: "ocr"), slots = DispatchSemaphore(value: 6), group = DispatchGroup()
    var cols: (Range<Int>?, Range<Int>?) = (nil, nil)
    var strips: [CGImage] = [], stripH = 0, page = 0

    func flush() {
        guard stripH > 0 else { return }
        page += 1
        if let c = CGContext(data: nil, width: Int(p.width), height: stripH, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) {
            var y = 0
            for i in strips { c.draw(i, in: CGRect(x: 0, y: y, width: i.width, height: i.height)); y += i.height }  // снизу вверх
            if let o = c.makeImage() { saveJPG(o, dir + String(format: "/pages/tmp_%05d.jpg", page)) }
        }
        strips = []; stripH = 0
    }

    func process(_ i: Img, fresh: Int) {
        // внизу плавает кнопка «новые сообщения»: всё, что там, уже видели выше, пока листали
        let floor = fresh == H ? H : H - Int(64 * s)
        frame += 1; res.frames = frame
        if fresh > 0, let c = i.crop(CGRect(x: p.minX, y: p.minY, width: p.width, height: CGFloat(fresh))) { strips.append(c); stripH += c.height; if stripH > 5000 { flush() } }
        // аватарки
        cols.0 = faceColumn(i, p, bg, s, floor, right: false) ?? cols.0
        cols.1 = faceColumn(i, p, bg, s, floor, right: true) ?? cols.1
        for (me, c) in [(false, cols.0), (true, cols.1)] {
            guard let c = c else { continue }
            let x0 = me ? Int(p.maxX) - c.upperBound : Int(p.minX) + c.lowerBound
            let m = (0..<H).map { y -> Bool in var n = 0; for x in x0..<x0 + c.count where i.at(x, Int(p.minY) + y).far(bg) { n += 1 }; return n > c.count / 4 }
            for r in runs(m, gap: Int(5 * s)) where r.lowerBound > 2 && r.upperBound < H - 2 && CGFloat(r.count) > 20 * s && r.count < c.count * 3 / 2 && r.upperBound < floor {
                let y = top + r.lowerBound
                if faces.suffix(60).contains(where: { $0.me == me && abs($0.y - y) < Int(10 * s) }) { continue }
                // рядом с аватаркой всегда есть зазор
                let gx = me ? x0 - Int(3 * s) : x0 + c.count + Int(3 * s)
                if (r.lowerBound..<r.upperBound).filter({ i.at(gx, Int(p.minY) + $0).far(bg) }).count > r.count / 3 { continue }
                let box = CGRect(x: x0, y: Int(p.minY) + r.lowerBound, width: c.count, height: r.count), h = dhash(i, box.insetBy(dx: 2 * s, dy: 2 * s))
                var f = known.first { ($0.0 ^ h).nonzeroBitCount <= 6 }?.1
                if f == nil { f = "avatars/\(me ? "me" : "a")_\(String(h, radix: 16)).png"; known.append((h, f!)); if let c = i.crop(box) { savePNG(c, dir + "/" + f!) } }
                faces.append(Face(y: y, me: me, file: f!))
            }
        }
        // фото: крупные пёстрые пятна между столбцами аватарок
        let cell = Int(4 * s), gx0 = Int(p.minX) + (cols.0?.upperBound ?? Int(60 * s)) + Int(3 * s), gx1 = Int(p.maxX) - (cols.1?.upperBound ?? Int(60 * s)) - Int(3 * s)
        let cw = max((gx1 - gx0) / cell, 1), ch = H / cell
        var on = [Bool](repeating: false, count: cw * ch), used = on
        for cy in 0..<ch { for cx in 0..<cw {
            var c = 0
            for (dx, dy) in [(0, 0), (1, 0), (0, 1), (1, 1)] where i.at(gx0 + cx * cell + dx * cell / 2, Int(p.minY) + cy * cell + dy * cell / 2).far(bg, 6) { c += 1 }
            on[cy * cw + cx] = c >= 2
        } }
        for st in 0..<cw * ch where on[st] && !used[st] {
            var q = [st], k = 0; used[st] = true
            var x0 = cw, x1 = 0, y0 = ch, y1 = 0
            while k < q.count {
                let c = q[k]; k += 1
                let x = c % cw, y = c / cw
                x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y)
                for (nx, ny) in [(x + 1, y), (x - 1, y), (x, y + 1), (x, y - 1)] where nx >= 0 && nx < cw && ny >= 0 && ny < ch && on[ny * cw + nx] && !used[ny * cw + nx] { used[ny * cw + nx] = true; q.append(ny * cw + nx) }
            }
            let r = CGRect(x: gx0 + x0 * cell, y: Int(p.minY) + y0 * cell, width: (x1 - x0 + 1) * cell, height: (y1 - y0 + 1) * cell)
            guard r.width > 20 * s, r.height > 24 * s, y0 > 0, q.count * 10 > (x1 - x0 + 1) * (y1 - y0 + 1) * 6 else { continue }
            // самая новая публикация канала прижата к низу окна, ниже неё ничего нет
            let whole = (y1 < ch - 1 || (channel && fresh == H)) && y1 * cell < floor, y = top + y0 * cell
            var hist: [Int: Int] = [:], n = 0
            for yy in stride(from: Int(r.minY), to: Int(r.maxY), by: 3) { for xx in stride(from: Int(r.minX), to: Int(r.maxX), by: 3) { let c = i.at(xx, yy); hist[(c.r >> 4) << 8 | (c.g >> 4) << 4 | c.b >> 4, default: 0] += 1; n += 1 } }
            let share = Double(hist.values.max() ?? 0) / Double(max(n, 1))
            if share > 0.45 || channel, opt.exact, !exactOff, whole || r.height > CGFloat(H) * 0.45,
               tried.suffix(80).filter({ abs($0.0 - y) < Int(14 * s) && abs($0.1 - r.minX) < 14 * s }).count < 2 {
                let missed = copyMisses
                let at = CGPoint(x: r.midX, y: r.minY + min(r.height / 2, 60 * s))
                if let c = copyMessage(at) { copied.append(Copied(y: y, h: Int(r.height), x: r.minX, clip: c, tone: i.at(Int(r.minX + 6 * s), Int(r.minY + min(r.height / 2, 14 * s))))) }
                for _ in 0..<(copyMisses > missed ? 1 : 2) { tried.append((y, r.minX)) }
                if channel { copyMisses = missed }
                if copyHits == 0 && copyMisses >= 6 && !(opt.mode == "auto" && drv.background) { exactOff = true; log("Меню «Копировать» не срабатывает, беру текст распознаванием") }
            }
            guard whole, r.width > 48 * s, r.height > 48 * s else { continue }
            if media.suffix(60).contains(where: { abs($0.y - y) < Int(14 * s) && abs($0.x + p.minX - r.minX) < 14 * s }) { continue }
            var kind = "photo"
            if share > 0.45 && !(channel && r.height > 90 * s) {
                // однотонное: это пузырь или карточка, кроме снимков документов с мелким текстом
                guard r.height > 90 * s, hist.count > 24, let c = i.crop(r) else { continue }
                let hs = ocrPass(c, ["zh-Hans", "en-US"]).map { $0.box.height }.sorted()
                guard hs.count >= 4, hs[hs.count / 2] < 9 * s else { continue }
                kind = "document-photo"
            }
            var file: String?
            res.photos += 1
            let base = String(format: "%@/photos/p%05d", dir, res.photos)
            if opt.photos && !viewerBroken && !channel { file = grabMedia(CGPoint(x: r.midX, y: r.midY), base) }
            if file != nil { res.photosFull += 1 } else if let c = i.crop(r) { file = base + "-chat.png"; savePNG(c, file!) }
            media.append(Media(y: y, h: Int(r.height), x: r.minX - p.minX, w: r.width, file: file.map { "photos/" + ($0 as NSString).lastPathComponent }, kind: kind))
        }
        // текст
        let ox = CGFloat(cols.0?.upperBound ?? 0), oy = CGFloat(cols.1?.upperBound ?? 0)
        // распознаём только новое сверху и запас на строку, разрезанную краем прошлого кадра
        let deep = min(CGFloat(H), CGFloat(fresh) + 90 * s)
        guard let crop = i.crop(CGRect(x: p.minX + ox, y: p.minY, width: p.width - ox - oy, height: deep)) else { return }
        let t = top, fr = frame
        slots.wait(); group.enter()
        queue.async {
            var found: [Seen] = []
            let edge = 3 * s, lowest = CGFloat(floor == H ? H : floor)
            for l in autoreleasepool(invoking: { ocr(crop) }) {
                let x = l.box.minX + ox, y0 = l.box.minY, y1 = l.box.maxY
                if y0 <= edge || y1 >= deep - edge || y1 >= lowest { continue }
                let plain = !i.at(Int(p.minX + x - 4 * s), Int(p.minY + l.box.midY)).far(bg, 6)
                found.append(Seen(text: l.text, x: x, y: t + Int(y0), w: l.box.width, h: l.box.height, fy: Int(y0), frame: fr, conf: l.conf, plain: plain, tone: i.at(Int(p.minX + x - 4 * s), Int(p.minY + l.box.midY))))
            }
            lock.lock(); texts += found; lock.unlock()
            slots.signal(); group.leave()
        }
    }

    autoreleasepool { process(img, fresh: H) }
    var rows = Rows(img, p), stuck = 0, pressed = 0
    // шаг такой, чтобы любое фото хотя бы раз попало на экран целиком
    let step = max(CGFloat(H) * 0.3 / s, min(CGFloat(H) * 0.55 / s, CGFloat(H) / s - 64 - 260))
    while true {
        if copyHits == 0 && copyMisses >= 6 && !exactOff && drv.background && opt.mode == "auto" { copyMisses = 0; throw Trouble.disturbed("меню WeChat в фоне не слушается") }
        drv.scroll(center, step)
        var n = try drv.settled(p)
        if sameFraction(headImg, n, head) < 0.8 {
            let was = squash(headImg.crop(head).map { ocr($0).map { $0.text }.joined() } ?? ""), now = squash(n.crop(head).map { ocr($0).map { $0.text }.joined() } ?? "")
            if !now.isEmpty && !was.isEmpty && !now.hasPrefix(was.prefix(6)) && !was.hasPrefix(now.prefix(6)) { throw Trouble.disturbed("в WeChat открыли другой чат") }
        }
        var nr = Rows(n, p), m = shift(rows, nr, expect: Int(step * s))
        if m == nil {
            // проскочили: возвращаемся мелкими шагами, пока не найдём общий кусок
            for _ in 0..<8 {
                drv.scroll(center, -step * 0.4); n = try drv.settled(p); nr = Rows(n, p); m = shift(rows, nr, expect: 0)
                if m != nil { break }
            }
        }
        if let m = m {
            if m.d < Int(4 * s) {
                // стоим: либо начало истории, либо идёт подгрузка
                stuck += 1
                if stuck == 2 && pressed < 5 && pressMore(n, p, &res, channel) { pressed += 1; stuck = 0; pause(0.5); rows = nr; continue }
                if stuck > 4 {
                    // начало истории: убеждаемся, что окно ещё слушается, а не просто замерло
                    if top < 0 {
                        drv.scroll(center, -step); let c = try drv.settled(p)
                        if abs(shift(Rows(c, p), rows, expect: Int(step * s))?.d ?? 999) < Int(4 * s) { throw Trouble.disturbed("WeChat перестал слушаться прокрутки") }
                    } else if let ok = try listListens() {
                        if !ok { throw Trouble.disturbed("WeChat перестал слушаться прокрутки") }
                    } else { res.oneScreen = true }
                    res.cut = pressed >= 5
                    break
                }
                pause([0.4, 0.8, 1.6, 3.0][stuck - 1]); continue
            }
            stuck = 0; pressed = 0; top -= m.d; autoreleasepool { process(n, fresh: m.d) }
        } else {
            res.gaps += 1; anim += 1
            log("  Пропуск в истории около кадра \(frame): кадры не сошлись")
            top -= H + Int(200 * s); autoreleasepool { process(n, fresh: H) }
            if anim > 50 { throw Trouble.disturbed("кадры не сходятся") }
        }
        rows = nr
        if frame % 50 == 0 { log("  ...\(frame) экранов") }
    }
    flush(); group.wait()

    // страницы сняты от новых к старым, нумеруем от старых
    for k in stride(from: page, to: 0, by: -1) {
        let to = dir + String(format: "/pages/page_%05d.jpg", page - k + 1)
        try? fm.removeItem(atPath: to); try? fm.moveItem(atPath: dir + String(format: "/pages/tmp_%05d.jpg", k), toPath: to)
    }

    // плавающие кнопки: один текст на одном месте экрана при разной прокрутке
    var spots: [String: Set<Int>] = [:]
    for t in texts { spots["\(t.fy / 4)|\(Int(t.x) / 4)|\(t.text)", default: []].insert(t.y - t.fy) }
    texts.removeAll { t in (spots["\(t.fy / 4)|\(Int(t.x) / 4)|\(t.text)"]?.count ?? 0) >= max(4, frame / 4) && !t.plain }
    // одна строка видна в нескольких кадрах: оставляем самую уверенную
    var lines: [Seen] = [], near: [Int: [Int]] = [:]
    for t in texts.sorted(by: { ($0.conf, $0.w) > ($1.conf, $1.w) }) {
        let b = (t.y + Int(t.h / 2)) / 80
        let dup = (-1...1).flatMap { near[b + $0] ?? [] }.contains { k in
            let o = lines[k]
            return abs(o.y + Int(o.h / 2) - t.y - Int(t.h / 2)) < Int(max(5 * s, min(o.h, t.h) * 0.5)) && min(o.x + o.w, t.x + t.w) - max(o.x, t.x) > 0.3 * min(o.w, t.w)
        }
        if !dup { near[b, default: []].append(lines.count); lines.append(t) }
    }
    if !channel { lines.removeAll { t in media.contains { m in t.y > m.y - 2 && t.y < m.y + m.h && t.x > m.x - 4 && m.kind == "photo" && t.x < m.x + m.w && !t.plain } } }
    lines.sort { ($0.y, $0.x) < ($1.y, $1.x) }
    faces.sort { $0.y < $1.y }

    // сообщения
    struct Out { var y: Int, author: String, me: Bool, avatar: String?, lines: [Seen], media: [Media], system: Bool, notes: [String] = [], translated: [String] = [], tone: RGB? = nil }
    var outs = faces.map { Out(y: $0.y, author: $0.me ? "Я" : "", me: $0.me, avatar: $0.file, lines: [], media: [], system: false) }
    var sys: [Out] = []
    func owner(_ y: Int) -> Int? {
        var a = 0, b = outs.count
        while a < b { let m = (a + b) / 2; if outs[m].y <= y + Int(6 * s) { a = m + 1 } else { b = m } }
        return a > 0 ? a - 1 : nil
    }
    for l in lines {
        if l.plain && abs(l.x + l.w / 2 - p.width / 2) < (moment(l.text) != nil ? 40 : 14) * s {
            sys.append(Out(y: l.y, author: "", me: false, avatar: nil, lines: [l], media: [], system: true)); continue
        }
        guard let k = owner(l.y) else { sys.append(Out(y: l.y, author: "?", me: false, avatar: nil, lines: [l], media: [], system: false)); continue }
        if !outs[k].me && outs[k].author.isEmpty && outs[k].lines.isEmpty && l.plain && l.y < outs[k].y + Int(16 * s) { outs[k].author = l.text } else { outs[k].lines.append(l) }
    }
    for m in media { if let k = owner(m.y) { outs[k].media.append(m) } else { sys.append(Out(y: m.y, author: "?", me: false, avatar: nil, lines: [], media: [m], system: false)) } }
    var exactAt = Set<Int>(), noCopyAt = Set<Int>(), docs: [Int: [String]] = [:]
    // сверху вниз: первым идёт само сообщение, под ним перевод и цитата, у них своё меню «Копировать»
    var taken: [Int: [(Int, Int)]] = [:]
    for c in copied.sorted(by: { ($0.y, $0.h) < ($1.y, $1.h) }) {
        guard let k = owner(c.y) else {
            if case .link(let u) = c.clip { res.links += 1; sys.append(Out(y: c.y + c.h - 1, author: "?", me: false, avatar: nil, lines: [Seen(text: u, x: c.x, y: c.y + c.h - 1, w: 1, h: 1, fy: 0, frame: 0, conf: 1, plain: false)], media: [], system: false)) }
            continue
        }
        let inside = outs[k].lines.indices.filter { outs[k].lines[$0].y >= c.y - Int(4 * s) && outs[k].lines[$0].y < c.y + c.h }
        switch c.clip {
        case .text(let t):
            // тот же пузырь, снятый на соседнем кадре
            if taken[outs[k].y, default: []].contains(where: { min($0.1, c.y + c.h) - max($0.0, c.y) > min($0.1 - $0.0, c.h) / 2 }) { continue }
            guard let own = ownLines(t, inside.map { outs[k].lines[$0].text }) else { continue }
            taken[outs[k].y, default: []].append((c.y, c.y + c.h))
            // выше есть своё сообщение, значит, скопировалась цитата или перевод под ним
            let above = outs[k].lines.contains { $0.y + Int($0.h / 2) < c.y && !$0.plain }
            if exactAt.contains(outs[k].y) || above {
                let translated = inside.contains { isTranslated(outs[k].lines[$0].text) }
                if !translated, !inside.isEmpty, let own = outs[k].tone ?? outs[k].lines.first?.tone, !own.far(c.tone, 6) {
                    // подложка та же, что у сообщения выше: это отдельное сообщение, у которого не нашлась аватарка
                    let below = outs[k].lines.filter { $0.y >= c.y - Int(4 * s) }
                    outs[k].lines.removeAll { $0.y >= c.y - Int(4 * s) }
                    var o = Out(y: c.y, author: outs[k].author, me: outs[k].me, avatar: outs[k].avatar, lines: below.filter { $0.y >= c.y + c.h && !covered($0.text, t) }, media: outs[k].media.filter { $0.y > c.y }, system: false)
                    outs[k].media.removeAll { $0.y > c.y }
                    o.lines.insert(Seen(text: t, x: c.x, y: c.y, w: 1, h: 1, fy: 0, frame: 0, conf: 1, plain: false, tone: c.tone), at: 0)
                    o.tone = c.tone
                    outs.insert(o, at: k + 1); exactAt.insert(c.y); taken[c.y, default: []].append((c.y, c.y + c.h))
                    continue
                }
                if !inside.isEmpty, own >= inside.count - (translated ? 1 : 0) {
                    for j in inside.reversed() { outs[k].lines.remove(at: j) }
                    if translated { outs[k].translated.append(t) } else { outs[k].notes.append(t) }
                }
                continue
            }
            // у длинного сообщения на снимок копирования попал только верх, остальное прочитано ниже
            let tail = outs[k].lines.indices.filter { !inside.contains($0) && outs[k].lines[$0].y >= c.y + c.h && covered(outs[k].lines[$0].text, t) }
            for j in (inside.prefix(own) + tail).sorted(by: >) { outs[k].lines.remove(at: j) }
            outs[k].lines.insert(Seen(text: t, x: c.x, y: c.y, w: 1, h: 1, fy: 0, frame: 0, conf: 1, plain: false), at: inside.first.map { min($0, outs[k].lines.count) } ?? outs[k].lines.count)
            exactAt.insert(outs[k].y); outs[k].tone = c.tone
        case .absent: noCopyAt.insert(outs[k].y)
        case .link(let u):
            noCopyAt.insert(outs[k].y); res.links += 1
            outs[k].lines.append(Seen(text: u, x: c.x, y: c.y + c.h, w: 1, h: 1, fy: 0, frame: 0, conf: 1, plain: false))
        case .file(let f):
            let to = "photos/" + (f as NSString).lastPathComponent
            if !fm.fileExists(atPath: dir + "/" + to) { try? fm.copyItem(atPath: f, toPath: dir + "/" + to) }
            if fm.fileExists(atPath: dir + "/" + to) { docs[outs[k].y, default: []].append(to) }
        }
    }
    for k in outs.indices where !outs[k].me && outs[k].author.isEmpty && outs[k].lines.count > 1 {
        let same = outs.filter { !$0.author.isEmpty && $0.avatar == outs[k].avatar }.map { $0.author }
        if same.contains(where: { distance($0, outs[k].lines[0].text) <= 1 }) { outs[k].author = outs[k].lines.removeFirst().text }
    }
    // имя автора в группе: мелкий серый текст иногда читается с ошибкой, выравниваем по большинству с той же аватаркой
    let others = outs.filter { !$0.me }, isGroup = others.filter { !$0.author.isEmpty }.count * 10 > others.count * 4
    if !isGroup {
        for k in outs.indices where !outs[k].me && !outs[k].author.isEmpty {
            if !squash(outs[k].author).isEmpty { outs[k].lines.insert(Seen(text: outs[k].author, x: 0, y: outs[k].y, w: 1, h: 1, fy: 0, frame: 0, conf: 1, plain: true), at: 0) }
            outs[k].author = ""
        }
    }
    var votes: [String: [String: Int]] = [:]
    for o in outs where !o.me && !o.author.isEmpty { votes[o.avatar ?? "", default: [:]][o.author, default: 0] += 1 }
    for k in outs.indices where !outs[k].me && isGroup {
        let v = votes[outs[k].avatar ?? ""] ?? [:]
        guard let top = v.max(by: { ($0.value, $0.key) < ($1.value, $1.key) })?.key else { outs[k].author = "?"; continue }
        if outs[k].author.isEmpty { let near = v.filter { distance($0.key, top) <= 2 }.reduce(0) { $0 + $1.value }; outs[k].author = near * 10 >= v.values.reduce(0, +) * 9 ? top : "?" } else if distance(outs[k].author, top) <= 2 || (v[outs[k].author, default: 0] * (top.count > 8 ? 3 : 8) <= v[top]! && unlike(outs[k].author, top) <= 0.6) { outs[k].author = top }
    }
    sys.removeAll { $0.system && moreWords.contains(squash($0.lines.map { $0.text }.joined())) }
    var all = (outs + sys).sorted { $0.y < $1.y }
    if channel {
        // публикации канала идут без аватарок: собираем соседние строки в одну запись
        var joined: [Out] = []
        for o in all {
            if var l = joined.last, !l.system, !o.system, l.author == "?" || l.author == row.name, let end = (l.lines.map { $0.y + Int($0.h) } + l.media.map { $0.y + $0.h }).max(), o.y - end < Int(34 * s) {
                l.lines += o.lines; l.media += o.media; joined[joined.count - 1] = l
            } else { joined.append(o) }
        }
        all = joined
        for k in all.indices where all[k].author == "?" { all[k].author = row.name }
    }

    let f = ISO8601DateFormatter()
    f.timeZone = .current
    var stamp: Date?
    var txt = "Чат: \(row.name)\nВыгружено: \(f.string(from: Date()))\n", json: [[String: Any]] = [], when = ""
    for o in all {
        var own = o.lines, translation = o.translated, quote = o.notes, extra: [String] = []
        if exactAt.contains(o.y), let k = own.firstIndex(where: { $0.w == 1 && $0.conf == 1 && !$0.plain }) {
            // после точного текста остались только строки перевода и цитаты
            var rest = Array(own[(k + 1)...].filter { !($0.w == 1 && $0.conf == 1) })
            own.removeAll { x in rest.contains { $0.y == x.y && $0.x == x.x && $0.text == x.text } }
            if let e = rest.lastIndex(where: { isTranslated($0.text) }) { translation = rest[..<e].map { $0.text } + translation; rest.removeSubrange(...e) }
            // строки на подложке самого сообщения — его же плохо прочитанный хвост, а не цитата
            if let tone = o.tone { extra = rest.filter { !$0.tone.far(tone, 6) }.map { $0.text }; rest.removeAll { !$0.tone.far(tone, 6) } }
            quote = rest.map { $0.text } + quote
        }
        let t = own.map { $0.text }.joined(separator: "\n")
        if o.system {
            var line = t, j: [String: Any] = ["type": "system"]
            if let m = moment(t) {
                line = m.text; when = m.text; stamp = m.date
                if res.from.isEmpty { res.from = line }; res.to = line
                if let d = m.date { j["time"] = f.string(from: d); if res.first == nil { res.first = d } }
            }
            else if t.count < 30, t.range(of: "\\d[:：]\\d{2}$", options: .regularExpression) != nil { when = t; stamp = nil }
            j["text"] = line
            txt += "\n— \(line) —\n"; json.append(j); continue
        }
        let who = o.me ? "Я" : o.author.isEmpty ? row.name : o.author
        var j: [String: Any] = ["type": o.media.isEmpty ? "message" : "media", "me": o.me, "author": who, "text": t, "time_marker": when]
        if let a = o.avatar { j["avatar"] = a }
        if let d = stamp { j["time"] = f.string(from: d) }
        if !translation.isEmpty { j["translation"] = translation.joined(separator: "\n") }
        if !quote.isEmpty { j["quote"] = quote.joined(separator: "\n") }
        if !extra.isEmpty { j["extra"] = extra.joined(separator: "\n") }
        let fs = o.media.compactMap { $0.file } + (docs[o.y] ?? [])
        if !t.isEmpty { res.texts += 1 }
        if exactAt.contains(o.y) { res.exact += 1; j["exact"] = true } else if noCopyAt.contains(o.y) && !t.isEmpty { res.noCopy += 1 }
        if t.isEmpty && fs.isEmpty { res.empty += 1; j["unread"] = true }
        if !fs.isEmpty { j["files"] = fs }
        json.append(j)
        txt += "\(who): \(t.isEmpty && fs.isEmpty ? "[не распознано, смотри pages]" : t)\(fs.isEmpty ? "" : (t.isEmpty ? "" : " ") + "[фото/видео: \(fs.joined(separator: ", "))]")\n"
        if !translation.isEmpty { txt += "    [перевод: \(translation.joined(separator: " "))]\n" }
        if !extra.isEmpty { txt += "    [ещё на снимке: \(extra.joined(separator: " "))]\n" }
        if !quote.isEmpty { txt += "    [в ответ на: \(quote.joined(separator: " "))]\n" }
        res.messages += 1
    }
    try txt.write(toFile: dir + "/chat.txt", atomically: true, encoding: .utf8)
    try JSONSerialization.data(withJSONObject: ["name": row.name, "gaps": res.gaps, "messages": json], options: [.prettyPrinted, .sortedKeys]).write(to: URL(fileURLWithPath: dir + "/chat.json"))
    return res
}

// MARK: - Все чаты


var progress = (readJSON(progressPath) as? [String: [String: Any]]) ?? [:]
if opt.redo { progress = progress.filter { v in opt.only.map { !squash(v.value["name"] as? String ?? "").contains(squash($0)) } ?? false } }
let looking = opt.look != nil || opt.lookList
var lookFolder: String?, lookOK = false
var exporting = false, lap = 0, skipped = false, walked = true
var handled = Set<String>(), problems: [String] = [], count = 0, stopped = false

/// Имя чата из ключа, без номера тёзки.
func plain(_ k: String) -> String { k.components(separatedBy: "#")[0].components(separatedBy: "~")[0] }
func picture(_ k: String) -> String { k.components(separatedBy: "#").last ?? "" }
/// Разница аватарок. Правый верхний угол не сравниваем: там бывает красный кружок непрочитанных.
func faceDistance(_ a: String, _ b: String) -> Int {
    let p = bytes(picture(a)), q = bytes(picture(b))
    guard p.count == 48, q.count == 48 else { return 999 }
    var sum = 0
    for k in 0..<48 where !(9..<12).contains(k) { sum += abs(p[k] - q[k]) }
    return sum / 45
}
/// Чат считается тем же, только если имя совпало полностью и аватарка та же. Лучше открыть чат дважды, чем молча пропустить похожий.
func sameKey(_ a: String, _ b: String) -> Bool {
    a.components(separatedBy: "#")[0] == b.components(separatedBy: "#")[0] && faceDistance(a, b) <= 5
}
func isDone(_ k: String) -> Bool { handled.contains { sameKey($0, k) } || (exporting && progress.keys.contains { sameKey($0, k) }) }

/// Длина самого длинного общего куска.
func common(_ a: String, _ b: String) -> Int {
    let a = Array(a), b = Array(b); var best = 0, d = [Int](repeating: 0, count: b.count + 1)
    for i in a.indices { var p = 0; for j in b.indices { let t = d[j + 1]; d[j + 1] = a[i] == b[j] ? p + 1 : 0; p = t; best = max(best, d[j + 1]) } }
    return best
}

/// Имя открытого чата и число участников, если это группа: у групп в шапке стоит «(12)».
func headerName(_ i: Img) -> (name: String, members: Int) {
    guard let c = i.crop(header(i, geo)) else { return ("", 0) }
    let l = ocr(c).filter { $0.box.height > 8 * drv.scale }.sorted { $0.box.minX < $1.box.minX }
    guard let f = l.max(by: { $0.box.height * min($0.box.width, 200) < $1.box.height * min($1.box.width, 200) }) else { return ("", 0) }
    let t = l.filter { abs($0.box.midY - f.box.midY) < 6 * drv.scale }.map { $0.text }.joined(separator: " ")
    guard let r = t.range(of: "\\s*[(（]\\s*\\d+\\s*[)）]", options: .regularExpression) else { return (t, 0) }
    return (String(t[..<r.lowerBound]), Int(t[r].filter { $0.isNumber }) ?? 0)
}

enum Opened { case ok(String, Int), moved, other, folder }
/// Открывает чат и проверяет, что под курсором была именно эта строка, а не соседняя: список переставляется, когда приходят сообщения.
func open(_ row: Row, _ before: [Row]) throws -> Opened {
    for _ in 0..<3 {
        drv.click(row.center); pause(0.5)
        let i = try drv.settled(), rows = listRows(i, geo, drv.scale)
        // список сменился целиком: это папка со свёрнутыми чатами или каналами
        let kept = before.filter { b in rows.contains { faceDistance($0.key, b.key) <= 5 } }.count
        if inFolder == nil && before.count > 1 && kept * 3 < before.count { return .folder }
        guard let n = rows.min(by: { abs($0.center.y - row.center.y) < abs($1.center.y - row.center.y) }),
              abs(n.center.y - row.center.y) < 20 * drv.scale, faceDistance(n.key, row.key) <= 5 else { return .moved }
        let h = headerName(i), a = squash(h.name), b = squash(row.name)
        if b.isEmpty || common(a, b) >= min(4, max(1, b.count - 1)) { return .ok(h.name.isEmpty ? (row.name.isEmpty ? "Без имени" : row.name) : h.name, h.members) }
    }
    return .other
}

/// Средние яркости по сетке: грубый отпечаток куска экрана.
func grid(_ i: Img, _ p: CGRect, _ nx: Int, _ ny: Int) -> String {
    var o = ""
    for cy in 0..<ny { for cx in 0..<nx {
        var t = 0, n = 0
        for y in stride(from: Int(p.minY + p.height * CGFloat(cy) / CGFloat(ny)), to: Int(p.minY + p.height * CGFloat(cy + 1) / CGFloat(ny)), by: 3) {
            for x in stride(from: Int(p.minX + p.width * CGFloat(cx) / CGFloat(nx)), to: Int(p.minX + p.width * CGFloat(cx + 1) / CGFloat(nx)), by: 3) { t += i.lum(x, y); n += 1 }
        }
        o += String(format: "%02x", t / max(n, 1))
    } }
    return o
}
func fingerprint(_ i: Img) -> String { var p = geo.pane; p.size.height *= 0.8; return grid(i, p, 12, 12) }
/// Область под перепиской: клетки, где что-то нарисовано. У обычных чатов там значки поля ввода, у каналов их нет.
func footprint(_ i: Img) -> String {
    let c = 10 * drv.scale, x0 = geo.pane.minX, y0 = geo.pane.maxY + 2 * drv.scale
    var o = ""
    for cy in 0..<13 { for cx in 0..<32 {
        var lo = 999, hi = 0
        for y in stride(from: Int(y0 + CGFloat(cy) * c), to: min(i.h, Int(y0 + CGFloat(cy + 1) * c)), by: 2) {
            for x in stride(from: Int(x0 + CGFloat(cx) * c), to: min(i.w, Int(x0 + CGFloat(cx + 1) * c)), by: 2) { let l = i.lum(x, y); lo = min(lo, l); hi = max(hi, l) }
        }
        o += hi - lo > 24 ? "1" : "0"
    } }
    return o
}
func screenGap(_ a: String, _ b: String) -> Int {
    let p = bytes(a), q = bytes(b)
    return p.count == q.count && !p.isEmpty ? zip(p, q).reduce(0) { $0 + abs($1.0 - $1.1) } : 99999
}
func sameFoot(_ a: String, _ b: String) -> Bool {
    let z = zip(a, b), union = z.filter { $0 == "1" || $1 == "1" }.count
    return z.filter { $0 != $1 }.count * 4 <= union
}
/// Значки обычного поля ввода на месте. Черновик может добавить лишнего, а карточки канала закрывают почти всё.
func hasInputBar(_ foot: String, _ sample: [Character]) -> Bool {
    let f = Array(foot), size = sample.filter { $0 == "1" }.count, busy = f.filter { $0 == "1" }.count
    if size < 4 { return busy <= 12 }
    let hit = zip(sample, f).filter { $0 == "1" && $1 == "1" }.count
    return hit * 10 >= size * 7 && (busy - hit) * 100 <= f.count * 35
}

// MARK: - База: что вообще есть в WeChat

let kinds = ["личный", "группа", "канал", "служебный"]
let serviceNames: Set<String> = ["文件传输助手", "filetransfer", "微信团队", "wechatteam", "weixinteam", "微信支付", "wechatpay", "weixinpay", "服务通知", "servicenotifications", "servicenotification", "qq邮箱提醒", "腾讯新闻", "tencentnews", "передачафайлов"]
/// В этих разделах только карточки, нажимать на них незачем.
let cardsOnly: Set<String> = ["微信支付", "wechatpay", "weixinpay", "服务通知", "servicenotifications", "servicenotification", "腾讯新闻", "tencentnews"]
func classify() {
    let chats = base.filter { ($0.value["kind"] as? String) != "папка" && $0.value["foot"] is String }
    let foot = { (k: String) -> String in base[k]?["foot"] as? String ?? "" }
    // образец обычного поля ввода: берём у групп, а если групп нет, самый частый вид
    var normal = chats.filter { ($0.value["members"] as? Int ?? 0) > 0 }.keys.map(foot)
    if normal.isEmpty {
        let some: [String] = chats.keys.sorted().prefix(60).map(foot)
        let packs: [[String]] = some.map { a in some.filter { b in sameFoot(a, b) } }
        normal = packs.max { a, b in a.count < b.count } ?? []
    }
    let marks: [[Character]] = normal.map { Array($0) }
    var sample = [Character](repeating: "0", count: 416)
    for k in sample.indices {
        let votes = marks.filter { m in k < m.count && m[k] == "1" }.count
        if votes > 0 && votes * 10 >= marks.count * 6 { sample[k] = "1" }
    }
    for (k, v) in chats {
        let usual = hasInputBar(foot(k), sample)
        let folder = squash(v["folder"] as? String ?? ""), channels = ["订阅", "公众", "服务号", "subscription", "official", "подписк"].contains { folder.contains($0) }
        let kind: String
        if serviceNames.contains(plain(k)) { kind = "служебный" }
        else if v["members"] as? Int ?? 0 > 0 { kind = "группа" }
        else if channels || !usual { kind = "канал" }
        else { kind = "личный" }
        base[k]?["kind"] = v["real"] != nil && kind == "канал" ? "личный" : kind
        base[k]?["input"] = usual || v["real"] != nil
    }
}
func exportable() -> [String] {
    base.filter { v in (v.value["kind"] as? String ?? "") != "папка" && v.value["closed"] == nil && (opt.only == nil || squash(v.value["name"] as? String ?? "").contains(squash(opt.only!))) }
        .sorted { ($0.value["order"] as? Int ?? 0) < ($1.value["order"] as? Int ?? 0) }.map { $0.key }
}
func pending() -> [String] {
    let all = exportable(), left = all.filter { progress[$0] == nil }
    // снятые под новым номером тёзки закрывают столько же старых записей
    var late: [String: Int] = [:]
    for k in all where base[k]?["late"] != nil && progress[k] != nil { late[plain(k) + "#" + picture(k), default: 0] += 1 }
    return left.filter { k in
        guard let g = late.keys.first(where: { sameKey($0, plain(k) + "#" + picture(k)) }), late[g]! > 0 else { return true }
        late[g]! -= 1; return false
    }
}
func summary() -> String {
    let n = { (k: String) in base.values.filter { $0["kind"] as? String == k }.count }
    return "В базе чатов: \(base.count - n("папка")). Личных \(n("личный")), групп \(n("группа")), каналов \(n("канал")), служебных \(n("служебный"))" + (n("папка") > 0 ? ". Папок со свёрнутыми чатами \(n("папка"))" : "")
}
func ordered() -> [(key: String, value: [String: Any])] { base.sorted { ($0.value["order"] as? Int ?? 0) < ($1.value["order"] as? Int ?? 0) } }
func saveBase() {
    if looking { return }
    writeJSON(["complete": baseComplete, "chats": base], basePath)
    var csv = "\u{feff}№;Имя;Тип;Участников;Папка;Статус;Сообщений;С;По;Текст скопирован точно;Ссылок;Фото и видео;Пропусков;Где лежит\n"
    for (n, e) in ordered().enumerated() {
        let v = e.value, d = progress[e.key]
        func t(_ x: Any?) -> String { "\"" + (x.map { "\($0)" } ?? "").replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let status = v["kind"] as? String == "папка" ? "папка" : d != nil ? "снят" : v["closed"] != nil ? "не открывается" : "ещё не снят"
        let left = [String(n + 1), t(v["name"]), t(v["kind"]), t(v["members"] as? Int ?? 0 > 0 ? v["members"] : nil), t(v["folder"]), t(status)]
        let right = [t(d?["messages"]), t(d?["from"]), t(d?["to"]), t(d?["exact"]), t(d?["links"]), t(d?["photos"]), t(d?["gaps"]), t(d?["dir"])]
        csv += (left + right).joined(separator: ";") + "\n"
    }
    try? csv.write(toFile: opt.out + "/base.csv", atomically: true, encoding: .utf8)
}
func add(_ key: String, _ name: String, _ v: [String: Any]) {
    var e = v
    e["name"] = name; e["order"] = (base.values.compactMap { $0["order"] as? Int }.max() ?? 0) + 1
    base[key] = e
}

func windowSize() -> String { "\(Int(drv.win.frame.width))x\(Int(drv.win.frame.height))@\(drv.scale)" }
/// Находит открытый чат в базе по имени, аватарке и содержимому либо даёт ему новый ключ.
func identify(_ name: String, _ pic: String, _ screen: String, group: Int) -> (key: String, new: Bool) {
    let sq = squash(name), me = sq + "#" + pic, shades = bytes(screen), blank = (shades.max() ?? 0) - (shades.min() ?? 0) < 6
    let near = base.filter { $0.value["foot"] is String && faceDistance($0.key, me) <= 5 && distance(plain($0.key), sq) <= 2 }
        .map { (key: $0.key, gap: screenGap($0.value["screen"] as? String ?? "", screen), exact: plain($0.key) == sq) }.sorted { $0.gap < $1.gap }
    let same = near.filter { $0.exact }
    if exporting && same.count > 1 {
        // тёзки: сначала сверяем с уже снятыми, потом ищем среди оставшихся
        let taken = same.filter { progress[$0.key] != nil }, rest = same.filter { progress[$0.key] == nil }
        if let t = taken.first(where: { screenGap(progress[$0.key]?["screen"] as? String ?? "", screen) <= 60 }) { return (t.key, false) }
        if let t = rest.first(where: { $0.gap <= 60 }) { return (t.key, false) }
        // окно поменяло размер после переписи, и снимки не сравнить: этот чат точно не из снятых, значит, один из оставшихся
        let fair = taken.allSatisfy { progress[$0.key]?["size"] as? String == windowSize() }
        if fair, let t = rest.first(where: { base[$0.key]?["size"] as? String != windowSize() }) { return (t.key, false) }
        // чат изменился, и непонятно, который это из тёзок: лучше снять лишний раз, чем записать под чужим ключом
        if !rest.isEmpty { return (sq + "~\(same.count + 1)#" + pic, true) }
        if group <= same.count { return (same[0].key, false) }
    }
    if let c = near.first(where: { $0.exact ? $0.gap <= 60 : !blank && $0.gap <= 20 }) { return (c.key, false) }
    guard let first = same.first else { return (me, true) }
    if group > same.count { return (sq + "~\(same.count + 1)#" + pic, true) }
    return (first.key, false)
}

// MARK: - Обход списка чатов

let listPoint = { CGPoint(x: (geo.listL + geo.listR) / 2, y: (drv.win.frame.height * drv.scale) * 0.6) }
var moves = 0, fails: [String: Int] = [:], verify = false, looked = Set<String>(), sweepNo = 0
let baseWindows = Set(windows(drv.pid).map { $0.id })
/// Чаты с одинаковыми именем и аватаркой: открываем каждый и сравниваем содержимое, чтобы не пропустить тёзку.
var twins: [String: (size: Int, next: Int)] = [:], lastSeen: [String: (screen: Int, y: CGFloat)] = [:], screenNo = 0
func keyed(_ r: Row, _ k: String) -> Row { Row(name: r.name, avatar: r.avatar, center: r.center, key: k) }
func nextTwin(_ rows: [Row]) -> (row: Row, group: Int)? {
    if exporting {
        // в базе остался неснятый чат с таким же именем и аватаркой
        let left = pending()
        for (n, a) in rows.enumerated() {
            let name = squash(a.name)
            let wanted = left.contains { k in
                faceDistance(k, a.key) <= 5 && !name.isEmpty && (plain(k).hasPrefix(name) || name.hasPrefix(plain(k)))
            }
            if wanted && looked.insert("\(sweepNo)|\(screenNo)|\(n)|\(name)").inserted { return (a, 1) }
        }
        return nil
    }
    for a in rows {
        let group = rows.filter { sameKey($0.key, a.key) }
        let id = twins.keys.first { sameKey($0, a.key) } ?? a.key
        var t = twins[id] ?? (size: 1, next: 0)
        if group.count > t.size { t = (size: group.count, next: 0); twins[id] = t }
        if group.count > 1 && t.next < group.count { twins[id] = (size: t.size, next: t.next + 1); return (keyed(group[t.next], id), t.size) }
        // на проверочном проходе тот же чат встретился снова далеко внизу: это другой чат, список так не переставляется
        let before = lastSeen[id]
        if verify { lastSeen[id] = (screenNo, group.last!.center.y) }
        if let b = before, verify, screenNo - b.screen > 1 || (screenNo - b.screen == 1 && a.center.y > b.y + 20 * drv.scale), group.count == 1, t.size == 1 { twins[id] = (size: 2, next: 2); return (keyed(a, id), 2) }
    }
    return nil
}

func export(_ row: Row, _ key: String, _ name: String, _ screen: String, _ list: Img) throws {
    var kind = base[key]?["kind"] as? String ?? "личный", hasInput = base[key]?["input"] as? Bool ?? true
    let chat = Row(name: name, avatar: row.avatar, center: row.center, key: key)
    let safe = name.replacingOccurrences(of: "[/:\\\\*?\"<>|\\s]+", with: "_", options: .regularExpression).replacingOccurrences(of: "-old-", with: "_old_").replacingOccurrences(of: ".part", with: "_part")
    let dir = opt.out + "/chats/" + safe.prefix(50) + "_" + short(key), part = dir + ".part"
    try? fm.removeItem(atPath: part)
    try fm.createDirectory(atPath: part, withIntermediateDirectories: true)
    if let a = list.crop(row.avatar) { savePNG(a, part + "/avatar.png") }
    log("Чат \(progress.count + 1) из \(exportable().count): \(name) (\(kind))")
    let t0 = Date(), usual = geo
    var r: ChatResult?
    do {
        if !hasInput {
            // поля ввода нет, переписка занимает окно до самого низа
            var g = geo
            g.pane.size.height = drv.win.frame.height * drv.scale - 12 * drv.scale - g.pane.minY
            if let c = try calibrate() {
                if abs(c.pane.maxY - geo.pane.maxY) < 8 * drv.scale { g = geo; hasInput = true }
                else if c.pane.maxY > geo.pane.maxY { g.pane.size.height = c.pane.maxY - g.pane.minY }
            }
            geo = g
        }
        if hasInput && kind == "канал" && (base[key]?["folder"] as? String ?? "").isEmpty { kind = "личный"; base[key]?["kind"] = kind; base[key]?["real"] = true }
        defer { geo = usual }
        r = try exportChat(chat, part, channel: kind == "канал" || !hasInput || cardsOnly.contains(plain(key)))
    } catch Trouble.disturbed(let why) {
        fails[key, default: 0] += 1
        log("  Помешали: \(why). Попытка \(fails[key]!) из 3"); pause(3)
        if why.contains("слуша") && opt.mode == "auto" { drv.background = false; log("Дальше работаю на переднем плане, мышь будет занята") }
        _ = closeViewer(baseWindows)
        refit()
        if fails[key]! < 3 { return }
        handled.insert(row.key)
    }
    guard let ok = r else { problems.append("\(name): не снят, трижды помешали"); return }
    handled.insert(row.key)
    if fm.fileExists(atPath: dir) { try fm.moveItem(atPath: dir, toPath: dir + "-old-\(Int(Date().timeIntervalSince1970))") }
    try fm.moveItem(atPath: part, toPath: dir)
    count += 1
    var e: [String: Any] = ["name": name, "kind": kind, "screen": screen, "size": windowSize(), "dir": (dir as NSString).lastPathComponent, "messages": ok.messages]
    e["exact"] = ok.exact; e["texts"] = ok.texts; e["no_copy"] = ok.noCopy; e["links"] = ok.links; e["from"] = ok.from; e["to"] = ok.to
    if let d = ok.first { e["first"] = d.timeIntervalSince1970 }
    e["gaps"] = ok.gaps; e["photos"] = ok.photos; e["photos_full"] = ok.photosFull; e["phone"] = ok.phone; e["empty"] = ok.empty; e["cut"] = ok.cut; e["one_screen"] = ok.oneScreen
    progress[key] = e
    writeJSON(progress, progressPath); saveBase()
    let fromShot = ok.texts - ok.exact - ok.noCopy
    log("  Готово: сообщений \(ok.messages), с \(ok.from) по \(ok.to), текст скопирован точно \(ok.exact), карточек и файлов \(ok.noCopy), прочитано со снимка \(fromShot)")
    log("  Ссылок \(ok.links), фото и видео \(ok.photos) (открыто \(ok.photosFull)), пропусков \(ok.gaps), экранов \(ok.frames), \(Int(Date().timeIntervalSince(t0))) с")
}

/// Снимки открытого чата для проверки: самые новые или самые старые сообщения.
func look(_ name: String) throws {
    let s = drv.scale, p = geo.pane, at = CGPoint(x: p.midX, y: p.midY), n = opt.look ?? 0
    var i = try drv.settled(p), same = 0, res = ChatResult(), pressed = 0
    while same < (opt.oldest ? 5 : 2) {
        drv.scroll(at, (opt.oldest ? 1 : -1) * p.height * 3 / s)
        let b = try drv.settled(p)
        if still(i, b, p) {
            same += 1
            if opt.oldest && same == 2 && pressed < 5 && pressMore(b, p, &res, false) { pressed += 1; same = 0 }
            if opt.oldest { pause(0.6) }
        } else { same = 0; pressed = 0 }
        i = b
    }
    for k in 1...opt.screens {
        let path = String(format: "%@/look/chat_%03d_%@_%d.jpg", opt.out, n, opt.oldest ? "oldest" : "newest", k)
        if let c = i.crop(CGRect(x: geo.listR, y: 0, width: CGFloat(i.w) - geo.listR, height: CGFloat(i.h))) { saveJPG(c, path) }
        log("Снимок \(k), чат «\(name)»: \(path)")
        drv.scroll(at, (opt.oldest ? -1 : 1) * p.height * 0.8 / s)
        let b = try drv.settled(p)
        if still(i, b, p) { break }
        i = b
    }
}
/// Снимки всего списка чатов сверху вниз.
func lookList(_ folder: String? = nil) throws {
    let r = CGRect(x: geo.listL, y: 0, width: geo.listR - geo.listL, height: drv.win.frame.height * drv.scale)
    var i = try drv.settled(), n = 0
    for _ in 0..<200 { drv.scroll(listPoint(), 3000); let b = try drv.settled(); if still(i, b, r) { break }; i = b }
    while n < 200 {
        n += 1
        let path = opt.out + "/look/" + (folder == nil ? "list" : "folder_\(opt.look ?? 0)") + String(format: "_%03d.jpg", n)
        if let c = i.crop(r) { saveJPG(c, path) }
        log("\(folder.map { "Папка «\($0)»" } ?? "Список"), снимок \(n): \(path)")
        drv.scroll(listPoint(), -drv.win.frame.height * 0.7)
        let b = try drv.settled()
        if still(i, b, r) { break }
        i = b
    }
}

/// Один проход списка сверху вниз. При переписи каждый новый чат попадает в базу, при выгрузке снимается.
func sweep(_ folder: String) throws {
    let outer = (lastSeen, screenNo)
    lastSeen = [:]; screenNo = 0
    defer { lastSeen = outer.0; screenNo = outer.1 }
    var listRect: CGRect { CGRect(x: geo.listL, y: geo.pane.minY, width: geo.listR - geo.listL - 4, height: drv.win.frame.height * drv.scale - geo.pane.minY) }
    var i = try drv.shot(), idle = 0
    for _ in 0..<200 { drv.scroll(listPoint(), 3000); let n = try drv.settled(); if still(i, n, listRect) { break }; i = n }
    while idle < 2 && !stopped {
        i = try drv.settled()
        let rows = listRows(i, geo, drv.scale), whole = rows.filter { $0.avatar.maxY < CGFloat(i.h) - 4 }
        var target = whole.first { !isDone($0.key) }, group = 1
        if target == nil, let t = nextTwin(whole) { target = t.row; group = t.group }
        guard let row = target else {
            screenNo += 1
            drv.scroll(listPoint(), -(drv.win.frame.height * drv.scale) * 0.5 / drv.scale)
            idle = still(i, try drv.settled(), listRect) ? idle + 1 : 0
            continue
        }
        idle = 0
        if exporting && (count >= opt.limit || Date().timeIntervalSince(startTime) > opt.minutes * 60) { stopped = true; return }
        let known = base.first { ($0.value["kind"] as? String) == "папка" && faceDistance($0.key, row.key) <= 5 && distance(plain($0.key), plain(row.key)) <= 2 }
        if let o = opt.only, exporting, known == nil, !squash(row.name).contains(squash(o)) { handled.insert(row.key); continue }
        if let f = lookFolder, known?.key != f { handled.insert(row.key); continue }
        if looking, known == nil, let k = pending().first {
            let a = plain(row.key), b = plain(k)
            if faceDistance(k, row.key) > 5 || !(a.hasPrefix(b) || b.hasPrefix(a)) { handled.insert(row.key); continue }
        }
        if exporting, lap > 1, let f = known, !pending().contains(where: { base[$0]?["folder"] as? String == f.value["name"] as? String }) { handled.insert(row.key); continue }
        switch try open(row, whole) {
        case .moved:
            moves += 1
            if moves > 20 { handled.insert(row.key); moves = 0; skipped = true; log("«\(row.name)»: строка всё время переезжает, пока пропускаю") }
        case .other:
            fails[row.key, default: 0] += 1
            if fails[row.key]! < 3 { _ = closeViewer(baseWindows); pause(1); continue }
            handled.insert(row.key)
            if !base.keys.contains(where: { sameKey($0, row.key) }) {
                add(row.key, row.name, ["kind": "служебный", "folder": folder, "closed": true]); saveBase()
                log("«\(row.name)» не открывается как чат")
            }
        case .folder:
            let title = known?.value["name"] as? String ?? row.name
            setFolder(title, row.key, whole)
            if known == nil { add(row.key, title, ["kind": "папка"]); saveBase(); log("Папка «\(title)», захожу внутрь") }
            if lookFolder != nil { try lookList(title); lookOK = true; stopped = true; return }
            try sweep(title)
            try leaveFolder(geo)
            handled.insert(row.key)
        case .ok(let name, let members):
            moves = 0
            i = try drv.settled()
            let screen = fingerprint(i), id = identify(name, picture(row.key), screen, group: group)
            if id.new {
                add(id.key, name, ["members": members, "folder": folder, "screen": screen, "size": windowSize(), "foot": footprint(i)])
                if exporting { if id.key.contains("~") { base[id.key]?["late"] = true }; classify() }
                saveBase()
                if exporting { log("Новый чат, его не было в переписи: \(name)") }
                else { log("  \(base.count). \(name)\(members > 0 ? ", группа, \(members) участников" : "")") }
            }
            if !exporting || progress[id.key] != nil { handled.insert(row.key); continue }
            if looking { try look(name); lookOK = true; stopped = true; return }
            try export(row, id.key, name, screen, i)
        }
    }
}
/// Проход с восстановлением после помех.
func pass() -> Bool {
    skipped = false
    for _ in 0..<6 {
        do { try leaveFolder(geo); sweepNo += 1; try sweep(""); return !skipped } catch {
            log("Сбой при обходе списка: \(error)")
            pause(3); refit()
        }
    }
    return false
}

if looking {
    try? fm.createDirectory(atPath: opt.out + "/look", withIntermediateDirectories: true)
    var ok = false
    if opt.lookList { ok = (try? leaveFolder(geo)) != nil && (try? lookList()) != nil }
    else {
        let all = ordered(), n = opt.look ?? 0
        guard n >= 1, n <= all.count, all[n - 1].value["closed"] == nil else { die("чат с номером \(n) открыть нельзя: его нет в base.csv или он не открывается в WeChat") }
        let target = all[n - 1].key, folder = all[n - 1].value["kind"] as? String == "папка"
        if folder { lookFolder = target }
        // остальные чаты считаем снятыми, тогда обход откроет только нужный; на диск это не пишется
        for e in all where e.key != target && progress[e.key] == nil && e.value["kind"] as? String != "папка" { progress[e.key] = [:] }
        progress[target] = nil
        opt.only = nil; opt.limit = .max; exporting = true; lap = folder ? 1 : 2
        _ = pass(); ok = lookOK
        try? leaveFolder(geo)
    }
    try? fm.removeItem(atPath: tmpDir)
    if !ok { die("не удалось открыть нужное в WeChat") }
    exit(0)
}

let absent = opt.only != nil && exportable().isEmpty
if absent { log("В базе нет чата «\(opt.only!)», прохожу список заново") }
if !baseComplete || opt.census || absent {
    log("Перепись: открываю каждый чат по одному разу и собираю базу")
    _ = pass()
    handled = handled.filter { k in base.contains { $0.value["kind"] as? String != "папка" && sameKey($0.key, k) } }
    verify = true
    log("Проверяю список второй раз, не пропущен ли кто")
    let b = pass()
    verify = false; baseComplete = b
    classify(); saveBase()
}
log(summary())
log("База: \(opt.out)/base.csv")

if !opt.census {
    exporting = true
    for n in 1...4 {
        handled = []; lap = n
        if n > 1 { log("Сверка с базой: не снято \(pending().count), прохожу список ещё раз") }
        walked = pass()
        if stopped || pending().isEmpty { break }
    }
}

// MARK: - Файлы и видео, которые WeChat уже скачал

var fileCount = 0, fileOld = 0
if opt.files && !stopped && !opt.census && opt.only == nil {
    let roots = ["/Library/Containers/com.tencent.xinWeChat/Data/Documents/xwechat_files", "/Documents/xwechat_files"].map { NSHomeDirectory() + $0 }
    for root in roots {
        for acc in (try? fm.contentsOfDirectory(atPath: root)) ?? [] {
            for kind in ["file", "video"] {
                let src = "\(root)/\(acc)/msg/\(kind)"
                guard let e = fm.enumerator(atPath: src) else { continue }
                for case let rel as String in e {
                    var isDir: ObjCBool = false
                    let from = src + "/" + rel, to = "\(opt.out)/files/\(acc)/\(kind)/\(rel)"
                    guard fm.fileExists(atPath: from, isDirectory: &isDir), !isDir.boolValue else { continue }
                    if fm.fileExists(atPath: to) { fileOld += 1; continue }
                    try? fm.createDirectory(atPath: (to as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
                    do { try fm.copyItem(atPath: from, toPath: to); fileCount += 1 } catch { problems.append("файл \(rel): \(error.localizedDescription)") }
                }
            }
        }
    }
    if fileCount + fileOld == 0 { problems.append("файлы и видео из папки WeChat: ничего не скопировано (нет доступа или другая папка)") }
    log("Скопировано файлов и видео: \(fileCount)")
}

saveBase()
let total = progress.values.reduce(0) { $0 + ($1["messages"] as? Int ?? 0) }, left = pending()
let closed = base.values.filter { $0["closed"] != nil }.compactMap { $0["name"] as? String }
for v in progress.values {
    let n = v["name"] as? String ?? "", gaps = v["gaps"] as? Int ?? 0, empty = v["empty"] as? Int ?? 0
    if gaps > 0 { problems.append("\(n): пропусков \(gaps)") }
    if empty > 0 { problems.append("\(n): не распознано сообщений \(empty), они видны в pages") }
    if v["phone"] as? Bool == true { problems.append("\(n): WeChat пишет, что более старая история осталась в телефоне") }
    if v["cut"] as? Bool == true { problems.append("\(n): надпись «Показать ещё» нажата 5 раз и ничего не открыла, проверь начало чата") }
    if v["one_screen"] as? Bool == true { problems.append("\(n): снят один экран, проверить прокрутку было не на чем") }
}
problems += closed.map { "\($0): не открывается как чат, посмотри вручную" }
if !baseComplete { problems.append("перепись прошла не до конца, при следующем запуске повторю") }
var report = "\(summary())\nСнято чатов: \(exportable().filter { progress[$0] != nil }.count) из \(exportable().count)\nСообщений: \(total)\nФайлов и видео из папки WeChat: \(fileCount + fileOld)\n"
if opt.census { report += "Это только перепись. Для выгрузки запусти без --census.\n" }
else if stopped { report += "Остановлено по лимиту. Запусти ещё раз, продолжу со следующего чата.\n" }
else if left.isEmpty && baseComplete && walked { report += closed.isEmpty ? "Сверка с базой: сняты все чаты.\n" : "Сверка с базой: сняты все чаты, которые открываются. Не открылись: \(closed.joined(separator: ", ")).\n" }
else { report += left.isEmpty ? "Сверка с базой: всё найденное снято, но список чатов пройден не до конца. Запусти ещё раз.\n" : "Сверка с базой: НЕ СНЯТЫ \(left.count): " + left.compactMap { base[$0]?["name"] as? String }.joined(separator: ", ") + "\n" }
let oldest = progress.values.compactMap { $0["first"] as? Double }.min().map { Date(timeIntervalSince1970: $0) }
if let d = oldest {
    let day = DateFormatter(); day.dateFormat = "dd.MM.yyyy"
    report += "Самое старое сообщение на этом Маке: \(day.string(from: d)). Если в телефоне переписка началась раньше, перенеси её с телефона на Мак и запусти ещё раз с ключом --redo.\n"
}
for v in progress.values.sorted(by: { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }) {
    let all = v["texts"] as? Int ?? 0, exact = v["exact"] as? Int ?? 0, cards = v["no_copy"] as? Int ?? 0, shot = all - exact - cards
    report += "- \(v["name"] ?? ""): сообщений \(v["messages"] ?? 0), с \(v["from"] ?? "?") по \(v["to"] ?? "?"), текст скопирован точно \(exact), карточек и файлов \(cards), прочитано со снимка \(shot), пропусков \(v["gaps"] ?? 0)\n"
}
report += problems.isEmpty ? "Проблем нет.\n" : "Проблемы:\n" + problems.map { "- " + $0 }.joined(separator: "\n") + "\n"
// проба: если на первых чатах видно, что снимается плохо, полный запуск только потратит ночь
var failed: [String] = []
if opt.trial {
    // в каналах нет «Копировать», по ним о качестве судить нельзя
    let usual = progress.values.filter { ["личный", "группа"].contains($0["kind"] as? String ?? "") }
    let sum = { (k: String) -> Int in usual.reduce(0) { $0 + ($1[k] as? Int ?? 0) } }
    let plainTexts = sum("texts") - sum("no_copy")
    if progress.isEmpty { failed.append("ни один чат не снялся") }
    if sum("gaps") > 0 { failed.append("в истории есть пропуски: \(sum("gaps"))") }
    if plainTexts >= 5 && sum("exact") * 10 < plainTexts * 8 { failed.append("точно скопировано только \(sum("exact")) текстов из \(plainTexts)") }
    if sum("empty") * 10 > sum("messages") { failed.append("не распознано сообщений: \(sum("empty")) из \(sum("messages"))") }
    if sum("photos") >= 3 && sum("photos_full") * 2 < sum("photos") { failed.append("фото открылись не все: \(sum("photos_full")) из \(sum("photos"))") }
    // непригодные чаты нельзя считать снятыми: после исправления они снимутся заново, старые папки останутся рядом
    if !failed.isEmpty { progress = [:]; writeJSON(progress, progressPath); saveBase() }
    report += failed.isEmpty ? "ПРОБА ПРОШЛА\n" : "ПРОБА НЕ ПРОШЛА: " + failed.joined(separator: "; ") + "\n"
}
try? report.write(toFile: opt.out + "/report.txt", atomically: true, encoding: .utf8)
var usage = rusage(); getrusage(RUSAGE_SELF, &usage)
log("Память в пике: \(usage.ru_maxrss / 1_048_576) МБ")
log("Итог\n" + report + "Папка: \(opt.out)")
try? fm.removeItem(atPath: tmpDir)
if opt.trial && !failed.isEmpty { exit(3) }
if !opt.census && !opt.trial && opt.only == nil && !stopped && !(left.isEmpty && baseComplete && walked) { exit(4) }
if !opt.census && !opt.trial && opt.only == nil && !stopped && !problems.isEmpty { exit(5) }
