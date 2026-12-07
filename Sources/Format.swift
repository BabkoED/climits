import Foundation

// Форматирование: сколько осталось, шкала, подстановка макросов.

// Уровень тревоги: 0 спокойно, 1 внимание, 2 тревога.
// Здесь, а не в Palette: этим пользуется и терминальный режим, где AppKit нет.
// Severity от сервера главнее наших порогов - пороги мы выдумали, а severity
// считает тот, кто считает и сам лимит.
func styleLevel(percent: Int, severity: String) -> Int {
    switch severity.lowercased() {
    case "critical": return 2
    case "warning":  return 1
    default: break
    }
    if percent >= Prefs.alertAt { return 2 }
    if percent >= Prefs.warnAt { return 1 }
    return 0
}

enum Fmt {
    // Мегабайты человеку: «340 МБ», «7,1 ГБ».
    //
    // Порог в гигабайт, а не в тысячу: «1712 МБ» читается не порядком
    // величины, а цифрами, и вопрос «это много?» остаётся без ответа.
    // Запятая в русской локали - дробный разделитель, и «7.1» там
    // выглядит чужим числом.
    static func gb(_ mb: Int) -> String {
        if mb < 1024 { return "\(mb) " + L("МБ", "MB") }
        let s = String(format: "%.1f", Double(mb) / 1024)
        return L(s.replacingOccurrences(of: ".", with: ","), s) + L(" ГБ", " GB")
    }

    // «2ч 14м», «1д 4ч», «~1м». Секунды не показываем никогда: на экране,
    // который обновляется раз в пять минут, они всё равно врут.
    //
    // Последняя минута - «~1м», а не «вот-вот»: тильда говорит ровно то же
    // самое, но числом, а по числу можно решать, успеваешь ты дописать
    // запрос или нет.
    //
    // Дробь ОТБРАСЫВАЕТСЯ, а не округляется: это остаток, и завышать его
    // нельзя. «1м» при 119 секундах - правда с запасом в свою пользу,
    // «2м» - обещание минуты, которой нет.
    static func left(_ date: Date?, now: Date = Date()) -> String {
        guard let d = date else { return "\u{2014}" }
        let secs = Int(d.timeIntervalSince(now))
        // Сброс уже прошёл - времени не осталось, и это ноль, а не «около
        // минуты». Бывает на несвежих цифрах: после ошибки запроса трей
        // держал «23% ~1м» сутками (ревью 09.10.2026).
        if secs <= 0 { return L("0м", "0m") }
        if secs < 60 { return L("~1м", "~1m") }
        let days = secs / 86400
        let hours = (secs % 86400) / 3600
        let mins = (secs % 3600) / 60
        if days > 0 { return "\(days)\(L("д", "d")) \(hours)\(L("ч", "h"))" }
        if hours > 0 { return String(format: "%d%@ %02d%@", hours, L("ч", "h"), mins, L("м", "m")) }
        return "\(mins)\(L("м", "m"))"
    }

    // Сколько прошло: «3м», «1ч 20м», «2д 4ч». Зеркало left, и намеренно
    // не через него: там дробь отбрасывается в свою пользу, потому что это
    // ОСТАТОК и завышать его нельзя. Здесь наоборот - это возраст, и
    // занижать его нельзя: сессия, которая ждёт «59с», должна называться
    // минутой, а не нулём. Одна функция на оба случая округляла бы одну
    // из двух сторон неверно.
    static func ago(_ date: Date) -> String {
        let secs = max(0, Int(-date.timeIntervalSinceNow))
        if secs < 60 { return L("<1м", "<1m") }
        let days = secs / 86400
        let hours = (secs % 86400) / 3600
        let mins = (secs % 3600) / 60
        if days > 0 { return "\(days)\(L("д", "d")) \(hours)\(L("ч", "h"))" }
        if hours > 0 { return String(format: "%d%@ %02d%@", hours, L("ч", "h"), mins, L("м", "m")) }
        return "\(mins)\(L("м", "m"))"
    }

    // Голый отсчёт до сброса: «2ч 14м», «~1м». Слова «через» здесь нет
    // намеренно - строка стоит рядом со шкалой лимита, и что это остаток,
    // видно из места. Слово занимало знак, который нужнее цифрам.
    // Там, где места много и контекста нет - в уведомлении, - «через»
    // приписывается на месте.
    static func untilReset(_ date: Date?) -> String {
        guard let d = date else { return "\u{2014}" }
        return left(d)
    }

    // «пн 03:00» - когда именно. Полезно для недельных окон: «через 4д 2ч»
    // само по себе не говорит, попадёт сброс на рабочий день или на выходной.
    static func clock(_ date: Date?) -> String {
        guard let d = date else { return "" }
        let cal = Calendar.current
        let wd = cal.component(.weekday, from: d)
        return weekdayShort(wd) + " " + hhmm(d)
    }

    // Формат времени берём у системы, а не зашиваем «HH:mm»: у половины мира
    // часы двенадцатичасовые, и жёсткий формат там читается как ошибка.
    static func hhmm(_ date: Date) -> String {
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.setLocalizedDateFormatFromTemplate("j:mm")
        return f.string(from: date)
    }

