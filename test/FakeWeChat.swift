// Поддельный WeChat для проверки выгрузки: всё рисует сам и ничего не отдаёт через Универсальный доступ,
// как настоящий. Чаты выдуманные. Переменные окружения:
//   FAKE_TRUTH  — куда записать эталон (json)
//   FAKE_CLICKS — журнал опасных нажатий
//   FAKE_BG=0   — игнорировать события, пока приложение не активно
//   FAKE_COPY=0 — просмотрщик не умеет Cmd+C
//   FAKE_DARK=1 — тёмная тема
import AppKit

let env = ProcessInfo.processInfo.environment
let allowBG = env["FAKE_BG"] != "0"
let allowCopy = env["FAKE_COPY"] != "0"
let dark = env["FAKE_DARK"] == "1"

func rgb(_ v: Int) -> NSColor {
    NSColor(srgbRed: CGFloat(v >> 16 & 255) / 255, green: CGFloat(v >> 8 & 255) / 255, blue: CGFloat(v & 255) / 255, alpha: 1)
}
let cNav = rgb(dark ? 0x1b1b1b : 0xdcdcdc), cList = rgb(dark ? 0x242424 : 0xf7f7f7), cSel = rgb(dark ? 0x3a3a3a : 0xd9d9d9)
let cPane = rgb(dark ? 0x111111 : 0xededed), cOther = rgb(dark ? 0x2c2c2c : 0xffffff), cMe = rgb(dark ? 0x3eb575 : 0x95ec69)
let cText = rgb(dark ? 0xe0e0e0 : 0x111111), cGray = rgb(0x8c8c8c), cLine = rgb(dark ? 0x333333 : 0xd5d5d5)

enum Kind: String { case text, image, video, file, link, time, system, redpacket, call, voice, gif, card }

final class Msg {
    let kind: Kind, me: Bool, who: String, text: String, seed: Int
    var quote = "", trans = "", joined = false, when = ""
    var y: CGFloat = 0, h: CGFloat = 0
    init(_ k: Kind, me: Bool = false, who: String = "", text: String = "", seed: Int = 0) {
        kind = k; self.me = me; self.who = who; self.text = text; self.seed = seed
    }
}

final class Chat {
    let name: String, group: Bool
    var channel = false, more = false, dead = false, unread = 0, inner: [Chat] = []
    var msgs: [Msg], loaded: Int, loading = false
    var offset: CGFloat = 0, total: CGFloat = 0
    init(_ n: String, group: Bool, _ m: [Msg]) { name = n; self.group = group; msgs = m; loaded = min(25, m.count) }
}

func rng(_ s: Int) -> () -> Int {
    var x = UInt64(s &* 2654435761 &+ 12345)
    return { x = x &* 6364136223846793005 &+ 1442695040888963407; return Int(x >> 33) }
}

func photo(_ seed: Int, _ size: NSSize) -> NSImage {
    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                               samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    let r = rng(seed)
    NSGradient(starting: rgb(r() & 0xffffff), ending: rgb(r() & 0xffffff))!.draw(in: NSRect(origin: .zero, size: size), angle: 60)
    for _ in 0..<40 {
        rgb(r() & 0xffffff).setFill()
        let w = CGFloat(r() % 100) / 400 * size.width + 8
        NSBezierPath(ovalIn: NSRect(x: CGFloat(r() % 100) / 100 * size.width, y: CGFloat(r() % 100) / 100 * size.height, width: w, height: w)).fill()
    }
    // надпись внутри фото: в текст переписки она попасть не должна
    ("SCREEN TEXT" as NSString).draw(at: NSPoint(x: size.width * 0.15, y: size.height * 0.45), withAttributes: [.font: NSFont.boldSystemFont(ofSize: size.width / 9), .foregroundColor: NSColor.white])
    NSGraphicsContext.restoreGraphicsState()
    let im = NSImage(size: size); im.addRepresentation(rep); return im
}

