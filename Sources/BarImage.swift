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

    // Сетка по системам (1.25.0): подпись системы приглушённо, проценты
    // колонками вправо - разряды стоят друг под другом. Каждая клетка
    // красится по своей нагрузке: Codex на 90% краснеет сам, даже когда
    // Claude спокоен. prefix - ключ входа или знак сбоя перед первой строкой.
    static func grid(rows: [BarGrid.Row], icon: Icon, height: CGFloat,
                     badge: NSColor? = nil, trailing: Bool = false,
                     prefix: String = "", ringColor: NSColor = .labelColor) -> NSImage {
        let font = stackFont(height: height)
        func text(_ s: String, _ c: NSColor) -> NSAttributedString {
            return NSAttributedString(string: s, attributes: [.font: font, .foregroundColor: c])
        }
        let labels = rows.enumerated().map { i, r in
            text((i == 0 ? prefix : "") + r.label, .secondaryLabelColor)
        }
        let cols = rows.map { $0.cells.count }.max() ?? 0
        let cells: [[NSAttributedString]] = rows.map { r in
            r.cells.map { c in text(c.text, c.bucket.map { Palette.titleColor(for: $0) } ?? .labelColor) }
        }
        let labelW = ceil(labels.map { $0.size().width }.max() ?? 0)
        var colW: [CGFloat] = []
        for j in 0..<cols {
            colW.append(ceil(cells.compactMap { j < $0.count ? $0[j].size().width : nil }.max() ?? 0))
        }
        // Зазор подписи - полпробела, между колонками - пробел с лишним:
        // окно и неделя должны читаться двумя числами, а не одним.
        let space = ceil(text(" ", .labelColor).size().width)
        let gapLabel = max(2, space * 0.6).rounded()
        let gapCol = max(4, space * 1.4).rounded()
        let textW = labelW + colW.reduce(0) { $0 + gapCol + $1 } - gapCol + gapLabel

        var ringImage: NSImage? = nil
        var glyphText: NSAttributedString? = nil
        switch icon {
        case .none: break
        case .ring(let pct):
            ringImage = RingBar.image(percent: pct, color: ringColor, font: Palette.barFont,
                                      trailing: trailing, badge: badge)
        case .glyph(let g):
            glyphText = NSAttributedString(string: trailing ? " " + g : g + " ", attributes: [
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
            } else if let g = glyphText {
                draw(g, barFont, x: iconX, bandY: 0, bandH: height)
            }
            let band = height / CGFloat(max(1, rows.count))
            for (i, _) in rows.enumerated() {
                // Первая строка - верхняя полоса.
                let bandY = height - band * CGFloat(i + 1)
                draw(labels[i], font, x: textX, bandY: bandY, bandH: band)
                var x = textX + labelW + gapLabel
                for (j, c) in cells[i].enumerated() {
                    // Вправо внутри колонки: разряды друг под другом.
                    draw(c, font, x: x + colW[j] - ceil(c.size().width), bandY: bandY, bandH: band)
                    x += colW[j] + gapCol
                }
            }
            return true
        }
        img.isTemplate = false
        return img
    }
}