    // Момент в будущем: «15:56» сегодня, «вс 15:56» в ближайшую неделю,
    // «12.10 15:56» дальше.
    //
    // ЗАЧЕМ. «Упрёшься в 15:56» у недельного лимита бывает через двое-трое
    // суток, а одни часы читаются как сегодня. Прогон 09.10.2026: пятница
    // 22:48, карточка «упрёшься в 15:56» - а на деле воскресенье.
    static func moment(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let t = hhmm(date)
        if calendar.isDate(date, inSameDayAs: now) { return t }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now),
                                           to: calendar.startOfDay(for: date)).day ?? 0
        if days > 0 && days < 7 {
            return weekdayShort(calendar.component(.weekday, from: date)) + " " + t
        }
        let f = DateFormatter()
        f.locale = .autoupdatingCurrent
        f.timeZone = calendar.timeZone
        f.setLocalizedDateFormatFromTemplate("ddMM")
        return f.string(from: date) + " " + t
    }

    // 1_234_567 -> «1,2м», 1_739_000_000 -> «1,7млрд». В меню важно оценить
    // порядок, а не пересчитать до штуки.
    //
    // Ступень «млрд» обязательна: без неё недельный расход у активного
    // аккаунта - обычно за миллиард токенов - показывался бы четырёхзначным
    // «1617,3м». Это не ошибка в счёте, но читается как она: сама идея
    // «компактной записи» перестаёт работать ровно там, где нужнее всего.
    //
    // Разделитель дробной части берётся по языку: «1.2м» в русской строке
    // читается как опечатка, а не как число.
    static func compact(_ n: Int) -> String {
        if n >= 1_000_000_000 {
            let s = String(format: "%.1f", Double(n) / 1_000_000_000)
            return L(s.replacingOccurrences(of: ".", with: ","), s) + L("млрд", "B")
        }
        if n >= 1_000_000 {
            let s = String(format: "%.1f", Double(n) / 1_000_000)
            return L(s.replacingOccurrences(of: ".", with: ","), s) + L("м", "M")
        }
        if n >= 1_000 { return "\(n / 1000)" + L("к", "K") }
        return "\(n)"
    }

    // Столбики за последние дни: «▁▃█▂▁▄▇».
    //
    // Зачем: «≈$12 за окно» не отвечает на вопрос, который человек задаёт
    // на самом деле, - это много или как обычно. Без базы для сравнения
    // любая цифра читается как тревожная.
    //
    // Высота считается от МАКСИМУМА недели, а не от какого-то абсолюта:
    // абсолюта здесь нет и быть не может, лимит в токенах никто не публикует.
    // График отвечает только на «как относительно своих же дней».
    //
    // Ноль рисуется точкой, а не самым низким столбиком: «ничего» и
    // «немного» - разные ответы, а нижний блок Unicode выглядит как
    // «немного».
    static func spark(_ values: [Int]) -> String {
        let glyphs = ["\u{2581}", "\u{2582}", "\u{2583}", "\u{2584}",
                      "\u{2585}", "\u{2586}", "\u{2587}", "\u{2588}"]
        guard let top = values.max(), top > 0 else {
            return String(repeating: "\u{00B7}", count: values.count)
        }
        return values.map { v -> String in
            guard v > 0 else { return "\u{00B7}" }
            // Округляем вверх: день с одним запросом должен быть виден
            // хоть чем-то, иначе график врёт про пустой день.
            let idx = Int(ceil(Double(v) / Double(top) * Double(glyphs.count))) - 1
            return glyphs[max(0, min(glyphs.count - 1, idx))]
        }.joined()
    }

    // Подписи дней под столбиками: «пн вт ср чт пт сб вс».
    static func dayLetters(_ dates: [Date], calendar: Calendar = .current) -> String {
        return dates.map { d -> String in
            let wd = calendar.component(.weekday, from: d)
            return String(weekdayShort(wd).prefix(1))
        }.joined()
    }

    static func bar(_ pct: Int, width: Int? = nil) -> String {
        let w = width ?? Prefs.barWidth
        let p = max(0, min(100, pct))
        // Округляем, а не отбрасываем: при 14 клетках 6% отбрасыванием дают
        // пустую шкалу, и «немного» выглядит как «ничего».
        let filled = Int((Double(p) / 100.0 * Double(w)).rounded())
        return String(repeating: Prefs.barFilled, count: max(0, min(w, filled)))
             + String(repeating: Prefs.barEmpty, count: max(0, w - filled))
    }

    // Заливка нарисованной полоски - в точках, а не в клетках шрифта.
    //
    // Живёт здесь, рядом со шкалой из знаков, и без AppKit: это единственная
    // арифметика капсулы, и единственное в ней место, где можно ошибиться
    // молча. Рисование проверить нечем, а это - проверяется тестом.
    //
    // Ноль - это ровно ноль, пустая капсула: «ничего» и «немного» должны
    // выглядеть по-разному, иначе полоска врёт в самую спокойную сторону.
    // А любой ненулевой процент занимает не меньше minVisible (толщины
    // полоски): 1% от 50 точек - это полточки, то есть невидимо, и
    // начавшееся окно выглядело бы как нетронутое.
    static func fillWidth(pct: Int, total: Double, minVisible: Double) -> Double {
        let p = max(0, min(100, pct))
        if p == 0 { return 0 }
        let want = total * Double(p) / 100.0
        return max(min(minVisible, total), min(total, want))
    }

    // Кружок отражает САМЫЙ нагруженный лимит, даже если в тексте показан
    // не он: так видно, что стоит заглянуть в меню, а строка остаётся короткой.
    static func icon(for pct: Int) -> String {
        let parts = Prefs.iconSet.split(separator: ",").map(String.init)
        let glyphs = parts.count >= 3 ? parts : ["\u{25D4}", "\u{25D1}", "\u{25D5}"]
        if pct >= Prefs.alertAt { return glyphs[2] }
        if pct >= Prefs.warnAt { return glyphs[1] }
        return glyphs[0]
    }

    // Ширина строки в ЗНАКАХ, с учётом того, что в меню стоит моноширинный
    // шрифт. Swift считает символы, а не байты, поэтому кириллица здесь
    // колонки не разъезжает - в отличие от printf в шелле.
    static func pad(_ s: String, _ width: Int) -> String {
        let n = s.count
        return n >= width ? s : s + String(repeating: " ", count: width - n)
    }

    static func padLeft(_ s: String, _ width: Int) -> String {
        let n = s.count
        return n >= width ? s : String(repeating: " ", count: width - n) + s
    }

    // Обрезка имени лимита до разумной длины.
    //
    // Зачем. Колонка имени в меню считается по САМОМУ ДЛИННОМУ из пришедших
    // имён, и верхней границы у неё не было. А имя приходит снаружи: либо
    // из ключа API (`seven_day_<модель>`), либо готовым заголовком. Как
    // назовут следующую модель, решаем не мы — и длинное имя молча растянуло
    // бы меню на пол-экрана. Считано 06.09.2026: имя в 12 знаков даёт 383 pt
    // вместо 340, в 24 знака — около 470 pt при разумных 250–320.
    //
    // Обрезаем по знакам, а не по байтам: в «Неделя» шесть знаков, а не
    // двенадцать. Многоточие одним символом, чтобы не съедать три клетки.
    static func clip(_ s: String, _ max: Int) -> String {
        guard max > 1, s.count > max else { return s }
        return String(s.prefix(max - 1)) + "\u{2026}"
    }
}

