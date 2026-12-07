import AppKit

// Строка трея картинкой (1.22.0).
//
// ЗАЧЕМ. Два окна стопкой - «37% 2ч 13м» над «62% 3д» - заголовком кнопки
// трея надёжно не нарисовать: attributedTitle статус-элемента рисуется
// в одну строку, а проверить перенос отсюда нечем - Мака нет. Картинка у
// кнопки - тот же путь, что у кольца: документированный и проверенный на
// живой машине. Цвета в ней такие же динамические, как у кольца:
// обработчик рисования зовётся при отрисовке, и labelColor берётся под
// тему строки меню, а не под ту, что была при сборке картинки.
//
// Тем же путём рисуется предпросмотр в окне настроек - в любом режиме,
// и в одну строку тоже: что видно в окне, то и будет в трее.
enum BarImage {
    enum Icon {
        case none
        case glyph(String)
        case ring(Int)
    }

    // Шрифт двух строк - от высоты строки меню, а не от настройки размера:
    // две строки обязаны влезть в высоту одной. 22 точки дают 9,5 pt -
    // мельче на обычном экране уже не читается, крупнее не влезает.
    static func stackFont(height: CGFloat) -> NSFont {
        let size = max(8, min(11, (height / 2).rounded(.down) - 1.5))
        if !Prefs.fontName.isEmpty, let f = NSFont(name: Prefs.fontName, size: size) {
            return f
        }
        return NSFont.monospacedDigitSystemFont(ofSize: size, weight: .medium)
    }

    // «Крупно - мелко» (1.22.1): процент одного окна сверху крупно, время
    // под ним мельче. Верхняя строка берёт больше высоты.
    static func titleFonts(height: CGFloat) -> [NSFont] {
        let big = max(9, min(14, (height * 0.5).rounded(.down)))
        let small = max(7.5, min(10, (height * 0.38 * 2).rounded(.down) / 2))
        func font(_ size: CGFloat, _ weight: NSFont.Weight) -> NSFont {
            if !Prefs.fontName.isEmpty, let f = NSFont(name: Prefs.fontName, size: size) { return f }
            return NSFont.monospacedDigitSystemFont(ofSize: size, weight: weight)
        }
        return [font(big, .semibold), font(small, .regular)]
    }

    // Значок по центру высоты; рядом одна строка шрифтом трея или две
    // строки мелким шрифтом, каждая в своей половине высоты. titled - две
    // строки «крупно - мелко» вместо двух равных. trailing -
    // значок справа: свой формат может кончаться {icon}, и переносить его
    // молча в начало значит переставить человеку его же строку.
    static func image(lines: [String], color: NSColor, icon: Icon,
                      height: CGFloat, badge: NSColor? = nil,
                      trailing: Bool = false, titled: Bool = false) -> NSImage {
        let stacked = lines.count > 1
        let even = stackFont(height: height)
        let fonts: [NSFont] = !stacked ? [Palette.barFont]
            : (titled ? titleFonts(height: height) : [even, even])
        let texts = lines.prefix(2).enumerated().map { i, s in
            NSAttributedString(string: s, attributes: [.font: fonts[min(i, fonts.count - 1)],
                                                       .foregroundColor: color])
        }
        let textW = ceil(texts.map { $0.size().width }.max() ?? 0)

        var ringImage: NSImage? = nil
        var glyphText: NSAttributedString? = nil
        switch icon {
        case .none:
            break
        case .ring(let pct):
            ringImage = RingBar.image(percent: pct, color: color, font: Palette.barFont,
                                      trailing: trailing, badge: badge)
        case .glyph(let g):
            // Пробел между знаком и текстом - тот же зазор, что даёт шаблон
            // «{icon} ...».
            let gap = texts.isEmpty ? "" : " "
            glyphText = NSAttributedString(string: trailing ? gap + g : g + gap, attributes: [
                .font: Palette.barFont, .foregroundColor: color])
        }
        let iconW = ringImage?.size.width ?? ceil(glyphText?.size().width ?? 0)
        let size = NSSize(width: max(1, iconW + textW), height: height)
        let barFont = Palette.barFont

        let img = NSImage(size: size, flipped: false) { _ in
            // Текст ставится по высоте ПРОПИСНЫХ, а не по высоте строки: в
            // строке трея одни цифры, у них нет выносных вниз, и центровка по
            // строке поднимала бы их над серединой.
            func draw(_ t: NSAttributedString, _ f: NSFont, x: CGFloat, bandY: CGFloat, bandH: CGFloat) {
                let baseline = bandY + (bandH - f.capHeight) / 2
                t.draw(at: NSPoint(x: x, y: (baseline + f.descender).rounded()))
            }
            let iconX: CGFloat = trailing ? textW : 0
            let textX: CGFloat = trailing ? 0 : iconW
            if let r = ringImage {
                let y = ((height - r.size.height) / 2).rounded()
                r.draw(in: NSRect(x: iconX, y: y, width: r.size.width, height: r.size.height))
            } else if let g = glyphText {
                draw(g, barFont, x: iconX, bandY: 0, bandH: height)
            }
            if stacked {
                // Полосы высоты: поровну, а у «крупно - мелко» верхней больше.
                let top = titled ? (height * 0.56).rounded() : height / 2
                let bottom = height - top
                for (i, t) in texts.enumerated() {
                    let f = fonts[min(i, fonts.count - 1)]
                    draw(t, f, x: textX, bandY: i == 0 ? bottom : 0, bandH: i == 0 ? top : bottom)
                }
            } else if let t = texts.first {
                draw(t, fonts[0], x: textX, bandY: 0, bandH: height)
            }
            return true
        }
        // Не шаблон: шаблонную картинку система перекрашивает в цвет текста,
        // и цвет по нагрузке пропал бы вместе с сигналом.
        img.isTemplate = false
        return img
    }