func makeChats() -> [Chat] {
    let ru = ["Груз вышел со склада", "Когда будет отправка", "Проверьте накладную", "Спасибо, получил 👍", "Нужны размеры коробок"]
    let zh = ["货物已经到仓库了", "请发一下地址", "今天可以发货", "价格是多少", "我们明天联系"]
    let en = ["Container is ready", "Please confirm the invoice", "See https://example.com/track/", "Total weight is", "Ship by sea"]
    var seed = 1
    func build(_ chat: Int, _ n: Int, _ group: Bool, _ other: String) -> [Msg] {
        let people = group ? ["Li Wei", "Anna", "Chen Hao"] : [other]
        var out: [Msg] = []
        let r = rng(chat * 977 + 5)
        for i in 0..<n {
            seed += 1
            if i % 9 == 0 { out.append(Msg(.time, text: String(format: "%02d/%02d %02d:%02d", n > 250 ? 6 + i * 7 / n : 12, n > 250 && i + 9 >= n ? 23 : 1 + (i / 9) % (n > 250 ? 5 : 28), 8 + i % 12, i % 60))) }
            let me = r() % 3 == 0
            let who = me ? "" : people[r() % people.count]
            let tag = String(format: "N%d%03d", chat, i)
            switch (i % 23, r() % 3) {
            case (4, _): out.append(Msg(.image, me: me, who: who, seed: seed))
            case (7, _): out.append(Msg(.text, me: me, who: who, text: "ok"))
            case (8, _): out.append(Msg(.text, me: me, who: who, text: "ok"))
            case (10, _): out.append(Msg(.file, me: me, who: who, text: "invoice_\(tag).pdf"))
            case (12, _): out.append(Msg(.link, me: me, who: who, text: "Article \(tag)"))
            case (14, _): out.append(Msg(.redpacket, me: me, who: who, text: "Red Packet"))
            case (15, _): out.append(Msg(.call, me: me, who: who, text: "Call canceled"))
            case (17, _): out.append(Msg(.video, me: me, who: who, seed: seed))
            case (18, _): out.append(Msg(.voice, me: me, who: who, text: "12\""))
            case (19, _): out.append(Msg(.system, text: "\(tag) recalled a message"))
            case (20, _): out.append(Msg(.text, me: me, who: who, text: "\(tag) " + (0..<9).map { "\(en[$0 % 5]) \(zh[$0 % 5])" }.joined(separator: " ")))
            case (21, _) where i == 44: out.append(Msg(.text, me: me, who: who, text: (0..<45).map { "\(tag) line \($0)" }.joined(separator: "\n")))
            case (_, 0): out.append(Msg(.text, me: me, who: who, text: "\(tag) \(ru[i % 5])"))
            case (_, 1): out.append(Msg(.text, me: me, who: who, text: "\(tag) \(zh[i % 5])"))
            default: out.append(Msg(.text, me: me, who: who, text: "\(tag) \(en[i % 5])"))
            }
        }
        return out
    }
    let small = env["FAKE_SMALL"] == "1"
    var res: [Chat] = []
    if env["FAKE_REAL"] == "1" { return realChats() }
    let defs: [(String, Int, Bool)] = env["FAKE_FOLDER"] == "1" ? [("Ivan Petrov", 12, false), ("Cargo Group", 10, true), ("王小明", 3, false), ("Olga", 6, false)] : env["FAKE_TINY"] == "1" ? [("Cargo Group", 16, true), ("王小明", 3, false)] : env["FAKE_LONG"] == "1" ? [("June Group", 260, true), ("Port Office", 8, false)] : small
        ? [("Ivan Petrov", 46, false), ("Cargo Group", 45, true), ("王小明", 3, false), ("Склад Москва", 30, false), ("Same Name", 5, false), ("Same Name", 7, false)]
        : [("Ivan Petrov", 170, false), ("Cargo Group", 90, true), ("王小明", 3, false), ("Склад Москва", 40, false),
           ("Factory A", 26, false), ("Factory B", 2, false), ("Logistics Team", 40, true), ("Olga", 12, false), ("张经理", 14, false),
           ("Port Office", 8, false), ("Dmitry", 5, false), ("Customs", 30, false), ("Same Name", 6, false), ("Same Name", 7, false),
           ("Last Chat", 9, false)]
    for (i, d) in defs.enumerated() { res.append(Chat(d.0, group: d.2, build(i + 1, d.1, d.2, d.0))) }
    if res.count > 10 { res[4].msgs.append(Msg(.gif, me: false, who: "Factory A", seed: 777)) }
    if env["FAKE_ALL"] == "1" || env["FAKE_FOLDER"] == "1" {
        // каналы без поля ввода, служебный чат и папка со свёрнутыми группами
        func news(_ name: String, _ chat: Int, _ n: Int) -> Chat {
            var m: [Msg] = []
            for i in 0..<n { seed += 1; m.append(Msg(.time, text: String(format: "11/%02d 09:%02d", 1 + i % 28, i % 60))); m.append(Msg(.card, who: name, text: String(format: "N%d%03d Weekly digest", chat, i), seed: seed)) }
            let c = Chat(name, group: false, m); c.channel = true; return c
        }
        res.insert(news("Trade News", 31, 14), at: 3)
        res.insert(news("WeChat Pay", 32, 2), at: min(6, res.count))
        let box = Chat("Minimized Groups", group: false, [])
        box.inner = [Chat("Old Group One", group: true, build(41, 28, true, "")), Chat("Old Group Two", group: true, build(42, 9, true, ""))]
        res.insert(box, at: min(5, res.count))
        res.first { $0.name == "Logistics Team" }?.more = true
        // имя из одних смайликов и надпись «Показать ещё», которая ничего не делает
        res.insert(Chat("🌸🌸", group: false, build(51, 6, false, "🌸🌸")), at: 2)
        res.first { $0.name == "Olga" }?.dead = true
        for (i, c) in res.enumerated() where i % 4 == 1 { c.unread = i }
    }
    return res
}