// Числа вёрстки кольца - здесь, а не в рисовалке.
//
// Приём взят у codenotch (`NSLayout` + `NotchLayoutTests`), и он стоит того
// по нашей же причине: Мака под рукой нет, собрать и посмотреть нельзя.
// Пока размеры сидят внутри AppKit-файла, они не проверяются здесь ничем -
// AppKit на Linux не типизируется вовсе. Вынесенные в чистый файл, они
// становятся утверждениями, которые ловит run-tests.sh.
//
// Рисовалка (RingBar) отсюда только читает и сама ничего не считает.
enum Layout {
    // Диаметр кольца - от высоты заглавной буквы, а не в точках: человек,
    // поднявший шрифт трея, ждёт, что кольцо вырастет вместе с цифрами.
    // Коэффициент больше единицы намеренно: круг той же высоты, что буква,
    // выглядит мельче её - у буквы есть вертикальные штрихи во всю высоту,
    // у круга во всю высоту только одна точка.
    // Замер по снимку из CI: при 1.22 и шрифте 13 кольцо выходило 11 точек -
    // мельче, чем весят цифры рядом, и дуга в нём не читалась вовсе.
    // Строка меню даёт 22 точки, и занимать их стоит.
    static let ringDiameterOfCapHeight: Double = 1.6

    // Толщина обода - доля диаметра. Тоньше 1.5 точки на не-Retina
    // экране кольцо пропадает, поэтому есть и нижняя граница в точках.
    // 0.22 давало обод в треть диаметра: не кольцо, а бублик с зазубриной.
    // Тонкий обод читается как шкала, толстый - как заливка.
    static let ringStrokeOfDiameter: Double = 0.16
    static let ringStrokeMin: Double = 1.5

    // Просвет между кольцом и первой цифрой.
    static let ringGap: Double = 3

    // Наименьшая заметная дуга, в градусах. Без неё 1% - это волосок в
    // пару пикселей: он читается как грязь на экране, а не как «уже начал».
    // Тот же приём, что у полоски (Fmt.fillWidth с minVisible).
    static let ringMinSweep: Double = 14

    // Сколько дуги занимает процент. 0 - пусто, 100 - полный круг.
    static func ringSweep(pct: Int) -> Double {
        return Fmt.fillWidth(pct: pct, total: 360, minVisible: ringMinSweep)
    }

    // Выше строки меню кольцо не растёт. Потолок константой, а не запросом
    // к NSStatusBar.system.thickness: этот вызов отсюда не проверить ничем,
    // а строка меню - 22 точки на всех макбуках, включая Retina. Ошибиться
    // тут можно только в одну сторону, и она безопасная - кольцо чуть
    // меньше строки вместо кольца, срезанного её краем. Без потолка шрифт
    // трея, поднятый до 28, давал диаметр 24 - больше строки.
    static let ringMaxDiameter: Double = 18

    static func ringDiameter(capHeight: Double) -> Double {
        let want = (capHeight * ringDiameterOfCapHeight).rounded()
        return max(8, min(ringMaxDiameter, want))
    }

    static func ringStroke(diameter: Double) -> Double {
        return max(ringStrokeMin, (diameter * ringStrokeOfDiameter * 2).rounded() / 2)
    }
}

// Сборка строки для трея из шаблона.
//
// Пустые макросы (модель, которой нет в тарифе; деньги при выключенном
// перерасходе) схлопываются вместе с соседним разделителем - иначе в строке
// оставались бы висящие « · » на пустом месте.
enum BarTitle {
    static let macros: [(String, String)] = [
        ("{icon}",       L("кружок загрузки", "load dot")),
        ("{5h}",         L("процент текущего окна", "current window percent")),
        ("{5h.left}",    L("сколько до сброса окна", "time left in window")),
        ("{5h.reset}",   L("когда сброс: пн 03:00", "reset clock: Mon 03:00")),
        ("{7d}",         L("недельный кап, процент", "weekly cap percent")),
        ("{7d.left}",    L("сколько до конца недели", "time left this week")),
        ("{7d.reset}",   L("когда сброс недели: чт 03:00", "week reset clock: Thu 03:00")),
        ("{opus}",       L("Opus за неделю", "Opus this week")),
        ("{sonnet}",     L("Sonnet за неделю", "Sonnet this week")),
        ("{fable}",      L("Fable за неделю", "Fable this week")),
        ("{haiku}",      L("Haiku за неделю", "Haiku this week")),
        ("{models}",     L("все модели подряд: O, S, F", "all models in a row: O, S, F")),
        ("{tokens}",     L("токены за окно", "tokens this window")),
        ("{worst}",      L("самый нагруженный лимит", "the busiest limit")),
        ("{worst.left}", L("до сброса у него", "time left on it")),
        ("{worst.reset}",L("когда он сбросится: пн 03:00", "when it resets: Mon 03:00")),
        ("{active}",     L("лимит, который упрётся первым", "the limit that hits first")),
        ("{active.left}",L("до сброса у него", "time left on it")),
        ("{active.reset}",L("когда он сбросится: пн 03:00", "when it resets: Mon 03:00")),
        ("{extra}",      L("потрачено сверх лимита", "extra usage spent")),
        ("{extra.pct}",  L("сверх лимита, процент", "extra usage percent")),
        ("{money}",      L("во сколько обошлось окно", "what this window cost")),
        ("{sessions}",   L("кто работает и кто ждёт меня", "who is working and who waits")),
        ("{cx}",         L("Codex: окно, «Cx 52%»", "Codex: window, «Cx 52%»")),
        ("{cx.left}",    L("Codex: до сброса окна", "Codex: time left in window")),
        ("{cx7d}",       L("Codex: неделя, «Cx 54%»", "Codex: week, «Cx 54%»")),
        ("{cx7d.left}",  L("Codex: до конца недели", "Codex: time left this week")),
        ("{br}",         L("перенос: дальше - вторая строка", "line break: the rest goes below")),
        ("{sub}",        L("перенос мельче: сверху крупно, дальше мелко", "small break: big on top, the rest small below")),
    ]