    // Сетка по системам (1.25.0): клетки колонками, знак системы, проценты
    // вправо - разряды друг под другом, время влево. Каждая клетка красится
    // по своей нагрузке: Codex на 90% краснеет сам, даже когда Claude
    // спокоен. prefix - ключ входа или знак сбоя перед всей сеткой.
    static func grid(_ g: BarGrid.Grid, icon: Icon, height: CGFloat,
                     badge: NSColor? = nil, trailing: Bool = false,
                     prefix: String = "", ringColor: NSColor = .labelColor) -> NSImage {
        let rows = g.count
        let font = rows == 1 ? Palette.barFont : stackFont(height: height)
        let logoSmall = max(9, min(14, (font.capHeight * 1.6).rounded()))
        let logoBig = max(12, min(17, (height * 0.7).rounded()))
        // Зазор между маленьким знаком внутри клетки и числом после него.
        let logoGap: CGFloat = 2
        func text(_ s: String, _ c: NSColor) -> NSAttributedString {
            return NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: c])
        }
        func colour(_ c: BarGrid.Cell) -> NSColor {
            if case .letters = c.kind { return .secondaryLabelColor }
            return c.bucket.map { Palette.titleColor(for: $0) } ?? .labelColor
        }
        func width(_ c: BarGrid.Cell) -> CGFloat {
            switch c.kind {
            case .logo: return c.spans ? logoBig : logoSmall
            case .empty: return 0
            default:
                let logoW = c.leadLogo == nil ? 0 : logoSmall + logoGap
                return ceil(text(c.lead + c.text, .labelColor).size().width + logoW)
            }
        }
        let cols = g.map { $0.count }.max() ?? 0
        var colW = [CGFloat](repeating: 0, count: cols)
        for row in g { for (j, c) in row.enumerated() { colW[j] = max(colW[j], width(c)) } }
        let space = ceil(text(" ", .labelColor).size().width)
        let gapCol = max(3, space).rounded()
        let gapLabel = max(2, space * 0.6).rounded()
        let gapGroup = max(7, space * 2.2).rounded()
        // Зазор ПЕРЕД колонкой j: шире между системами, уже после знака.
        var gapBefore = [CGFloat](repeating: 0, count: cols)
        if let first = g.first {
            for j in 1..<max(1, cols) where j < first.count {
                let prev = first[j - 1], cur = first[j]
                if colW[j] == 0 { continue }
                if cur.group != prev.group { gapBefore[j] = gapGroup; continue }
                switch prev.kind {
                case .logo, .letters: gapBefore[j] = gapLabel
                default: gapBefore[j] = colW[j - 1] == 0 ? 0 : gapCol
                }
            }
        }
        let prefixText = text(prefix, .labelColor)
        let prefixW = prefix.isEmpty ? 0 : ceil(prefixText.size().width)
        let gridW = zip(colW, gapBefore).reduce(0) { $0 + $1.0 + $1.1 }
        let textW = prefixW + gridW

        var ringImage: NSImage? = nil
        var glyphText: NSAttributedString? = nil
        switch icon {
        case .none: break
        case .ring(let pct):
            ringImage = RingBar.image(percent: pct, color: ringColor, font: Palette.barFont,
                                      trailing: trailing, badge: badge)
        case .glyph(let gl):
            glyphText = NSAttributedString(string: trailing ? " " + gl : gl + " ", attributes: [
                .font: Palette.barFont, .foregroundColor: ringColor])
        }
        let iconW = ringImage?.size.width ?? ceil(glyphText?.size().width ?? 0)
        let size = NSSize(width: max(1, iconW + textW), height: height)
        let barFont = Palette.barFont

        let img = NSImage(size: size, flipped: false) { _ in
            func draw(_ t: NSAttributedString, _ f: NSFont, x: CGFloat, bandY: CGFloat, bandH: CGFloat) {
                let baseline = bandY + (bandH - f.capHeight) / 2
                t.draw(at: NSPoint(x: x, y: (baseline + f.descender).rounded()))
            }
            let iconX: CGFloat = trailing ? textW : 0
            let textX: CGFloat = trailing ? 0 : iconW
            if let r = ringImage {
                let y = ((height - r.size.height) / 2).rounded()
                r.draw(in: NSRect(x: iconX, y: y, width: r.size.width, height: r.size.height))
            } else if let gt = glyphText {
                draw(gt, barFont, x: iconX, bandY: 0, bandH: height)
            }
            if prefixW > 0 { draw(prefixText, font, x: textX, bandY: 0, bandH: height) }
            let band = height / CGFloat(max(1, rows))
            for (i, row) in g.enumerated() {
                let bandY = height - band * CGFloat(i + 1)
                var x = textX + prefixW
                for (j, c) in row.enumerated() {
                    x += gapBefore[j]
                    switch c.kind {
                    case .logo(let sys):
                        let side = c.spans ? logoBig : logoSmall
                        // Во всю высоту - только из верхней строки, по центру.
                        let y = c.spans ? ((height - side) / 2).rounded()
                                        : (bandY + (band - side) / 2).rounded()
                        if !c.spans || i == 0 {
                            Logo.color(sys).setFill()
                            Logo.path(sys, in: NSRect(x: x + (colW[j] - side) / 2, y: y,
                                                      width: side, height: side)).fill()
                        }
                    case .empty:
                        break
                    default:
                        let leadT = text(c.lead, .secondaryLabelColor)
                        let numT = text(c.text, colour(c))
                        let leadW = c.lead.isEmpty ? 0 : ceil(leadT.size().width)
                        let logoW = c.leadLogo == nil ? 0 : logoSmall + logoGap
                        let w = leadW + logoW + ceil(numT.size().width)
                        var cx = c.leading ? x : x + colW[j] - w
                        if leadW > 0 { draw(leadT, font, x: cx, bandY: bandY, bandH: band); cx += leadW }
                        if let sys = c.leadLogo {
                            Logo.color(sys).setFill()
                            Logo.path(sys, in: NSRect(x: cx, y: (bandY + (band - logoSmall) / 2).rounded(),
                                                      width: logoSmall, height: logoSmall)).fill()
                            cx += logoW
                        }
                        draw(numT, font, x: cx, bandY: bandY, bandH: band)
                    }
                    x += colW[j]
                }
            }
            return true
        }
        img.isTemplate = false
        return img
    }
}