/// Чаты с тем, что бывает в настоящей переписке: русский и китайский в одной строке, цитаты, переводы, «Yesterday», документы.
func realChats() -> [Chat] {
    let cal = Calendar.current, today = cal.startOfDay(for: Date())
    var seed = 5000
    func time(_ back: Int, _ h: Int, _ m: Int) -> Msg {
        let d = cal.date(bySettingHour: h, minute: m, second: 0, of: cal.date(byAdding: .day, value: -back, to: today)!)!
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"; let hm = f.string(from: d)
        f.dateFormat = "EEEE"; let week = f.string(from: d)
        let k = cal.dateComponents([.month, .day], from: d)
        let x = Msg(.time, text: back == 0 ? hm : back == 1 ? "Yesterday " + hm : back < 7 ? week + " " + hm : String(format: "%02d/%02d ", k.month!, k.day!) + hm)
        f.dateFormat = "yyyy-MM-dd HH:mm"; x.when = f.string(from: d); return x
    }
    func say(_ who: String, _ t: String, quote: String = "", trans: String = "", joined: Bool = false) -> Msg {
        let x = Msg(.text, me: who.isEmpty, who: who, text: t); x.quote = quote; x.trans = trans; x.joined = joined; return x
    }
    let people = ["Юля", "海风", "NORTECH-WANG K.R", "娜塔 Natasha", "远航国际制单18600001234"]
    var out: [Msg] = [Msg(.system, text: "Пользователь Юля пригласил(а) Вас в групповой чат с 海风、光明")]
    let zh = ["这个里面是有电池的吧", "你好，需要尽快确认一下", "目前价格是高点", "这批货什么时候会到广州", "请发一下装箱单"], ru = ["В этом есть батарея, верно?", "Здравствуйте, нужно срочно подтвердить", "Сейчас цена выше обычной", "Когда этот груз придёт в Гуанчжоу?", "Пришлите упаковочный лист"]
    for i in 0..<60 {
        seed += 1
        if i % 5 == 0 { out.append(time(i < 40 ? 33 - i / 2 : (60 - i) / 5 - 1 + (i < 50 ? 1 : 0), 1 + (i * 7) % 22, (i * 13) % 60)) }
        let tag = String(format: "N7%03d", i), who = i % 4 == 3 ? "" : people[(i * 3 + i / 7) % people.count]
        switch i % 12 {
        case 0: out.append(say(who, "\(tag) \(zh[i % 5])", trans: ru[i % 5]))
        case 1: out.append(say(who, "\(tag) Да, подтверждаю", quote: "海风：\(zh[i % 5])"))
        case 2: out.append(say(who, "\(tag) \(zh[i % 5])\nSUN-10K-SG02LP1-EU-AM3", trans: ru[i % 5] + "\nSUN-10K-SG02LP1-EU-AM3", joined: true))
        case 3: let x = Msg(.file, me: who.isEmpty, who: who, text: "Packing \(tag).xlsx"); x.quote = ""; out.append(x)
        case 4: out.append(say(who, "\(tag) Добрый день) Отправка FCS-005136, 11 000 шт, адрес 广州市白云区 склад 9"))
        case 5: out.append(say(who, "\(tag) 可以发", quote: "Юля: Когда вылет этих двух клиентов? Нужны вес и размер коробок, адрес склада и номер накладной"))
        case 6: out.append(Msg(.image, me: who.isEmpty, who: who, seed: seed))
        case 7: out.append(Msg(.system, text: "Пользователь \"海风\" отменил отправку сообщения"))
        case 8: out.append(say(who, "\(tag) 1. Какая цена?\n2. 是原装的吗\n3. How long does production take?"))
        case 9: out.append(say(who, "好的", trans: "Хорошо"))
        case 10: out.append(say(who, "\(tag) Yes, the amount is correct. The goods are ready and currently being packed; they can be shipped at any time.", quote: "Юля: 437000-30%=305 900", trans: "Да, сумма верная. Товар готов и упаковывается, отправить можно в любой момент."))
        default: out.append(say(who, "\(tag) https://example.com/j/8301837?pwd=Xa8hBZcm&n=\(i)"))
        }
    }
    let a = Chat("Юля、海风、光明", group: true, out)
    let b = Chat("Fei", group: false, [Msg(.system, text: "Приветствия показаны выше"), say("Fei", "N8001 Я принимаю ваш запрос о добавлении в друзья. Давайте пообщаемся!"), time(12, 16, 54), say("", "N8002 Здравствуйте) Нужны цены"), say("Fei", "N8003 电池现在没有现货了", trans: "Батарей сейчас нет в наличии"), time(1, 2, 34), say("", "N8004 收到，谢谢"), say("Fei", "N8005 好的", quote: "Me: 收到，谢谢")])
    let c = Chat("张小军", group: false, [time(3, 9, 5), say("张小军", "N9001 请问100台的单价是多少？"), say("", "N9002 Уточню и напишу")])
    return [a, b, c]
}