    // Перенос «крупно - мелко»: первая строка крупным шрифтом, вторая мелким
    // (1.22.1, одно окно: процент над временем). Режется как {br}, а рисует
    // разницу трей.
    static let subBreak = "{sub}"

    // Лимиты Codex для макросов {cx} (1.24.0). Ставит трей перед отрисовкой:
    // у Codex свой ответ, и тащить его доводом через все вызовы lines()
    // значило бы менять каждый из них ради одного провайдера. nil - Codex
    // выключен или цифр нет, и куски схлопываются вместе с разделителем.
    static var codex: Usage? = nil
    static func isTitled(_ template: String) -> Bool { return template.contains(subBreak) }

    // Перенос строки в шаблоне. Макросом, а не «\n»: поле шаблона в окне
    // настроек однострочное, и перевод строки в нём не набрать.
    static let lineBreak = "{br}"

    // Строки трея: одна или две. Шаблон режется по {br}, каждая часть
    // собирается и чистится сама по себе - иначе висящий « · » в конце
    // первой строки чистка не увидела бы: для неё это середина текста.
    // Пустая часть выпадает, и тогда строка снова одна.
    static func lines(_ template: String, usage: Usage,
                      money: MoneyView? = nil, tokens: TokensView? = nil,
                      sessions: SessionSummary? = nil,
                      iconGlyph: String? = nil,
                      stale: Bool? = nil) -> [String] {
        var parts = template.replacingOccurrences(of: subBreak, with: lineBreak)
            .components(separatedBy: lineBreak)
        // Строк в трее не больше двух: третья не влезла бы по высоте. Всё
        // после второго переноса дописывается ко второй строке - иначе оно
        // пропало бы молча, а с ним и «~» несвежести (ревью 10.10.2026).
        if parts.count > 2 {
            parts = [parts[0], parts[1...].joined(separator: " \u{00B7} ")]
        }
        // Неделя Codex уже стоит в шаблоне - {cx} её не повторяет.
        let cxWeekShown = template.contains("{cx7d")
        var out = parts.map {
            renderOne($0, usage: usage, money: money, tokens: tokens,
                      sessions: sessions, iconGlyph: iconGlyph, cxWeekShown: cxWeekShown)
        }.filter { !$0.isEmpty }
        if out.isEmpty { out = ["\(usage.worst?.short ?? "") \(usage.worst?.pct ?? 0)%"] }
        // Честный признак несвежих цифр. stale задаёт трей: после ошибки
        // запроса цифры остаются прежними, а сами они про это не знают -
        // до 1.21.0 трей показывал их как живые (ревью 09.10.2026).
        // Один знак на всю строку, в самом конце.
        if stale ?? usage.isStale { out[out.count - 1] += "~" }
        return out
    }

    // iconGlyph - чем нарисовать {icon}. Пусто означает «не знаком»: в
    // режиме кольца кружок рисуется картинкой рядом со строкой, а из самой
    // строки макрос должен исчезнуть вместе со своим разделителем. Отдавать
    // сюда картинку нельзя - здесь строка, и её же показывает предпросмотр
    // настроек и `--doctor`.
    //
    // Строки соединяются переводом строки: одна строка - как раньше, две -
    // «37% 2ч 13м\n62% 3д». Рисовать их стопкой - дело трея.
    static func render(_ template: String, usage: Usage,
                       money: MoneyView? = nil, tokens: TokensView? = nil,
                       sessions: SessionSummary? = nil,
                       iconGlyph: String? = nil,
                       stale: Bool? = nil) -> String {
        return lines(template, usage: usage, money: money, tokens: tokens,
                     sessions: sessions, iconGlyph: iconGlyph, stale: stale)
            .joined(separator: "\n")
    }