// Знаки систем из LogoPaths: контур 24x24 с осью Y вниз - в прямоугольник
// AppKit с осью вверх. Заливка чёт-нечет, как у SVG этих знаков: иначе
// дыры в узле OpenAI залились бы сплошь.
enum Logo {
    private static let claudeOps = LogoPaths.ops(LogoPaths.claude)
    private static let openaiOps = LogoPaths.ops(LogoPaths.openai)

    // Оранжевый Claude и зелёный ChatGPT - так знак узнаётся с первого
    // взгляда. Светлый и тёмный вариант подобраны под строку меню: на
    // светлой не ниже 3:1 (contrast.py, #ECECEC), на тёмной - ярче.
    // «Знаки цветом» выключены - цветом текста, как прочие значки меню.
    private static func dyn(light: UInt32, dark: UInt32) -> NSColor {
        func c(_ h: UInt32) -> NSColor {
            NSColor(srgbRed: CGFloat(h >> 16 & 0xff) / 255, green: CGFloat(h >> 8 & 0xff) / 255,
                    blue: CGFloat(h & 0xff) / 255, alpha: 1)
        }
        return NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? c(dark) : c(light)
        }
    }
    private static let claudeColor = dyn(light: 0xD36A36, dark: 0xF08A4B)
    private static let codexColor = dyn(light: 0x0F9977, dark: 0x19C37D)

    static func color(_ s: BarGrid.System) -> NSColor {
        guard Prefs.gridLogoColor else { return .labelColor }
        return s == .claude ? claudeColor : codexColor
    }

    static func path(_ s: BarGrid.System, in r: NSRect) -> NSBezierPath {
        let p = NSBezierPath()
        p.windingRule = .evenOdd
        let k = r.width / 24
        func pt(_ x: Double, _ y: Double) -> NSPoint {
            return NSPoint(x: r.minX + CGFloat(x) * k, y: r.maxY - CGFloat(y) * k)
        }
        for (c, a) in (s == .claude ? claudeOps : openaiOps) {
            switch c {
            case "m" where a.count == 2: p.move(to: pt(a[0], a[1]))
            case "l" where a.count == 2: p.line(to: pt(a[0], a[1]))
            case "c" where a.count == 6:
                p.curve(to: pt(a[4], a[5]), controlPoint1: pt(a[0], a[1]), controlPoint2: pt(a[2], a[3]))
            case "z": p.close()
            default: break
            }
        }
        return p
    }
}