let font = NSFont.systemFont(ofSize: 14), small = NSFont.systemFont(ofSize: 11)
func attrs(_ f: NSFont, _ c: NSColor) -> [NSAttributedString.Key: Any] { [.font: f, .foregroundColor: c] }

final class Viewer: NSWindow {
    var image: NSImage!
    override var canBecomeKey: Bool { true }
    override func keyDown(with e: NSEvent) {
        if e.keyCode == 53 { close() }
        else if e.charactersIgnoringModifiers == "c" && e.modifierFlags.contains(.command) { copyIt() }
    }
    override func performKeyEquivalent(with e: NSEvent) -> Bool {
        if e.charactersIgnoringModifiers == "c" { copyIt(); return true }
        return false
    }
    func copyIt() {
        guard allowCopy else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.writeObjects([image])
    }
}

final class Popup: NSWindow {
    override var canBecomeKey: Bool { true }
    override func keyDown(with e: NSEvent) { if e.keyCode == 53 { close() } }
}
final class PopupView: NSView {
    var items: [String] = []; weak var main: Main?
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override func draw(_ d: NSRect) {
        NSColor.white.setFill(); bounds.fill()
        for (i, t) in items.enumerated() { (t as NSString).draw(at: NSPoint(x: 16, y: CGFloat(i) * 36 + 10), withAttributes: [.font: NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor.black]) }
    }
    override func mouseDown(with e: NSEvent) {
        let i = Int(convert(e.locationInWindow, from: nil).y / 36)
        window?.close()
        if i < items.count { if items[i] == "复制" || items[i] == "复制链接" { main?.doCopy() } else { main?.doBad() } }
    }
}