    // Одна строка шаблона, без переносов. Пусто - если все её макросы
    // оказались пустыми.
    private static func renderOne(_ template: String, usage: Usage,
                                  money: MoneyView?, tokens: TokensView?,
                                  sessions: SessionSummary?,
                                  iconGlyph: String?, cxWeekShown: Bool = false) -> String {
        var s = template

        func put(_ macro: String, _ value: String) {
            guard s.contains(macro) else { return }
            s = s.replacingOccurrences(of: macro, with: value)
        }
        func pctText(_ b: Bucket?) -> String {
            guard let b = b else { return "" }
            return "\(b.pct)%"
        }

        let session = usage.session
        let weekly = usage.bucket("seven_day")

        put("{icon}", iconGlyph ?? Fmt.icon(for: usage.worst?.pct ?? 0))
        // Сессии в строке трея выключены по умолчанию: место там занято
        // процентом и отсчётом, они отвечают на «работать или подождать».
        // Кому нужнее «не стоит ли агент» - галочка в настройках.
        put("{sessions}", sessions.map { $0.text } ?? "")
        put("{5h}", pctText(session))
        put("{5h.left}", session?.resetsAt != nil ? Fmt.left(session?.resetsAt) : "")
        put("{5h.reset}", Fmt.clock(session?.resetsAt))
        put("{7d}", pctText(weekly))
        put("{7d.left}", weekly?.resetsAt != nil ? Fmt.left(weekly?.resetsAt) : "")
        put("{7d.reset}", Fmt.clock(weekly?.resetsAt))

        for name in ["opus", "sonnet", "haiku", "fable"] {
            let key = name == "fable" ? UsageParser.fableKey : "seven_day_" + name
            let b = usage.bucket(key) ?? usage.bucket("seven_day_" + name)
            put("{" + name + "}", pctText(b))
        }

        // В строке меню модель - одна буква: «O 81% · S 12%». Полное имя
        // съедает половину ширины трея, а различить их хватает буквы.
        let models = usage.modelBuckets
            .map { "\($0.tiny) \($0.pct)%" }
            .joined(separator: " \u{00B7} ")
        put("{models}", models)

        // Время до сброса у «того, который упрётся первым» - отдельным
        // макросом, а не частью {active}.
        //
        // Иначе строка «7д 62% 2д 23ч» получается только у того, кому
        // подошёл именно такой порядок и такой разделитель, а всем
        // остальным - никак. Разделять их - работа шаблона, наше дело
        // дать оба куска.
        //
        // Само по себе это заметно на недельном лимите: «7д 62%» не
        // отвечает, шесть часов до сброса или три дня, а решение
        // «работать дальше или подождать» держится ровно на этом.
        if let w = usage.worst {
            put("{worst}", "\(w.short) \(w.pct)%")
            put("{worst.left}", w.resetsAt != nil ? Fmt.left(w.resetsAt) : "")
            put("{worst.reset}", Fmt.clock(w.resetsAt))
        } else {
            put("{worst}", "")
            put("{worst.left}", "")
            put("{worst.reset}", "")
        }
        if let a = usage.active {
            put("{active}", "\(a.short) \(a.pct)%")
            put("{active.left}", a.resetsAt != nil ? Fmt.left(a.resetsAt) : "")
            put("{active.reset}", Fmt.clock(a.resetsAt))
        } else {
            put("{active}", "")
            put("{active.left}", "")
            put("{active.reset}", "")
        }

        // Знак «≈» ставится здесь, а не в MoneyView: в строке меню он несёт
        // смысл - счёт идёт по нашему прайсу и только по видимым машинам,
        // а в отчёте рядом уже есть подпись словами.
        put("{money}", money.map { $0.spent > 0 ? $0.spentMarked : "" } ?? "")
        put("{tokens}", tokens.map { $0.isEmpty ? "" : $0.text } ?? "")

        // Codex: окно, сброс которого уже прошёл, - ноль. Снимок держится
        // до следующего обхода машин, а «Cx 97%» после сброса пугало бы зря.
        func cxPct(_ b: Bucket?, now: Date = Date()) -> String {
            guard let b = b else { return "" }
            let reset = b.resetsAt.map { $0 <= now } ?? false
            return "Cx \(reset ? 0 : b.pct)%"
        }
        func cxLeft(_ b: Bucket?) -> String {
            guard let r = b?.resetsAt, r > Date() else { return "" }
            return Fmt.left(r)
        }
        let cxWin = codex?.bucket("codex_primary")
        let cxWeek = codex?.bucket("codex_secondary")
        // Только неделя (тариф без пятичасового окна, 07.12.2026): в строке
        // из одного {cx} Codex иначе пропал бы из трея целиком. Неделя
        // встаёт на его место с меткой «7д» - как {7d} у Claude рядом.
        let cxOnlyWeek = cxWin == nil && cxWeek != nil && !cxWeekShown
        put("{cx.left}", cxLeft(cxOnlyWeek ? cxWeek : cxWin))
        put("{cx7d.left}", cxLeft(cxWeek))
        put("{cx7d}", cxPct(cxWeek))
        put("{cx}", cxOnlyWeek ? cxPct(cxWeek).replacingOccurrences(of: "Cx ", with: "Cx \(cxWeek!.short) ")
                               : cxPct(cxWin))

        let e = usage.extra
        put("{extra}", (e.enabled && e.usedMinor != nil) ? e.usedText : "")
        put("{extra.pct}", e.percent != nil ? "\(e.percent!)%" : "")

        // Неизвестные макросы убираем, чтобы в трее не висело «{foo}».
        //
        // \w, а не [a-zA-Z0-9_]: в ICU это буквы любого алфавита. С латинским
        // диапазоном опечатка кириллицей - «{процент}» - оставалась в строке
        // меню как есть, и человек видел фигурные скобки вместо цифры.
        if let re = try? NSRegularExpression(pattern: "\\{[\\w.]+\\}") {
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s),
                                            withTemplate: "")
        }

        // Запасная строка и «~» - в lines(): они про всю строку трея, а не
        // про одну из двух.
        return tidy(s)
    }

    // Схлопываем разделители, оставшиеся от пустых макросов: « ·  · », « · »
    // в начале и в конце, двойные пробелы.
    //
    // Не private: тем же самым чистится шаблон, из которого галочка убрала
    // свой макрос. Две разные чистки разошлись бы - в строке меню пусто
    // схлопывалось бы, а в поле настроек оставалось висеть « · ».
    static func tidy(_ input: String) -> String {
        var s = input
        let rules: [(String, String)] = [
            ("[ \t]+", " "),
            ("(\u{00B7}[ ]*){2,}", "\u{00B7} "),
            ("^[ \u{00B7}]+", ""),
            ("[ \u{00B7}]+$", ""),
            (" +\u{00B7} +", " \u{00B7} "),
        ]
        for (pattern, repl) in rules {
            guard let re = try? NSRegularExpression(pattern: pattern) else { continue }
            s = re.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s),
                                            withTemplate: repl)
        }
        return s.trimmingCharacters(in: .whitespaces)
    }
}

// Строка меню по системам (1.25.0) - конструктор. Слово Антона 07.12.2026:
// «чтобы я видел кратко лимиты пятичасовые и недельные по каждой системе»,
// затем «не cx/cl, а логотипы», «позволь настраивать отображаемое все»,
// «важно видеть время до сброса пятичасового лимита». Шаблоном это не
// собрать: колонки должны стоять ровно, а чистка шаблона склеивает любые
// пробелы в один. Поэтому здесь - сетка клеток, а рисует её BarImage.grid.
enum BarGrid {
    enum System: String, CaseIterable {
        case claude, codex
        var letters: String { return self == .claude ? "Cl" : "Cx" }
        var name: String { return self == .claude ? "Claude" : "Codex" }
    }
    // Строки - система на строку; блоки - системы рядом, окно над неделей;
    // в строку - всё подряд одной строкой обычного размера.
    enum Layout: String, CaseIterable { case rows, blocks, line }
    enum Label: String, CaseIterable { case logo, letters, none }
    // «left» - сколько осталось до сброса («2ч 13м»), «clock» - когда
    // сброс по часам («15:40», у недели - с днём: «пт 15:40»).
    enum Field: String, CaseIterable {
        case winPct = "wp", winLeft = "wl", winClock = "wc", weekPct = "kp", weekLeft = "kl", weekClock = "kc"
        static let window: [Field] = [.winPct, .winLeft, .winClock]
        static let week: [Field] = [.weekPct, .weekLeft, .weekClock]
    }

    struct Spec: Equatable {
        var layout: Layout = .rows
        var label: Label = .logo
        var fields: [Field] = [.winPct, .winLeft, .weekPct]
        var order: [System] = [.claude, .codex]
    }

    enum Kind: Equatable { case text(String), logo(System), letters(String), empty }
    struct Cell {
        var kind: Kind
        // По чему красить: ноль после сброса и время - по своему окну.
        var bucket: Bucket? = nil
        // Номер системы: между системами зазор шире, чем внутри.
        var group: Int = 0
        // Знак во всю высоту двух строк (раскладка «блоки»).
        var spans = false
        // Время - к левому краю колонки, проценты - к правому: разряды
        // процентов встают друг под другом.
        var leading = false
        // Приглушённый кусок перед числом - «/ » в нижней строке, где
        // неделя Codex стоит через слэш после недели Claude (1.25.3).
        var lead = ""
        // Маленький знак системы между lead и числом: «/ ֎69%» (1.25.3).
        var leadLogo: System? = nil
        var text: String {
            switch kind {
            case .text(let s), .letters(let s): return s
            default: return ""
            }
        }
    }
    typealias Grid = [[Cell]]

    private struct Vals {
        let system: System
        let win: Bucket?
        let week: Bucket?
        let stale: Bool
        // Окна нет вовсе, а не «не пришло» (тариф Codex с одной неделей,
        // 07.12.2026): клетки окна пустые, без «–», и неделя стоит в своей
        // колонке - под неделей Claude.
        var noWin = false
    }

    // nil - показывать нечего. Codex без цифр выпадает, Claude остаётся.
    // codexStale - у Codex своя несвежесть: машина давно молчит или запрос
    // не прошёл. Без неё «34%» висел бы как живой, когда моно молчит.
    static func grid(_ spec: Spec, claude: Usage, codex: Usage?, stale: Bool,
                     codexStale: Bool = false, now: Date = Date()) -> Grid? {
        var vals: [Vals] = []
        for sys in spec.order {
            switch sys {
            case .claude:
                vals.append(Vals(system: .claude, win: claude.session,
                                 week: claude.bucket("seven_day"), stale: stale))
            case .codex:
                let w = codex?.bucket("codex_primary"), k = codex?.bucket("codex_secondary")
                guard w != nil || k != nil else { break }
                if w == nil, spec.fields.contains(where: { Field.week.contains($0) }) {
                    vals.append(Vals(system: .codex, win: nil, week: k, stale: codexStale, noWin: true))
                } else {
                    // Колонок недели в строке нет - одна неделя Codex встаёт
                    // в колонки окна, иначе его строка была бы пустой.
                    vals.append(Vals(system: .codex, win: w ?? k, week: k, stale: codexStale))
                }
            }
        }
        guard !vals.isEmpty else { return nil }
        let fields = spec.fields.isEmpty ? [Field.winPct] : spec.fields

        func pct(_ b: Bucket?) -> (String, Bucket?) {
            guard let b = b else { return ("\u{2013}", nil) }
            // Сброс уже прошёл, а снимок прежний - это ноль, а не «97%».
            if let r = b.resetsAt, r <= now { return ("0%", nil) }
            return ("\(b.pct)%", b)
        }
        func left(_ b: Bucket?) -> String {
            guard let r = b?.resetsAt, r > now else { return "" }
            return Fmt.left(r, now: now)
        }
        func clock(_ b: Bucket?, day: Bool) -> String {
            guard let r = b?.resetsAt, r > now else { return "" }
            return day ? Fmt.clock(r) : Fmt.hhmm(r)
        }
        func cell(_ f: Field, _ v: Vals, _ g: Int) -> Cell {
            if v.noWin, Field.window.contains(f) { return Cell(kind: .text(""), group: g, leading: f != .winPct) }
            switch f {
            case .winPct: let p = pct(v.win); return Cell(kind: .text(p.0), bucket: p.1, group: g)
            case .weekPct: let p = pct(v.week); return Cell(kind: .text(p.0), bucket: p.1, group: g)
            case .winLeft: return Cell(kind: .text(left(v.win)), bucket: nil, group: g, leading: true)
            case .weekLeft: return Cell(kind: .text(left(v.week)), bucket: nil, group: g, leading: true)
            case .winClock: return Cell(kind: .text(clock(v.win, day: false)), bucket: nil, group: g, leading: true)
            case .weekClock: return Cell(kind: .text(clock(v.week, day: true)), bucket: nil, group: g, leading: true)
            }
        }
        func label(_ v: Vals, _ g: Int, spans: Bool = false) -> Cell? {
            switch spec.label {
            case .logo: return Cell(kind: .logo(v.system), group: g, spans: spans)
            case .letters: return Cell(kind: .letters(v.system.letters), group: g, spans: spans)
            case .none: return nil
            }
        }
        // Несвежие цифры - «~» у последнего непустого куска своей системы.
        func markStale(_ cells: inout [Cell], _ v: Vals) {
            guard v.stale, let i = cells.lastIndex(where: { if case .text(let t) = $0.kind { return !t.isEmpty }; return false })
            else { return }
            cells[i].kind = .text(cells[i].text + "~")
        }

        switch spec.layout {
        case .rows:
            // Codex без пятичасового окна (1.25.3). Антон 07.12.2026: «нижняя
            // строка будет занимать место... наверху наш пятичасовой лимит,
            // внизу недельный и через слэш просто цифры кодекса». Сверху -
            // окна тех, у кого они есть; снизу - недели через «/», у Codex
            // без знака. Знак Claude - во всю высоту, слева.
            if vals.count > 1, vals.contains(where: { $0.noWin }) {
                let winF = fields.filter { Field.window.contains($0) }
                let weekF = fields.filter { Field.week.contains($0) }
                var top: [Cell] = [], bottom: [Cell] = []
                let first = vals.first { !$0.noWin } ?? vals[0]
                if let l = label(first, 0, spans: spec.label == .logo) {
                    top.append(l)
                    bottom.append(spec.label == .logo ? Cell(kind: .empty) : Cell(kind: .text("")))
                }
                // «~» - один на систему, у последнего её куска: у недели, а
                // если недель в строке нет - у окна.
                for v in vals where !v.noWin {
                    var part = winF.map { cell($0, v, 0) }
                    if weekF.isEmpty { markStale(&part, v) }
                    top += part
                }
                for (i, v) in vals.enumerated() {
                    var part = weekF.map { cell($0, v, 0) }
                    if i > 0, !part.isEmpty {
                        part[0].leading = true
                        // Знаки включены - разделяет знак второй системы, слэш
                        // лишний (Антон 07.12.2026: «значками ведь разделение
                        // и так понятно»). Буквами или без подписи - «/».
                        if spec.label == .logo { part[0].lead = " "; part[0].leadLogo = v.system }
                        else { part[0].lead = "/ " }
                    }
                    markStale(&part, v)
                    bottom += part
                }
                return [top, bottom]
            }
            return vals.enumerated().map { g, v in
                var row = (label(v, 0).map { [$0] } ?? []) + fields.map { cell($0, v, 0) }
                markStale(&row, v)
                return row
            }
        case .line:
            var row: [Cell] = []
            for (g, v) in vals.enumerated() {
                // В строку пустые клетки окна дали бы дыру посреди строки.
                var part = (label(v, g).map { [$0] } ?? [])
                    + fields.filter { !(v.noWin && Field.window.contains($0)) }.map { cell($0, v, g) }
                markStale(&part, v)
                row += part
            }
            return [row]
        case .blocks:
            // Окно сверху, неделя снизу; процент и время окна - одной клеткой.
            let winF = fields.filter { Field.window.contains($0) }
            let weekF = fields.filter { Field.week.contains($0) }
            var top: [Cell] = [], bottom: [Cell] = []
            for (g, v) in vals.enumerated() {
                func joined(_ fs: [Field], _ b: Bucket?) -> Cell {
                    let t = fs.map { cell($0, v, g).text }.filter { !$0.isEmpty }.joined(separator: " ")
                    return Cell(kind: .text(t), bucket: fs.contains(.winPct) || fs.contains(.weekPct) ? pct(b).1 : nil,
                                group: g)
                }
                var t = joined(winF.isEmpty ? weekF : winF, winF.isEmpty ? v.week : v.win)
                var k = winF.isEmpty ? Cell(kind: .text(""), group: g) : joined(weekF, v.week)
                if v.stale {
                    if !k.text.isEmpty { k.kind = .text(k.text + "~") } else { t.kind = .text(t.text + "~") }
                }
                if let l = label(v, g, spans: true) {
                    top.append(l)
                    bottom.append(Cell(kind: .empty, group: g))
                }
                top.append(t)
                bottom.append(k)
            }
            let anyBottom = bottom.contains { !$0.text.isEmpty }
            return anyBottom ? [top, bottom] : [top.map { var c = $0; c.spans = false; return c }]
        }
    }