var resized = false
final class Main: NSView {
    var chats = makeChats(), cur: Chat
    var listOffset: CGFloat = 0, tick = 0, viewer: Viewer?
    let nav: CGFloat = 60, listW: CGFloat = 240, headH: CGFloat = 56, inputH: CGFloat = 130, rowH: CGFloat = 64, listTop: CGFloat = 56
    var cache: [Int: NSImage] = [:]
    var folder: Chat?
    var shown: [Chat] { folder?.inner ?? chats }
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for e: NSEvent?) -> Bool { true }
    override init(frame: NSRect) {
        cur = chats.first { $0.name == env["FAKE_OPEN"] } ?? chats[0]
        super.init(frame: frame)
        layoutChat(cur); cur.offset = 0
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in self.tick += 1; self.needsDisplay = true }
        Timer.scheduledTimer(withTimeInterval: 45, repeats: false) { _ in
            let c = self.chats.remove(at: self.chats.count - 1); self.chats.insert(c, at: 0); self.needsDisplay = true
        }
        Timer.scheduledTimer(withTimeInterval: 100, repeats: false) { _ in self.chats.first { $0.name == "Olga" }?.unread = 3; self.needsDisplay = true }
    }
    required init?(coder: NSCoder) { fatalError() }

    var pane: NSRect { NSRect(x: nav + listW, y: headH, width: bounds.width - nav - listW, height: bounds.height - headH - (cur.channel ? 0 : inputH)) }

    func bubble(_ m: Msg) -> NSSize {
        switch m.kind {
        case .image: return m.seed % 2 == 0 ? NSSize(width: 180, height: 120) : NSSize(width: 110, height: 170)
        case .video: return NSSize(width: 120, height: 180)
        case .gif: return NSSize(width: 120, height: 120)
        case .file: return NSSize(width: 230, height: 70)
        case .link: return NSSize(width: 230, height: 90)
        case .redpacket: return NSSize(width: 220, height: 80)
        case .card: return NSSize(width: 380, height: 160)
        default:
            let r = (m.text as NSString).boundingRect(with: NSSize(width: 330, height: 9999), options: .usesLineFragmentOrigin, attributes: attrs(font, cText))
            var z = NSSize(width: ceil(r.width) + 24, height: max(38, ceil(r.height) + 20))
            if m.joined { let t = area(m.trans, font, 330); z.width = max(z.width, t.width + 24, 170); z.height += t.height + 34 }
            return z
        }
    }
    func area(_ t: String, _ f: NSFont, _ w: CGFloat) -> NSSize {
        let r = (t as NSString).boundingRect(with: NSSize(width: w, height: 9999), options: .usesLineFragmentOrigin, attributes: attrs(f, cText))
        return NSSize(width: ceil(r.width), height: ceil(r.height))
    }
    /// Пузыри под сообщением: перевод и цитата.
    func below(_ m: Msg) -> [(rect: NSRect, trans: Bool)] {
        let b = bubbleRect(m)
        var y = b.maxY + 6, out: [(rect: NSRect, trans: Bool)] = []
        if !m.trans.isEmpty && !m.joined {
            let t = area(m.trans, font, 330), w = max(t.width + 24, 170)
            out.append((NSRect(x: m.me ? b.maxX - w : b.minX, y: y, width: w, height: t.height + 40), true)); y += t.height + 46
        }
        if !m.quote.isEmpty {
            let t = area(m.quote, small, 280)
            out.append((NSRect(x: m.me ? b.maxX - t.width - 20 : b.minX, y: y, width: t.width + 20, height: t.height + 14), false))
        }
        return out
    }

    func layoutChat(_ c: Chat) {
        var y: CGFloat = (c.more && c.loaded < c.msgs.count) || c.dead ? 48 : 14
        for m in c.msgs.suffix(c.loaded) {
            m.y = y
            if m.kind == .time || m.kind == .system { m.h = 34 } else { m.h = bubble(m).height + (c.group && !m.me ? 18 : 0) + 16 }
            if !m.trans.isEmpty && !m.joined { m.h += area(m.trans, font, 330).height + 46 }
            if !m.quote.isEmpty { m.h += area(m.quote, small, 280).height + 20 }
            y += m.h
        }
        c.total = y
    }

    // offset — расстояние от низа
    var maxOff: CGFloat { max(0, cur.total - pane.height) }
    func scrollMsgs(_ d: CGFloat) {
        cur.offset = min(max(0, cur.offset + d), maxOff)
        if cur.offset >= maxOff - 2 && cur.loaded < cur.msgs.count && !cur.loading && !cur.more { load() }
    }
    func load() {
        do {
            let c = cur; c.loading = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                c.loaded = min(c.msgs.count, c.loaded + 20); c.loading = false; self.layoutChat(c); self.needsDisplay = true
            }
        }
    }

    override func scrollWheel(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil), d = e.scrollingDeltaY
        if pane.contains(p) { scrollMsgs(d) }
        else if p.x > nav && p.x < nav + listW {
            let mx = max(0, CGFloat(shown.count) * rowH - (bounds.height - listTop))
            listOffset = min(max(0, listOffset - d), mx)
        }
        needsDisplay = true
    }

    func bubbleRect(_ m: Msg) -> NSRect {
        let s = bubble(m), top = pane.maxY - (cur.total - m.y) + cur.offset + (cur.total < pane.height ? -(pane.height - cur.total) : 0)
        let ny: CGFloat = cur.group && !m.me ? 18 : 0
        if m.kind == .card { return NSRect(x: pane.midX - s.width / 2, y: top, width: s.width, height: s.height) }
        let x = m.me ? pane.maxX - 16 - 36 - 10 - s.width : pane.minX + 16 + 36 + 10
        return NSRect(x: x, y: top + ny, width: s.width, height: s.height)
    }

    override func mouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        if p.x > nav && p.x < nav + listW && p.y > listTop {
            let i = Int((p.y - listTop + listOffset) / rowH)
            if i < shown.count {
                let c = shown[i]
                c.unread = 0
                if !c.inner.isEmpty {
                    folder = c; listOffset = 0
                    print("folder"); fflush(stdout)
                    if env["FAKE_RESIZE"] == "folder" && !resized { resized = true; DispatchQueue.main.asyncAfter(deadline: .now() + 6) { win.setContentSize(NSSize(width: 1040, height: 700)); print("resized") } }
                } else { cur = c; layoutChat(cur); cur.offset = 0 }
            }
        } else if folder != nil && p.x > nav && p.x < nav + 48 && p.y < listTop {
            folder = nil; listOffset = 0
        } else if let r = moreRect, r.contains(p) {
            if !cur.dead { load() }
        } else if pane.contains(p) {
            for m in cur.msgs.suffix(cur.loaded) where m.kind != .time && m.kind != .system && bubbleRect(m).contains(p) {
                switch m.kind {
                case .image, .video, .gif: openViewer(m)
                case .redpacket, .call, .link, .file, .voice, .card: danger(m.kind.rawValue)
                default: break
                }
            }
        } else { danger("outside \(p)") }
        needsDisplay = true
    }

    var moreRect: NSRect? {
        guard (cur.more && cur.loaded < cur.msgs.count) || cur.dead, let m = cur.msgs.suffix(cur.loaded).first else { return nil }
        return NSRect(x: pane.midX - 70, y: bubbleRect(m).minY - (cur.group && !m.me ? 18 : 0) - 32, width: 140, height: 22)
    }
    // меню сообщения: системное или своё окошко (FAKE_MENU=custom), как бывает у разных версий
    var target: Msg?, part: String?
    @objc func doCopy() {
        guard let m = target, env["FAKE_NOCOPY"] != "1" else { return }
        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(part ?? (m.kind == .text ? m.text : link(m)), forType: .string)
    }
    func link(_ m: Msg) -> String { "https://example.com/a/" + (m.text.split(separator: " ").first { $0.hasPrefix("N") } ?? "x") }
    @objc func doBad() { danger("menu delete/forward") }
    override func rightMouseDown(with e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard pane.contains(p), let m = cur.msgs.suffix(cur.loaded).first(where: { x in x.kind != .time && x.kind != .system && (bubbleRect(x).contains(p) || below(x).contains { $0.rect.contains(p) }) }) else { return }
        target = m; part = below(m).first { $0.rect.contains(p) }.map { $0.trans ? m.trans : m.quote }
        let copyable = m.kind == .text, linked = m.kind == .link || m.kind == .card
        if env["FAKE_MENU"] == "custom" {
            let w = Popup(contentRect: NSRect(x: NSEvent.mouseLocation.x, y: 300, width: 120, height: 120), styleMask: [.borderless], backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false; w.level = .popUpMenu
            let at = window!.convertPoint(toScreen: e.locationInWindow); w.setFrameOrigin(NSPoint(x: at.x, y: max(20, at.y - 120)))
            let v = PopupView(frame: NSRect(x: 0, y: 0, width: 120, height: 120)); v.items = (copyable ? ["复制"] : linked ? ["复制链接"] : ["收藏"]) + ["转发", "删除"]; v.main = self
            w.contentView = v; w.makeKeyAndOrderFront(nil); return
        }
        let menu = NSMenu()
        if copyable { menu.addItem(withTitle: "Copy", action: #selector(doCopy), keyEquivalent: "").target = self }
        if linked { menu.addItem(withTitle: "Copy Link", action: #selector(doCopy), keyEquivalent: "").target = self }
        for t in ["Forward...", "Quote", "Delete"] { menu.addItem(withTitle: t, action: #selector(doBad), keyEquivalent: "").target = self }
        menu.popUp(positioning: nil, at: p, in: self)
    }

    func danger(_ s: String) {
        guard let f = env["FAKE_CLICKS"] else { return }
        let h = FileHandle(forWritingAtPath: f) ?? { FileManager.default.createFile(atPath: f, contents: nil); return FileHandle(forWritingAtPath: f)! }()
        h.seekToEndOfFile(); h.write((s + "\n").data(using: .utf8)!); h.closeFile()
    }

    func openViewer(_ m: Msg) {
        let im = photo(m.seed, NSSize(width: 800, height: 600))
        let v = Viewer(contentRect: NSRect(x: 300, y: 200, width: 640, height: 480), styleMask: [.titled, .closable], backing: .buffered, defer: false)
        v.isReleasedWhenClosed = false; v.image = im; v.title = "Photo"
        let iv = NSImageView(frame: NSRect(x: 0, y: 0, width: 640, height: 480)); iv.image = im; iv.imageScaling = .scaleProportionallyUpOrDown
        v.contentView = iv; viewer = v; v.makeKeyAndOrderFront(nil)
    }

    func pic(_ seed: Int, _ s: NSSize) -> NSImage {
        if let i = cache[seed] { return i }
        let i = photo(seed, s); cache[seed] = i; return i
    }

    func avatar(_ name: String, _ r: NSRect) {
        let h = abs(name.unicodeScalars.reduce(7) { ($0 &* 31 &+ Int($1.value)) & 0xffffff })
        rgb(0x303030 | (h & 0xcfcfcf)).setFill(); NSBezierPath(roundedRect: r, xRadius: 4, yRadius: 4).fill()
        (String(name.prefix(1)) as NSString).draw(at: NSPoint(x: r.minX + 9, y: r.minY + 6), withAttributes: attrs(.boldSystemFont(ofSize: 18), .white))
    }

    override func draw(_ dirty: NSRect) {
        cPane.setFill(); bounds.fill()
        // переписка
        NSGraphicsContext.saveGraphicsState(); pane.clip()
        for m in cur.msgs.suffix(cur.loaded) {
            let b = bubbleRect(m)
            if b.maxY < pane.minY - 60 || b.minY > pane.maxY + 60 { continue }
            if m.kind == .time || m.kind == .system {
                let s = (m.text as NSString).size(withAttributes: attrs(small, cGray)), g: CGFloat = cur.group ? 18 : 0
                (m.text as NSString).draw(at: NSPoint(x: pane.midX - s.width / 2, y: b.minY - g + 6), withAttributes: attrs(small, cGray)); continue
            }
            if m.kind == .card {
                cOther.setFill(); NSBezierPath(roundedRect: b, xRadius: 6, yRadius: 6).fill()
                (m.text as NSString).draw(at: NSPoint(x: b.minX + 14, y: b.minY + 12), withAttributes: attrs(font, cText))
                pic(m.seed, NSSize(width: 700, height: 200)).draw(in: NSRect(x: b.minX + 14, y: b.minY + 44, width: b.width - 28, height: 100), from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
                continue
            }
            let ny: CGFloat = cur.group && !m.me ? 18 : 0
            avatar(m.me ? "Me" : m.who, NSRect(x: m.me ? pane.maxX - 52 : pane.minX + 16, y: b.minY - ny, width: 36, height: 36))
            if ny > 0 { (m.who as NSString).draw(at: NSPoint(x: b.minX, y: b.minY - 18), withAttributes: attrs(small, cGray)) }
            switch m.kind {
            case .image, .video:
                pic(m.seed, NSSize(width: b.width * 2, height: b.height * 2)).draw(in: b, from: .zero, operation: .copy, fraction: 1, respectFlipped: true, hints: nil)
                if m.kind == .video { NSColor.white.setFill(); NSBezierPath(ovalIn: NSRect(x: b.midX - 18, y: b.midY - 18, width: 36, height: 36)).fill() }
            case .gif: pic(m.seed + tick % 4, b.size).draw(in: b)
            default:
                (m.kind == .redpacket ? rgb(0xfa9d3b) : m.me && m.kind != .file && m.kind != .link ? cMe : cOther).setFill()
                NSBezierPath(roundedRect: b, xRadius: 5, yRadius: 5).fill()
                let dk = m.me && m.kind != .file && m.kind != .link ? rgb(0x111111) : m.kind == .redpacket ? NSColor.white : cText
                (m.text as NSString).draw(with: NSRect(x: b.minX + 12, y: b.minY + 10, width: b.width - 24, height: b.height), options: .usesLineFragmentOrigin, attributes: attrs(font, dk))
                if m.joined {
                    let t = area(m.trans, font, 330), own = area(m.text, font, 330)
                    cLine.setFill(); NSRect(x: b.minX + 12, y: b.minY + own.height + 16, width: b.width - 24, height: 1).fill()
                    (m.trans as NSString).draw(with: NSRect(x: b.minX + 12, y: b.minY + own.height + 24, width: b.width - 24, height: t.height + 4), options: .usesLineFragmentOrigin, attributes: attrs(font, dk))
                    ("Translated by WeChat" as NSString).draw(at: NSPoint(x: b.minX + 14, y: b.maxY - 20), withAttributes: attrs(small, cGray))
                }
                for q in below(m) {
                    (q.trans ? (m.me ? cMe : cOther) : rgb(dark ? 0x222222 : 0xe1e1e1)).setFill(); NSBezierPath(roundedRect: q.rect, xRadius: 4, yRadius: 4).fill()
                    ((q.trans ? m.trans : m.quote) as NSString).draw(with: NSRect(x: q.rect.minX + (q.trans ? 12 : 10), y: q.rect.minY + (q.trans ? 9 : 7), width: q.rect.width - 18, height: q.rect.height), options: .usesLineFragmentOrigin, attributes: attrs(q.trans ? font : small, q.trans ? dk : cGray))
                    if q.trans { ("Translated by WeChat" as NSString).draw(at: NSPoint(x: q.rect.minX + 14, y: q.rect.maxY - 21), withAttributes: attrs(small, cGray)) }
                }
                if m.kind == .file && env["FAKE_REAL"] == "1" { ("13.6K  微信电脑版" as NSString).draw(at: NSPoint(x: b.minX + 12, y: b.minY + 46), withAttributes: attrs(small, cGray)) }
                if m.kind == .file { rgb(0xe15241).setFill(); NSRect(x: b.maxX - 44, y: b.minY + 14, width: 32, height: 40).fill() }
                if m.kind == .link { ("example.com description" as NSString).draw(at: NSPoint(x: b.minX + 12, y: b.minY + 60), withAttributes: attrs(small, cGray)) }
            }
        }
        if let r = moreRect { ("View more messages" as NSString).draw(at: NSPoint(x: r.minX + 12, y: r.minY + 4), withAttributes: attrs(small, rgb(0x576b95))) }
        if cur.offset > 200 {
            cOther.setFill(); let r = NSRect(x: pane.maxX - 130, y: pane.maxY - 44, width: 110, height: 30)
            NSBezierPath(roundedRect: r, xRadius: 15, yRadius: 15).fill()
            ("5 new" as NSString).draw(at: NSPoint(x: r.minX + 34, y: r.minY + 8), withAttributes: attrs(small, rgb(0x07c160)))
        }
        NSGraphicsContext.restoreGraphicsState()
        // шапка и ввод
        cPane.setFill(); NSRect(x: pane.minX, y: 0, width: pane.width, height: headH).fill()
        ((cur.group ? "\(cur.name) (12)" : cur.name) as NSString).draw(at: NSPoint(x: pane.minX + 20, y: 20), withAttributes: attrs(.systemFont(ofSize: 15), cText))
        cLine.setFill(); NSRect(x: pane.minX, y: headH - 1, width: pane.width, height: 1).fill()
        if !cur.channel {
            NSRect(x: pane.minX, y: pane.maxY, width: pane.width, height: 1).fill()
            for k in 0..<5 { cGray.setStroke(); NSBezierPath(ovalIn: NSRect(x: pane.minX + 20 + CGFloat(k) * 34, y: pane.maxY + 12, width: 18, height: 18)).stroke() }
        }
        if tick % 2 == 0 && !cur.channel { cText.setFill(); NSRect(x: pane.minX + 22, y: pane.maxY + 50, width: 1, height: 18).fill() }
        // список
        cList.setFill(); NSRect(x: nav, y: 0, width: listW, height: bounds.height).fill()
        NSGraphicsContext.saveGraphicsState(); NSRect(x: nav, y: listTop, width: listW, height: bounds.height).clip()
        for (i, c) in shown.enumerated() {
            let y = listTop + CGFloat(i) * rowH - listOffset
            if y > bounds.height || y < -rowH { continue }
            if c === cur { cSel.setFill(); NSRect(x: nav, y: y, width: listW, height: rowH).fill() }
            avatar(c.name, NSRect(x: nav + 12, y: y + 12, width: 40, height: 40))
            if c.unread > 0 {
                rgb(0xfa5151).setFill(); NSBezierPath(ovalIn: NSRect(x: nav + 43, y: y + 5, width: 17, height: 17)).fill()
                ("\(c.unread)" as NSString).draw(at: NSPoint(x: nav + 48, y: y + 7), withAttributes: attrs(small, .white))
            }
            (c.name as NSString).draw(at: NSPoint(x: nav + 62, y: y + 13), withAttributes: attrs(font, cText))
            (("last text \(i)") as NSString).draw(at: NSPoint(x: nav + 62, y: y + 36), withAttributes: attrs(small, cGray))
            ("12:3\(i % 10)" as NSString).draw(at: NSPoint(x: nav + listW - 42, y: y + 14), withAttributes: attrs(small, cGray))
        }
        NSGraphicsContext.restoreGraphicsState()
        if let f = folder { ("‹  " + f.name as NSString).draw(at: NSPoint(x: nav + 14, y: 20), withAttributes: attrs(font, cText)) } else {
        (dark ? rgb(0x333333) : rgb(0xe6e6e6)).setFill(); NSBezierPath(roundedRect: NSRect(x: nav + 12, y: 18, width: listW - 60, height: 26), xRadius: 5, yRadius: 5).fill()
        ("Search" as NSString).draw(at: NSPoint(x: nav + 30, y: 24), withAttributes: attrs(small, cGray))
        }
        cLine.setFill(); NSRect(x: nav + listW - 1, y: 0, width: 1, height: bounds.height).fill()
        cNav.setFill(); NSRect(x: 0, y: 0, width: nav, height: bounds.height).fill()
        avatar("Me", NSRect(x: 12, y: 40, width: 36, height: 36))
    }
}

final class App: NSApplication {
    override func sendEvent(_ e: NSEvent) {
        if env["FAKE_TRACE"] == "1" && [.scrollWheel, .leftMouseDown, .leftMouseUp, .keyDown].contains(e.type) {
            print("got", e.type.rawValue, "win", e.windowNumber, e.window?.title ?? "-", "loc", e.locationInWindow, "active", isActive); fflush(stdout)
        }
        if !allowBG && !isActive && [.scrollWheel, .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .keyDown].contains(e.type) { return }
        super.sendEvent(e)
    }
}

let app = App.shared
app.setActivationPolicy(.regular)
let win = NSWindow(contentRect: NSRect(x: 100, y: 60, width: 960, height: 760), styleMask: [.titled, .closable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
win.titlebarAppearsTransparent = true; win.titleVisibility = .hidden; win.title = "WeChat"
let mainView = Main(frame: NSRect(x: 0, y: 0, width: 960, height: 760))
mainView.setAccessibilityElement(false); mainView.autoresizingMask = [.width, .height]
win.contentView = mainView
win.makeKeyAndOrderFront(nil)
if let t = env["FAKE_TRUTH"] {
    let j = (mainView.chats.filter { $0.inner.isEmpty } + mainView.chats.flatMap { $0.inner }).map { c -> [String: Any] in
        ["name": c.name, "group": c.group, "channel": c.channel, "dead": c.dead, "messages": c.msgs.map { ["kind": $0.kind.rawValue, "me": $0.me, "who": $0.who, "text": $0.text, "quote": $0.quote, "trans": $0.trans, "when": $0.when] }]
    }
    try! JSONSerialization.data(withJSONObject: j, options: [.prettyPrinted]).write(to: URL(fileURLWithPath: t))
}
if let t = Double(env["FAKE_RESIZE"] ?? "") { DispatchQueue.main.asyncAfter(deadline: .now() + t) { win.setContentSize(NSSize(width: 1040, height: 700)); print("resized") } }
app.run()