    // Для читалки экрана и подсказки при наведении.
    static func spoken(_ spec: Spec, claude: Usage, codex: Usage?, now: Date = Date()) -> String {
        var parts: [String] = []
        for sys in spec.order {
            let w: Bucket?, k: Bucket?
            if sys == .claude { w = claude.session; k = claude.bucket("seven_day") }
            else {
                w = codex?.bucket("codex_primary"); k = codex?.bucket("codex_secondary")
                if w == nil && k == nil { continue }
            }
            var s = "\(sys.name): "
            // Окна нет (Codex с одной неделей) - про окно молчим, а не «0%».
            if w != nil || k == nil {
                s += L("окно \(w?.pct ?? 0)%", "window \(w?.pct ?? 0)%")
                if let r = w?.resetsAt, r > now {
                    s += L(", сброс через ", ", resets in ") + Fmt.left(r, now: now)
                    if spec.fields.contains(.winClock) { s += L(", в ", " at ") + Fmt.hhmm(r) }
                }
                s += ", "
            }
            s += L("неделя \(k?.pct ?? 0)%", "week \(k?.pct ?? 0)%")
            parts.append(s)
        }
        return parts.joined(separator: " \u{00B7} ")
    }

    // Настройка строкой: «rows|logo|wp,wl,kp|claude,codex». Одна строка в
    // UserDefaults - и чужое старое значение не ломает разбор: непонятный
    // кусок берётся по умолчанию.
    static func encode(_ s: Spec) -> String {
        return [s.layout.rawValue, s.label.rawValue,
                s.fields.map { $0.rawValue }.joined(separator: ","),
                s.order.map { $0.rawValue }.joined(separator: ",")].joined(separator: "|")
    }
    static func decode(_ raw: String) -> Spec {
        var s = Spec()
        let p = raw.split(separator: "|", omittingEmptySubsequences: false).map(String.init)
        if p.count > 0, let l = Layout(rawValue: p[0]) { s.layout = l }
        if p.count > 1, let l = Label(rawValue: p[1]) { s.label = l }
        if p.count > 2 {
            let f = p[2].split(separator: ",").compactMap { Field(rawValue: String($0)) }
            if !f.isEmpty { s.fields = Field.allCases.filter { f.contains($0) } }
        }
        if p.count > 3 {
            var o: [System] = []
            for x in p[3].split(separator: ",") { if let y = System(rawValue: String(x)), !o.contains(y) { o.append(y) } }
            for y in System.allCases where !o.contains(y) { o.append(y) }
            s.order = o
        }
        return s
    }
}

// Галочки как конструктор шаблона.
//
// Пока «свой формат» выключен, галочки собирают строку с нуля - это
// поведение осталось. Когда включён, они правят ТУ строку, которая уже
// написана: тик добавляет свой макрос, снятие убирает. До этого любая
// галочка выключала «свой формат» и затирала написанное целиком - то есть
// человек, собравший строку руками, терял её от одного случайного клика.
enum TemplateEdit {
    // Какие макросы стоят за галочкой. Пара «{5h} {5h.left}» - это
    // действительно пара: время без процента в строке меню читается как
    // отдельное число неизвестно про что.
    static func macros(for key: String, withLeft: Bool) -> [String] {
        switch key {
        case "showIcon":    return ["{icon}"]
        case "showSession": return withLeft ? ["{5h}", "{5h.left}"] : ["{5h}"]
        case "showWeekly":  return withLeft ? ["{7d}", "{7d.left}"] : ["{7d}"]
        case "showModels":  return ["{models}"]
        case "showExtra":   return ["{extra}"]
        case "showWorst":   return withLeft ? ["{worst}", "{worst.left}"] : ["{worst}"]
        case "showActive":  return withLeft ? ["{active}", "{active.left}"] : ["{active}"]
        // Часы сброса цепляются к тому окну, что уже есть в строке. Своего
        // места у них нет: «пн 03:00» в отрыве от процента не говорит, чей
        // это сброс.
        case "showResetClock": return ["{5h.reset}"]
        case "showExtraPct": return ["{extra.pct}"]
        // Деньги, токены и история в строку меню не идут по отдельному
        // правилу - см. Prefs.defaultTemplateFromCheckboxes.
        default:            return []
        }
    }

    static func contains(_ macro: String, in template: String) -> Bool {
        return template.contains(macro)
    }

    // Добавляем в конец, кроме кружка: он слева от всего по смыслу -
    // это индикатор, а не число.
    static func add(_ macros: [String], to template: String) -> String {
        var s = template
        for m in macros where !contains(m, in: s) {
            if m == "{icon}" {
                s = s.isEmpty ? m : m + " " + s
            } else if s.isEmpty {
                s = m
            } else if macros.count > 1, m.hasSuffix(".left}") || m.hasSuffix(".reset}") {
                // Время идёт вплотную к своему проценту, без разделителя:
                // «57% 5м · 92% 1д3ч» читается как два окна, а
                // «57% · 5м · 92% · 1д3ч» - как четыре числа подряд.
                s += " " + m
            } else {
                s += " \u{00B7} " + m
            }
        }
        return BarTitle.tidy(s)
    }

    static func remove(_ macros: [String], from template: String) -> String {
        var s = template
        for m in macros { s = s.replacingOccurrences(of: m, with: "") }
        return BarTitle.tidy(s)
    }

    // Окна, у которых бывает время до сброса.
    static let timedBases = ["5h", "7d", "worst", "active"]

    // Оба окна в своём формате - тоже две строки (1.22.1). Выбор «Строки:
    // 5ч и Неделя» при включённом своём формате дописывал неделю в ту же
    // строку через точку, и стопки было не получить вовсе - так и вышло у
    // Антона 10.10.2026. Кусок недели («{7d}» со своим временем) уходит
    // во вторую строку; остальное человек расставил сам и остаётся на месте.
    static func stackWindows(_ template: String) -> String {
        // «Крупно - мелко» одного окна сначала собирается обратно в строку.
        let template = template.replacingOccurrences(of: BarTitle.subBreak, with: " ")
        guard !template.contains(BarTitle.lineBreak) else { return template }
        let five = ["{5h}", "{5h.left}", "{5h.reset}"].contains { template.contains($0) }
        guard five, template.contains("{7d}") else { return template }
        var week = "{7d}"
        for tail in [" {7d.left}", " {7d.reset}"] where template.contains("{7d}" + tail) {
            week += tail
            break
        }
        let rest = BarTitle.tidy(template.replacingOccurrences(of: week, with: ""))
        return rest + BarTitle.lineBreak + week
    }

    // Перенос, после которого не осталось ни одного окна, убирается вместе с
    // пустой строкой. Значок не считается: «{icon}» один на строке - не
    // строка, и он переезжает к оставшейся.
    static func dropEmptyBreak(_ template: String) -> String {
        let parts = template.components(separatedBy: BarTitle.lineBreak)
        guard parts.count > 1 else { return template }
        func content(_ p: String) -> Bool { return p.replacingOccurrences(of: "{icon}", with: "").contains("{") }
        var kept = parts.filter(content).map { BarTitle.tidy($0) }
        guard !kept.isEmpty else { return BarTitle.tidy(parts.joined(separator: " ")) }
        let iconLost = parts.contains { $0.contains("{icon}") } && !kept.contains { $0.contains("{icon}") }
        if iconLost { kept[0] = "{icon} " + kept[0] }
        return kept.joined(separator: BarTitle.lineBreak)
    }

    // Выбор «сброс» при своём формате (1.22.0): у каждого окна, что уже
    // стоит в строке, время меняется на выбранное - отсчёт, часы или ничего.
    // Новых окон выбор не добавляет и порядок не трогает: строку собирал
    // человек, и переставлять её за него нельзя.
    //
    // Время меняется НА МЕСТЕ: отсчёт становится часами там же, где стоял.
    // Первая версия убирала всё время и вставляла новое за процентом - и
    // голый отсчёт окна без процента («{5h.left}») пропадал вместе с куском
    // строки (ревью 10.10.2026).
    static func setResetStyle(_ style: Prefs.ResetStyle, in template: String) -> String {
        var s = template
        for b in timedBases {
            let base = "{\(b)}", left = "{\(b).left}", reset = "{\(b).reset}"
            func swap(_ from: String, to: String) {
                if s.contains(from) {
                    s = s.replacingOccurrences(of: from, with: s.contains(to) ? "" : to)
                } else if !s.contains(to) && s.contains(base) {
                    s = s.replacingOccurrences(of: base, with: base + " " + to)
                }
            }
            switch style {
            case .none:
                s = s.replacingOccurrences(of: left, with: "").replacingOccurrences(of: reset, with: "")
            case .countdown: swap(reset, to: left)
            case .clock: swap(left, to: reset)
            }
        }
        return BarTitle.tidy(s)
    }
}
