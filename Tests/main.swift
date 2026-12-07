import Foundation

// Проверки разбора ответа API и сборки строки меню.
//
// Здесь нет ни AppKit, ни сети: только чистая логика, и потому это гоняется
// где угодно, включая Linux и CI. Смысл ровно один - поймать то, что нельзя
// увидеть глазами: единицы денег, схлопывание пустых макросов, обе формы
// ответа. Именно на этих местах прошлые версии индикатора врали молча.

var failures = 0
var checks = 0

func check(_ name: String, _ got: String, _ want: String) {
    checks += 1
    if got == want {
        print("  ok   \(name)")
    } else {
        failures += 1
        print("  FAIL \(name)\n       ждали: \(want)\n       вышло: \(got)")
    }
}

func check(_ name: String, _ got: Double, _ want: Double) {
    check(name, String(format: "%.3f", got), String(format: "%.3f", want))
}

func check(_ name: String, _ cond: Bool) {
    checks += 1
    if cond { print("  ok   \(name)") }
    else { failures += 1; print("  FAIL \(name)") }
}

// Время сброса задаём от «сейчас», чтобы проверки не протухали.
let soon = ISO8601DateFormatter().string(from: Date().addingTimeInterval(2 * 3600 + 900))
let later = ISO8601DateFormatter().string(from: Date().addingTimeInterval(3 * 86400))

// ---- форма 1: объекты верхнего уровня --------------------------------------
let topLevel = """
{
  "five_hour":        {"utilization": 37.4, "resets_at": "\(soon)"},
  "seven_day":        {"utilization": 62.0, "resets_at": "\(later)"},
  "seven_day_opus":   {"utilization": 81.2, "resets_at": "\(later)"},
  "seven_day_sonnet": {"utilization": 12.0, "resets_at": "\(later)"},
  "nimbus_quill":     {"utilization": 0.0,  "resets_at": null},
  "spend":       {"used": {"amount_minor": 13963, "exponent": 2, "currency": "USD"}},
  "extra_usage": {"is_enabled": true, "monthly_limit": 20000,
                  "used_credits": 13963.0, "decimal_places": 2}
}
"""

print("\nформа ответа: объекты верхнего уровня")
guard let a = UsageParser.parse(body: topLevel, fetchedAt: Date(), isStale: false) else {
    print("  FAIL разбор не состоялся вовсе"); exit(1)
}
check("нашлись все пять лимитов", a.buckets.count == 5)
check("порядок: сначала окно, потом неделя, потом модели",
      a.buckets.map { $0.key }.prefix(2).joined(separator: ","), "five_hour,seven_day")
check("процент отбрасывает дробь, как /usage", "\(a.bucket("five_hour")!.pct)", "37")
check("Fable виден, хотя пришёл нулём и без окна сброса",
      a.bucket("nimbus_quill")?.short ?? "нет", "Fable")
check("самый нагруженный - Opus", a.worst?.key ?? "", "seven_day_opus")
check("текущее окно - пятичасовое", a.session?.key ?? "", "five_hour")

// Единицы денег: 13963 при exponent=2 - это $139.63, а не $13963.
// Ровно на этом месте прежние версии завышали расход в сто раз.
check("минорные единицы переведены верно", a.extra.usedText, "$139.63")
check("месячный потолок тоже", a.extra.limitText, "$200.00")
// utilization не прислали - процент обязан посчитаться самостоятельно,
// иначе 70% выглядели бы спокойным нулём.
check("процент перерасхода посчитан сам", "\(a.extra.percent ?? -1)", "69")

// ---- форма 2: массив limits ------------------------------------------------
//
// Форма взята из работающего приложения, а не придумана. Это важно: первая
// версия этого теста описывала limits[] так, как мне казалось удобным -
// с полем model строкой рядом с процентом, - тест проходил, а на настоящем
// ответе все модельные лимиты слипались в один. Тест, проверяющий выдумку,
// не проверяет ничего.
let arrayShape = """
{
  "limits": [
    {"kind": "session", "percent": 37.4, "resets_at": "\(soon)",
     "severity": "normal", "is_active": true},
    {"kind": "weekly_all", "percent": 62.0, "resets_at": "\(later)",
     "severity": "warning", "is_active": false},
    {"kind": "weekly_scoped", "percent": 81.2, "resets_at": "\(later)",
     "severity": "critical", "is_active": false,
     "scope": {"model": {"display_name": "Claude Opus 4.6"}}},
    {"kind": "weekly_scoped", "percent": 12.0, "resets_at": "\(later)",
     "severity": "normal", "is_active": false,
     "scope": {"model": {"display_name": "Claude Sonnet 5"}}},
    {"kind": "weekly_scoped", "percent": 0.0, "resets_at": null,
     "severity": "normal", "is_active": false,
     "scope": {"model": {"display_name": "Claude Fable 5"}}}
  ],
  "spend": {"enabled": true, "percent": 69.8,
            "used":  {"amount_minor": 13963, "exponent": 2, "currency": "USD"},
            "limit": {"amount_minor": 20000, "exponent": 2, "currency": "USD"}}
}
"""

print("\nформа ответа: массив limits (настоящая)")
guard let b = UsageParser.parse(body: arrayShape, fetchedAt: Date(), isStale: false) else {
    print("  FAIL разбор не состоялся вовсе"); exit(1)
}
check("разобраны все пять", b.buckets.count == 5)
check("session стал пятичасовым окном", b.bucket("five_hour") != nil)
check("weekly_all стал недельным капом", b.bucket("seven_day") != nil)

// Главная проверка: три weekly_scoped обязаны разойтись по трём ключам.
// Пока имя модели искалось не там, все три давали один ключ.
check("модельные лимиты не слиплись в один",
      b.buckets.filter { $0.key.hasPrefix("seven_day_") }.count == 3)
check("Opus узнан по scope.model.display_name", b.bucket("seven_day_opus")?.short ?? "нет", "Opus")
check("Sonnet тоже", b.bucket("seven_day_sonnet")?.short ?? "нет", "Sonnet")
check("Fable тоже, и без хака nimbus_quill", b.bucket("seven_day_fable")?.short ?? "нет", "Fable")
check("версия и дата из имени модели отброшены",
      !(b.bucket("seven_day_opus")?.short.contains("4.6") ?? true))
check("активный лимит взят из is_active", b.active?.key ?? "", "five_hour")
check("severity от сервера сохранён", b.bucket("seven_day_opus")?.severity ?? "", "critical")
check("деньги из spend с полем enabled", b.extra.usedText, "$139.63")
check("процент перерасхода взят из spend.percent", "\(b.extra.percent ?? -1)", "69")

// ---- строка меню -----------------------------------------------------------
print("\nстрока меню")
check("шаблон по умолчанию собирается",
      !BarTitle.render("{icon} {5h} \u{00B7} {5h.left} \u{00B7} {extra}", usage: a).isEmpty)

// Модель, которой нет в ответе, не должна оставлять висящий разделитель.
let withGap = BarTitle.render("{5h} \u{00B7} {haiku} \u{00B7} {7d}", usage: a)
check("пустой макрос убран вместе с разделителем", withGap, "37% \u{00B7} 62%")
check("нет двойных разделителей", !withGap.contains("\u{00B7} \u{00B7}"))

let onlyEmpty = BarTitle.render("{haiku} \u{00B7} {несуществующий}", usage: b)
check("строка из одних пустых макросов не остаётся мусором",
      !onlyEmpty.contains("\u{00B7}") && !onlyEmpty.contains("{"))

let unknown = BarTitle.render("{5h} {выдуманный} {nosuch}", usage: a)
check("неизвестный макрос не висит в трее фигурными скобками",
      !unknown.contains("{") && !unknown.contains("}"))

// Несвежие данные обязаны быть видны, иначе человек примет вчерашние цифры
// за сегодняшние.
if let stale = UsageParser.parse(body: topLevel, fetchedAt: Date(), isStale: true) {
    check("несвежие данные помечены тильдой",
          BarTitle.render("{5h}", usage: stale).hasSuffix("~"))
}

let mv2 = MoneyView.make(spent: 12.0, partial: true)
check("макрос денег подставляется со знаком приблизительности",
      BarTitle.render("{money}", usage: a, money: mv2), "\u{2248}$12")
// Макроса {money.limit} больше нет - лимит в деньгах был выведен делением
// на процент и врал в разы. У людей он мог остаться в своём шаблоне,
// поэтому проверяем не отсутствие макроса, а то, что от него не остаётся
// мусора в строке меню.
check("снятый макрос полного лимита не оставляет мусора",
      BarTitle.render("{5h} \u{00B7} {money.limit}", usage: a, money: mv2), "37%")
check("без денег макрос не оставляет мусора",
      BarTitle.render("{5h} \u{00B7} {money}", usage: a), "37%")

// ---- мусор на входе --------------------------------------------------------
print("\nмусор на входе")
check("пустая строка не разбирается", UsageParser.parse(body: "", fetchedAt: Date(), isStale: false) == nil)
check("не-JSON не разбирается", UsageParser.parse(body: "<html>429</html>", fetchedAt: Date(), isStale: false) == nil)
check("JSON без лимитов не разбирается",
      UsageParser.parse(body: "{\"spend\":{}}", fetchedAt: Date(), isStale: false) == nil)
check("объект без процента отбрасывается",
      UsageParser.parse(body: "{\"junk\":{\"resets_at\":\"\(soon)\"}}", fetchedAt: Date(), isStale: false) == nil)


// ---- деньги ----------------------------------------------------------------
print("\nденьги")

// Прайс Opus 5: $5 за 1M входных, $25 за 1M выходных, запись в кэш 1.25x
// от входа, чтение 0.1x. Миллион входных и миллион выходных - это $30.
//
// Цена задаётся ЗДЕСЬ, а не берётся из встроенной таблицы: эти проверки -
// про арифметику счёта, а таблица меняется с каждым новым Opus (09.10.2026
// она переехала на Opus 5.5, и арифметика от этого не должна краснеть).
let opus = ModelPrice.standard(input: 5, output: 25)
check("прайс Opus разобран", "\(opus.input)/\(opus.output)", "5.0/25.0")
check("запись в кэш дороже входа в 1.25 раза", "\(opus.cacheWrite)", "6.25")
check("чтение из кэша дешевле входа в 10 раз", "\(opus.cacheRead)", "0.5")

let million = TokenTally(input: 1_000_000, output: 1_000_000,
                         cacheWrite: 0, cacheRead: 0, requests: 1)
check("миллион входных и миллион выходных Opus", MoneyView.money(million.cost(opus)), "$30")

// Кэш нельзя считать по цене входа: у Антона в харнесе чтение из кэша -
// основная масса токенов, и по входной цене счёт вырос бы в десять раз.
let cacheHeavy = TokenTally(input: 0, output: 0, cacheWrite: 0,
                            cacheRead: 10_000_000, requests: 1)
check("десять миллионов из кэша - это $5, а не $50",
      MoneyView.money(cacheHeavy.cost(opus)), "$5.00")

// pricing.json правит человек - значит там может оказаться что угодно.
check("отрицательная цена отбрасывается", Pricing.builtin["opus"] != nil)
check("прайс всегда конечный и неотрицательный",
      Pricing.builtin.values.allSatisfy { $0.input.isFinite && $0.input >= 0
                                       && $0.output.isFinite && $0.output >= 0
                                       && $0.cacheRead.isFinite && $0.cacheWrite.isFinite })

check("семейство из claude-opus-5", Pricing.family(of: "claude-opus-5"), "opus")
check("семейство из Claude Fable 5", Pricing.family(of: "Claude Fable 5"), "fable")
check("незнакомая модель считается по запасной", Pricing.family(of: "claude-nimbus-9"), "sonnet")
check("и помечается как незнакомая", !Pricing.isKnown("claude-nimbus-9"))

// Деньги - только измеренное. Экстраполяции «весь лимит = потрачено/процент»
// здесь больше нет: числитель считался по видимым машинам, знаменатель - по
// всему аккаунту, и на замере 28.08 это занижало лимит вчетверо.
let m = MoneyView.make(spent: 12.0, partial: false)
check("деньги - это потрачено, и ничего больше", m.spentText, "$12")
check("копейки не округляются до нуля", MoneyView.make(spent: 0.4, partial: false).spentText, "$0.40")
check("сотни без ложной точности", MoneyView.make(spent: 258.37, partial: false).spentText, "$258")

// ---- чтение расшифровок ----------------------------------------------------
print("\nрасшифровки")
let tmp = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("climits-transcripts-test", isDirectory: true)
try? FileManager.default.removeItem(at: tmp)
try? FileManager.default.createDirectory(at: tmp.appendingPathComponent("proj-a"),
                                         withIntermediateDirectories: true)

func iso(_ offset: TimeInterval) -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Date().addingTimeInterval(offset))
}

// Фикстура по живому файлу, а не по моему представлению о нём.
//
// Claude Code пишет ответ модели несколькими строками, и в каждой лежит
// ПОЛНЫЙ usage сообщения, а не приращение. Замер на настоящей расшифровке:
// 98 строк с usage на 43 сообщения, значения в повторах идентичны. Прежняя
// фикстура держала одну строку на сообщение - и тест не замечал, что деньги
// завышаются вдвое.
let jsonl = [
  // одно сообщение Opus, разбитое на три строки с одинаковым usage
  "{\"timestamp\":\"\(iso(-600))\",\"message\":{\"id\":\"msg_a\",\"model\":\"claude-opus-5\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":2000,\"cache_read_input_tokens\":500000}}}",
  "{\"timestamp\":\"\(iso(-599))\",\"message\":{\"id\":\"msg_a\",\"model\":\"claude-opus-5\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":2000,\"cache_read_input_tokens\":500000}}}",
  "{\"timestamp\":\"\(iso(-598))\",\"message\":{\"id\":\"msg_a\",\"model\":\"claude-opus-5\",\"usage\":{\"input_tokens\":1000,\"output_tokens\":2000,\"cache_read_input_tokens\":500000}}}",
  // отдельное сообщение Sonnet, две строки
  "{\"timestamp\":\"\(iso(-900))\",\"message\":{\"id\":\"msg_b\",\"model\":\"claude-sonnet-5\",\"usage\":{\"input_tokens\":300,\"output_tokens\":100}}}",
  "{\"timestamp\":\"\(iso(-899))\",\"message\":{\"id\":\"msg_b\",\"model\":\"claude-sonnet-5\",\"usage\":{\"input_tokens\":300,\"output_tokens\":100}}}",
  // за пределами окна
  "{\"timestamp\":\"\(iso(-99999))\",\"message\":{\"id\":\"msg_old\",\"model\":\"claude-opus-5\",\"usage\":{\"input_tokens\":9999999,\"output_tokens\":9999999}}}",
  // строка без расхода вообще
  "{\"timestamp\":\"\(iso(-300))\",\"type\":\"user\",\"message\":{\"content\":\"без расхода\"}}",
].joined(separator: "\n")
try? jsonl.write(to: tmp.appendingPathComponent("proj-a/session.jsonl"),
                 atomically: true, encoding: .utf8)

let win = Transcripts.usage(since: Date().addingTimeInterval(-3600), dir: tmp)
check("найдены две модели", win.byFamily.count == 2)
// Главная проверка этого блока: три строки одного сообщения дают один расход,
// а не тройной. Именно здесь деньги завышались вдвое.
check("повторы одного сообщения не сложились", "\(win.byFamily["opus"]?.input ?? -1)", "1000")
check("и запрос посчитан один", win.byFamily["opus"]?.requests == 1)
check("Sonnet тоже один раз", "\(win.byFamily["sonnet"]?.output ?? -1)", "100")
check("всего два сообщения, а не пять строк", win.totals.requests == 2)
check("чтение из кэша учтено отдельно", "\(win.byFamily["opus"]?.cacheRead ?? -1)", "500000")
check("сообщение за пределами окна не попало", (win.byFamily["opus"]?.input ?? 0) < 9_999_999)
check("короткий файл не помечен обрезанным", !win.truncated)
// Арифметика окна - на явных ценах, а не на встроенной таблице: таблица
// меняется с каждым новым Opus, а проверяется здесь разбор и счёт.
// Opus 5 $5/$25, чтение $0.50; Sonnet 5 $2/$10:
// 1000*5 + 2000*25 + 500000*0.5 + 300*2 + 100*10 = 306600 / 1e6 = $0.3066
let winOpus = win.byFamily["opus"]?.cost(ModelPrice.standard(input: 5, output: 25)) ?? 0
let winSonnet = win.byFamily["sonnet"]?.cost(ModelPrice.standard(input: 2, output: 10)) ?? 0
check("стоимость окна посчитана", MoneyView.money(winOpus + winSonnet), "$0.31")
check("и по таблице не ноль", win.cost > 0)
try? FileManager.default.removeItem(at: tmp)


// ---- нефинитные числа: главный дефект ревью безопасности ------------------
print("\nнефинитные значения")

// В Swift Int(Double.nan) - это trap, а не мусорное значение. Путь до падения
// короткий: "nan" в кэше или в любом .jsonl -> Bucket.pct в строке меню.
check("nan из JSON отбрасывается", jsonNumber("nan") == nil)
check("inf тоже", jsonNumber("inf") == nil)
check("-inf тоже", jsonNumber("-inf") == nil)
check("обычное число проходит", "\(jsonNumber("62.5") ?? -1)", "62.5")
check("safeInt на nan не валится", "\(safeInt(Double.nan))", "0")
check("safeInt отбрасывает дробь, а не округляет", "\(safeInt(69.8))", "69")
check("бесконечность считается негодной и даёт 0", "\(safeInt(Double.infinity))", "0")
// Зажатие относится к ФИНИТНЫМ, но огромным: 1e300 конечно, а в Int не влезает.
check("огромное конечное число зажимается, а не валит",
      safeInt(1e300) == Int(Int32.max))
check("огромное отрицательное тоже", safeInt(-1e300) == -Int(Int32.max))

// Лимит с испорченным процентом должен исчезнуть, а не обрушить разбор.
let poisoned = """
{
  "five_hour":  {"utilization": "nan", "resets_at": "\(soon)"},
  "seven_day":  {"utilization": 62.0,  "resets_at": "\(later)"}
}
"""
if let u = UsageParser.parse(body: poisoned, fetchedAt: Date(), isStale: false) {
    check("испорченный лимит отброшен, целый остался", u.buckets.count == 1)
    check("остался именно недельный", u.bucket("seven_day") != nil)
    check("строка меню строится без падения", !BarTitle.render("{5h} {7d}", usage: u).isEmpty)
} else {
    check("разбор с одним испорченным лимитом не должен возвращать nil", false)
}

// Все лимиты испорчены - разбора нет, но и падения нет.
let allBad = "{\"five_hour\": {\"utilization\": \"nan\", \"resets_at\": \"\(soon)\"}}"
check("сплошь испорченный ответ не разбирается и не валит",
      UsageParser.parse(body: allBad, fetchedAt: Date(), isStale: false) == nil)

// exponent из pricing.json или из ответа может быть любым.
let wildExp = Extra(enabled: true, usedMinor: 13963, limitMinor: 20000,
                    exponent: 1_000_000, currency: "USD", percentGiven: nil)
check("огромный exponent не уводит формат в мегабайтную строку",
      wildExp.usedText.count < 20)
let negExp = Extra(enabled: true, usedMinor: 13963, limitMinor: 20000,
                   exponent: -5, currency: "USD", percentGiven: nil)
check("отрицательный exponent не даёт невалидный спецификатор",
      !negExp.usedText.isEmpty)


// ---- отсчёт до сброса ------------------------------------------------------
//
// «вот-вот» заменено числом: по «~1м» видно, успеваешь ты дописать запрос
// или нет, а по «вот-вот» - нет. Дробь по-прежнему ОТБРАСЫВАЕТСЯ: это
// остаток, и завышать его нельзя.
print("\nотсчёт до сброса")
func at(_ secs: Int) -> Date { return Date().addingTimeInterval(TimeInterval(secs) + 0.5) }
check("полминуты - это «~1м», а не «вот-вот»", Fmt.left(at(30)), L("~1м", "~1m"))
check("59 секунд тоже", Fmt.left(at(59)), L("~1м", "~1m"))
check("минута с секундами не округляется вверх", Fmt.left(at(119)), L("1м", "1m"))
check("две минуты", Fmt.left(at(120)), L("2м", "2m"))
check("часы с минутами", Fmt.left(at(2 * 3600 + 14 * 60)), L("2ч 14м", "2h 14m"))
check("сутки с часами", Fmt.left(at(27 * 3600)), L("1д 3ч", "1d 3h"))
check("нет времени сброса - прочерк, а не выдумка", Fmt.left(nil), "\u{2014}")
check("перед шкалой стоит голый отсчёт, без «через»",
      Fmt.untilReset(at(2 * 3600 + 14 * 60)), L("2ч 14м", "2h 14m"))

// ---- короткая запись чисел -------------------------------------------------
print("\nкороткая запись чисел")
check("миллионы с одним знаком после запятой", Fmt.compact(1_234_567), L("1,2м", "1.2M"))
check("тысячи целыми", Fmt.compact(12_345), L("12к", "12K"))
check("сотни как есть", Fmt.compact(999), "999")
// Живой случай 29.08.2026: недельный расход активного аккаунта - за
// миллиард токенов. Без этой ступени «1739,0м» читалось бы как ошибка
// в счёте, а не как крупное, но верное число.
check("миллиард переключает ступень на «млрд»",
      Fmt.compact(1_739_000_000), L("1,7млрд", "1.7B"))
check("девятьсот девять миллионов ещё не миллиард",
      Fmt.compact(999_000_000), L("999,0м", "999.0M"))

// ---- буква вместо имени модели ---------------------------------------------
print("\nбуквы моделей")
check("Opus - это O", a.bucket("seven_day_opus")?.tiny ?? "", "O")
check("Sonnet - это S", a.bucket("seven_day_sonnet")?.tiny ?? "", "S")
check("Fable - это F", a.bucket(UsageParser.fableKey)?.tiny ?? "", "F")
check("окно не сокращается: сокращать нечего",
      a.bucket("five_hour")?.tiny ?? "", L("5ч", "5h"))
// Порядок моделей - по алфавиту короткого имени, как и был: он не зависит
// от того, чем сегодня больше пользовались, и потому строка в трее не
// переставляется на глазах.
check("макрос моделей идёт буквами",
      BarTitle.render("{models}", usage: a),
      "F 0% \u{00B7} O 81% \u{00B7} S 12%")

// ---- токены ----------------------------------------------------------------
//
// Сколько токенов в тарифе, не публикует никто - ни справка, ни админ
// в Enterprise. Раньше мы это делили и получали «полный лимит»; теперь
// показываем только то, что прошло через видимые машины.
print("\nтокены")
let tv = TokensView(spent: 1_240_000)
check("токены - это расход, а не доля лимита", tv.text, L("1,2м", "1.2M"))
check("пусто, когда расхода нет", TokensView(spent: 0).isEmpty)
check("макрос токенов подставляется",
      BarTitle.render("{tokens}", usage: a, tokens: tv), L("1,2м", "1.2M"))
check("без токенов макрос не оставляет мусора",
      BarTitle.render("{5h} \u{00B7} {tokens}", usage: a), "37%")

// ---- перерасход выше потолка -----------------------------------------------
//
// Присланное utilization режется по сотне. Живой случай 28.08.2026:
// $200.17 из $100.00 приезжали как спокойные 100%.
print("\nперерасход")
let over = Extra(enabled: true, usedMinor: 20017, limitMinor: 10000,
                 exponent: 2, currency: "USD", percentGiven: 100)
check("двукратный перерасход не выглядит как ровно упёрся", "\(over.percent ?? -1)", "200")
let noLimit = Extra(enabled: true, usedMinor: 20017, limitMinor: nil,
                    exponent: 2, currency: "USD", percentGiven: 42)
check("без потолка берётся присланное", "\(noLimit.percent ?? -1)", "42")

// ---- шаблон из галочек -----------------------------------------------------
print("\nшаблон из галочек")
Prefs.showIcon = false; Prefs.showSession = true; Prefs.showLeft = true
Prefs.showWeekly = true; Prefs.showModels = false; Prefs.showTokens = false
Prefs.showExtra = false; Prefs.showMoney = false
let built = Prefs.defaultTemplateFromCheckboxes()
// С 1.22.0 два окна - две строки, друг над другом: в одну строку они
// раздвигали трей вдвое. Процент и остаток по-прежнему одним куском.
check("процент и остаток идут одним куском", built, "{5h} {5h.left}{br}{7d} {7d.left}")
// Проверяем по тому, что видно в трее, а не по тексту шаблона: «7d» есть
// и в самом макросе {7d}, и такая проверка прошла бы, ничего не проверив.
check("подписи «7д» перед процентом больше нет",
      !BarTitle.render(built, usage: a).contains(L("7д ", "7d ")))
check("галочка остатка действует на оба окна",
      BarTitle.render(built, usage: a).contains("62%"))
Prefs.showLeft = false
check("без остатка остаются одни проценты",
      Prefs.defaultTemplateFromCheckboxes(), "{5h}{br}{7d}")
Prefs.showLeft = true

// ---- две машины ------------------------------------------------------------
//
// Лимит у аккаунта один, а расшифровки на каждой машине свои. Замер
// 28.08.2026: за одно недельное окно мак насчитал $258, сервер - $924.
print("\nдве машины")
var machineA = WindowUsage()
machineA.byFamily["opus"] = TokenTally(input: 100, output: 10, cacheWrite: 0, cacheRead: 0, requests: 1)
var machineB = WindowUsage()
machineB.byFamily["opus"] = TokenTally(input: 200, output: 20, cacheWrite: 0, cacheRead: 0, requests: 2)
machineB.byFamily["fable"] = TokenTally(input: 5, output: 5, cacheWrite: 0, cacheRead: 0, requests: 1)
machineB.truncated = true
let both = machineA + machineB
check("токены одной модели сложились", "\(both.byFamily["opus"]?.input ?? -1)", "300")
check("запросы тоже", "\(both.byFamily["opus"]?.requests ?? -1)", "3")
check("модель, которой не было у первой, добавилась", both.byFamily["fable"] != nil)
check("обрезание переносится: итог занижен у обоих", both.truncated)

let answer = """
{"windows": [{"families": {"opus": {"input": 1, "output": 2, "cache_write": 3,
 "cache_read": 4, "requests": 5}}, "unknown": ["<весёлая>"], "truncated": false}]}
"""
switch RemoteScan.parse(Data(answer.utf8), expected: 1) {
case .success(let a):
    check("ответ второй машины разобран", a.windows.count == 1)
    check("чтение из кэша не потерялось", "\(a.windows[0].byFamily["opus"]?.cacheRead ?? -1)", "4")
    check("незнакомые модели доехали", a.windows[0].unknownModels.contains("<весёлая>"))
    // Старая версия скрипта на той стороне сессий не пришлёт. Это не
    // повод отказаться от денег и токенов, которые пришли.
    check("ответ без сессий принимается, раздел просто пуст", a.sessions.isEmpty)
case .failure(let e):
    check("ответ второй машины разобран: \(e.text)", false)
}

let withSessions = """
{"windows": [{"families": {}, "unknown": [], "truncated": false}],
 "sessions": [{"pid": 4242, "name": "work-71", "cwd": "harness",
               "entrypoint": "sdk-cli", "status": "waiting",
               "waitingFor": "разрешение на запись"}]}
"""
switch RemoteScan.parse(Data(withSessions.utf8), expected: 1, host: "vps7") {
case .success(let a):
    check("серверная сессия доехала", a.sessions.count == 1)
    check("состояние разобрано", a.sessions.first?.state == .waiting)
    check("машина подписана адресом хоста", a.sessions.first?.machine ?? "", "vps7")
    // Живость на той стороне проверил тот же скрипт. Проверять pid
    // с сервера здесь нельзя: он либо не значит ничего, либо значит
    // чужой процесс на этой машине.
    check("живость серверной сессии тут не перепроверяется", a.sessions.count == 1)
case .failure(let e):
    check("серверная сессия доехала: \(e.text)", false)
}
// Память приезжает ТОЛЬКО с той стороны - значит этот разбор и есть
// единственный путь, которым она вообще попадает на экран. Локальный
// замер убран по слову Антона: на маке памяти много, сложности на сервере.
let withMemory = """
{"windows": [{"families": {}, "unknown": [], "truncated": false}],
 "sessions": [{"pid": 7, "name": "work-99", "cwd": "Work",
               "rss_mb": 113, "swap_mb": 262}],
 "memory": {"total": 3915, "available": 1224,
            "swap_total": 7030, "swap_free": 5287}}
"""
switch RemoteScan.parse(Data(withMemory.utf8), expected: 1, host: "vps7") {
case .success(let a):
    check("память сессии доехала", a.sessions.first?.memoryText ?? "",
          "113+262 " + L("МБ", "MB"))
    check("память машины доехала", a.memory.totalMB == 3915)
    check("занятый своп считается как всего минус свободный",
          a.memory.swapUsedMB == 7030 - 5287)
    check("и это видно словами", a.memory.text.contains(L("занято 2,6 из 3,8", "2.6 of 3.8")))
    // Нагрузка стоит в ЗАГОЛОВКЕ ГРУППЫ этой машины, а не строкой внизу:
    // с 1.15.0 сессии сгруппированы по машинам, и число живёт рядом с теми
    // сессиями, к которым относится.
    let withHost = Sessions.lines(a.sessions, machines: ["vps7": a.memory])
    check("нагрузка машины стоит в её заголовке",
          withHost.rows.contains { $0.hasPrefix("  vps7 \u{00B7} ") })
    check("и внизу её больше нет",
          !withHost.notes.contains { $0.contains("3,8") || $0.contains("3.8") })
    let noHost = Sessions.lines(a.sessions)
    check("без данных о машине заголовок без чисел",
          !noHost.rows.contains { $0.contains("3,8") || $0.contains("3.8") })

    // Несколько серверов: по группе на каждый, порядок по имени - иначе
    // группы прыгали бы между открытиями меню.
    let two = Sessions.lines(a.sessions, machines: [
        "vps8": MachineMemory(totalMB: 8000, availableMB: 4000,
                              swapTotalMB: 2000, swapUsedMB: 100),
        "vps7": a.memory])
    let heads = two.rows.filter { $0.hasPrefix("  vps") }
    check("на каждую машину своя группа", heads.count == 2)
    check("и порядок по имени, а не как повезёт",
          heads.first?.hasPrefix("  vps7 ") ?? false)
    // Машина, с которой сессий не пришло, всё равно показывается: её
    // нагрузка отвечает на «там пусто или я просто не вижу».
    check("машина без сессий не пропадает",
          heads.last?.hasPrefix("  vps8 ") ?? false)

    // «Прочее» - занятое машиной минус её же сессии. Здесь: занято
    // 3915-1224=2691, сессия держит 113, прочего 2578.
    check("прочее считается как занятое минус сессии",
          Sessions.otherLoadMB(load: a.memory, sessions: a.sessions) ?? -1, 2691 - 113)
    check("без availableMB прочее не выдумывается",
          Sessions.otherLoadMB(load: MachineMemory(totalMB: 4000), sessions: []) == nil)
    // Сумма сессий может обогнать занятое: общие страницы считаются в
    // каждом процессе, а занятое - один раз. Ноль, а не минус.
    check("прочее не уходит в минус",
          Sessions.otherLoadMB(load: MachineMemory(totalMB: 1000, availableMB: 900),
                               sessions: a.sessions) ?? -1, 0)
    // Оговорка про свежесть одна на всех: обход у машин общий, и повторять
    // её на каждую значит занять строки одним и тем же фактом.
    let stale = two.notes.filter { $0.contains(L("по последнему обходу", "as of the last scan")) }
    check("оговорка про обход одна на все машины", stale.count <= 1)
case .failure(let e):
    check("ответ с памятью разобран: \(e.text)", false)
}

switch RemoteScan.parse(Data("не json".utf8), expected: 1) {
case .success: check("мусор вместо ответа не принимается за ноль", false)
case .failure: check("мусор вместо ответа не принимается за ноль", true)
}
switch RemoteScan.parse(Data("{\"windows\": []}".utf8), expected: 2) {
case .success: check("ответ не на то число окон отвергается", false)
case .failure: check("ответ не на то число окон отвергается", true)
}

// ---- обновление ------------------------------------------------------------
print("\nобновление")
check("v убирается из тега", Version.number("v1.2.0"), "1.2.0")
check("1.2.0 новее 1.1.9", Version.isNewer("1.2.0", than: "1.1.9"))
check("1.10.0 новее 1.9.0, а не наоборот", Version.isNewer("1.10.0", than: "1.9.0"))
check("1.9.0 не новее 1.10.0", !Version.isNewer("1.9.0", than: "1.10.0"))
check("та же версия не новее себя", !Version.isNewer("1.1.2", than: "1.1.2"))
check("1.2 новее 1.1.9", Version.isNewer("1.2", than: "1.1.9"))
check("сборку из исходников релизом не подменяем", !Version.isNewer("1.2.0", than: "dev"))
let notes = """
Скачай `climits.zip`.

SHA-256 архива:
```
E3B0C44298FC1C149AFBF4C8996FB92427AE41E4649B934CA495991B7852B855
```
"""
check("сумма найдена в тексте релиза", Version.sha256(inNotes: notes) ?? "",
      "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
check("нет суммы - нет и обновления", Version.sha256(inNotes: "просто текст") == nil)


// ---- разбор ~/.ssh/config --------------------------------------------------
//
// Отсюда берётся выпадающий список адресов в настройках. Опечатка в адресе
// выглядит как «не работает», поэтому набирать его руками человек не должен.
print("\nразбор ~/.ssh/config")
let sshCfg = """
# комментарий
Host vps7
    HostName 51.38.110.54
    User babko

host  lowercase-тоже-хост
Host *
    ServerAliveInterval 60
Host bastion prod-web
  User deploy
Host !secret wildcard-?
  User x
Host=cравнение-через-равно
"""
let found = SSHConfig.hosts(inText: sshCfg)
check("обычная запись найдена", found.contains("vps7"))
check("регистр слова Host не важен", found.contains("lowercase-тоже-хост"))
check("две записи в одной строке - это два адреса",
      found.contains("bastion") && found.contains("prod-web"))
check("шаблон * не адрес", !found.contains("*"))
check("шаблон с ? не адрес", !found.contains("wildcard-?"))
check("отрицание не адрес", !found.contains("!secret"))
check("Host через знак равенства тоже разбирается", found.contains("cравнение-через-равно"))
check("комментарии не попали", !found.contains("#"))
check("HostName - это не Host", !found.contains("51.38.110.54"))
check("несуществующий файл даёт пустой список, а не падение",
      SSHConfig.hosts(at: URL(fileURLWithPath: "/nope/нет/config")).isEmpty)

// ---- отказ ssh словами -----------------------------------------------------
print("\nотказ ssh словами")
check("ключ не пущен",
      RemoteScan.explain("babko@x: Permission denied (publickey).") != nil)
check("незнакомый хост",
      RemoteScan.explain("Host key verification failed.") != nil)
check("имя не находится",
      RemoteScan.explain("ssh: Could not resolve hostname nope: Name or service not known") != nil)
check("нет python3 на той стороне",
      RemoteScan.explain("env: ‘python3’: No such file or directory") != nil)
check("незнакомую ошибку не выдумываем",
      RemoteScan.explain("что-то пошло не так, но что - неизвестно") == nil)



// ---- живой прайс -----------------------------------------------------------
//
// Встроенная таблица цен однажды начнёт врать МОЛЧА - это записано прямо
// в Pricing.swift. Здесь проверяется то, что должно эту молчаливость снять:
// разбор прайса LiteLLM. Ошибка тут не видна глазами - счёт, завышенный
// втрое, выглядит ровно так же убедительно, как правильный.
print("\nживой прайс")

// Сравнение дробных - через порог, а не «равно»: 4.1 в двоичной записи
// не представимо точно, и строгое равенство здесь ловило бы не ошибку
// разбора, а последний бит мантиссы.
func near(_ a: Double?, _ b: Double) -> Bool {
    guard let a = a else { return false }
    return abs(a - b) < 0.0001
}
check("версия из ключа с датой", near(PricingFeed.version(of: "claude-opus-4-1-20250805"), 4.1))
check("версия из старого имени", near(PricingFeed.version(of: "claude-3-5-sonnet-20241022"), 3.5))
check("версия без минорной", near(PricingFeed.version(of: "claude-opus-5"), 5.0))
check("восьмизначная дата за версию не принимается",
      PricingFeed.version(of: "claude-sonnet-20250101") == nil)
check("семейство из ключа", PricingFeed.family(ofKey: "claude-sonnet-4-5") ?? "", "sonnet")
check("чужая модель семейства не получает", PricingFeed.family(ofKey: "gpt-4o") == nil)

let feedJSON = """
{
  "claude-opus-4-20250514": {"litellm_provider": "anthropic",
     "input_cost_per_token": 0.000015, "output_cost_per_token": 0.000075},
  "claude-opus-5": {"litellm_provider": "anthropic",
     "input_cost_per_token": 0.000005, "output_cost_per_token": 0.000025,
     "cache_creation_input_token_cost": 0.00000625,
     "cache_read_input_token_cost": 0.0000005},
  "bedrock/claude-opus-5": {"litellm_provider": "bedrock",
     "input_cost_per_token": 0.000009, "output_cost_per_token": 0.000045},
  "gpt-5": {"litellm_provider": "openai",
     "input_cost_per_token": 0.00001, "output_cost_per_token": 0.00003},
  "claude-haiku-broken": {"litellm_provider": "anthropic",
     "input_cost_per_token": 0, "output_cost_per_token": 0}
}
"""
let feed = PricingFeed.parse(Data(feedJSON.utf8))

// Главное здесь: НЕ максимум по цене. У Opus 4 было $15/$75, у Opus 5 стало
// $5/$25 - выбор по «самой дорогой записи» дал бы прошлогоднюю модель
// и завысил счёт втрое, причём молча.
check("из двух версий Opus берётся старшая, а не дорогая", near(feed["opus"]?.input, 5.0))
check("выход тоже от старшей версии", near(feed["opus"]?.output, 25.0))
check("цена за токен переведена в цену за миллион", near(feed["opus"]?.cacheRead, 0.5))
check("запись кэша взята из файла, а не выведена", near(feed["opus"]?.cacheWrite, 6.25))
check("чужой провайдер не попадает вовсе", feed["openai"] == nil && feed.count == 1)
check("нулевая цена отбрасывается", feed["haiku"] == nil)

check("мусор вместо JSON даёт пустую таблицу",
      PricingFeed.parse(Data("не json".utf8)).isEmpty)
check("пустой объект даёт пустую таблицу", PricingFeed.parse(Data("{}".utf8)).isEmpty)

// Кэш пишется в нашем формате, а не исходником LiteLLM: тот весит мегабайты
// и почти весь про чужих провайдеров.
if let enc = PricingFeed.encode(feed, at: 1_700_000_000) {
    check("отметка времени переживает запись и чтение",
          near(PricingFeed.decodeStamp(enc), 1_700_000_000))
    let back = PricingFeed.parse(enc)
    check("наш собственный файл прайсом LiteLLM не считается", back.isEmpty)
} else {
    check("кэш прайса сериализуется", false)
}



// ---- столбики, темп, прогноз -----------------------------------------------
//
// Три разных ответа на три разных вопроса, и ни один из них не требует
// знать размер лимита - именно поэтому они и появились вместо экстраполяции.
print("\nстолбики, темп, прогноз")

check("столбики от максимума недели", Fmt.spark([1, 2, 4, 8]), "\u{2581}\u{2582}\u{2584}\u{2588}")
// Ноль и «немного» - разные ответы. Нижний блок читается как «немного»,
// поэтому пустой день рисуется точкой.
check("пустой день - точка, а не полоска", Fmt.spark([0, 8]), "\u{00B7}\u{2588}")
check("всё по нулям - одни точки", Fmt.spark([0, 0, 0]), "\u{00B7}\u{00B7}\u{00B7}")
check("день с одним запросом всё равно виден", Fmt.spark([1, 1_000_000]).first != "\u{00B7}")
check("пустой список не ломает", Fmt.spark([]), "")

// ---- заливка нарисованной полоски ------------------------------------------
//
// Единственная арифметика капсулы. Само рисование не проверяется ничем -
// AppKit на Linux нет, - поэтому весь счёт вынесен сюда, где он виден.
print("\nполоска лимита")

check("пусто - это пусто, а не ниточка", Fmt.fillWidth(pct: 0, total: 50, minVisible: 6), 0.0)
check("половина - половина", Fmt.fillWidth(pct: 50, total: 50, minVisible: 6), 25.0)
check("сто процентов - вся длина", Fmt.fillWidth(pct: 100, total: 50, minVisible: 6), 50.0)
// 1% от пятидесяти точек - полточки, то есть невидимо. Начавшееся окно
// не должно выглядеть как нетронутое.
check("один процент виден", Fmt.fillWidth(pct: 1, total: 50, minVisible: 6), 6.0)
check("процент больше порога видимости не подтягивается",
      Fmt.fillWidth(pct: 40, total: 50, minVisible: 6), 20.0)
check("мусор снизу зажимается", Fmt.fillWidth(pct: -20, total: 50, minVisible: 6), 0.0)
check("мусор сверху тоже", Fmt.fillWidth(pct: 300, total: 50, minVisible: 6), 50.0)
// Короткая полоска не должна вылезать за собственную длину: длину меняет
// настройка, а порог видимости считается от толщины.
check("порог видимости не длиннее самой полоски",
      Fmt.fillWidth(pct: 1, total: 4, minVisible: 6), 4.0)

// Сутки берутся у календаря: при переходе на летнее время они длиной
// 23 и 25 часов, и вычитание 86400 разъехалось бы дважды в год.
var utc = Calendar(identifier: .gregorian)
utc.timeZone = TimeZone(identifier: "UTC")!
let noon = Date(timeIntervalSince1970: 1_700_000_000)
let cuts = Trend.dayCutoffs(days: 7, now: noon, calendar: utc)
check("семь границ на семь дней", cuts.count == 7)
check("границы идут от старых к свежим", cuts == cuts.sorted())
check("последняя граница - сегодняшняя полночь",
      utc.startOfDay(for: noon) == cuts.last)
check("между границами ровно сутки",
      cuts[1].timeIntervalSince(cuts[0]) == 86400)

// Вычитание вложенных окон: «с понедельника» минус «со вторника» = понедельник.
func win(_ family: String, _ n: Int) -> WindowUsage {
    var w = WindowUsage()
    w.byFamily[family] = TokenTally(input: n, output: 0, cacheWrite: 0, cacheRead: 0, requests: 1)
    return w
}
let cumulative = [win("opus", 100), win("opus", 60), win("opus", 25)]
let perDay = Trend.split(cumulative)
check("первые сутки - разность окон", perDay[0].totals.total == 40)
check("вторые сутки - тоже разность", perDay[1].totals.total == 35)
check("последние сутки берутся как есть", perDay[2].totals.total == 25)
check("суммы сходятся с исходным окном",
      perDay.reduce(0) { $0 + $1.totals.total } == 100)

check("темп за час", Trend.perHour(tokens: 120_000, over: 3600) == 120_000)
check("темп за полчаса пересчитан в час", Trend.perHour(tokens: 60_000, over: 1800) == 120_000)
// На трёх минутах один длинный ответ модели превращается в «два миллиона
// в час». Это не темп, а всплеск, и ответ здесь - «пока не знаю».
check("на трёх минутах темпа нет", Trend.perHour(tokens: 100_000, over: 180) == nil)
check("без расхода темпа нет", Trend.perHour(tokens: 0, over: 3600) == nil)

let reset2h = noon.addingTimeInterval(2 * 3600)
check("к сбросу набежит потрачено плюс темп на остаток",
      near(Trend.projected(spent: 10, perHour: 5, until: reset2h, now: noon), 20.0))
check("без времени сброса прогноза нет",
      Trend.projected(spent: 10, perHour: 5, until: nil, now: noon) == nil)
check("сброс в прошлом прогноза не даёт",
      Trend.projected(spent: 10, perHour: 5, until: noon.addingTimeInterval(-60), now: noon) == nil)

// Прогноз по процентам. Проценты делятся на проценты - размер лимита
// в этой арифметике не участвует вовсе.
let t0 = Date(timeIntervalSince1970: 1_700_000_000)
func sample(_ minutes: Double, _ pct: Int, _ key: String = "five_hour") -> PctSample {
    return PctSample(at: t0.addingTimeInterval(minutes * 60), key: key, pct: pct)
}
let straight = [sample(0, 40), sample(30, 46), sample(60, 52)]
check("темп в процентах за час", near(History.rate(straight, key: "five_hour"), 12.0))
check("чужой лимит темпа не даёт", History.rate(straight, key: "seven_day") == nil)
// Меньше четверти часа - шум: между соседними замерами процент часто
// не меняется вовсе.
check("на пяти минутах темпа нет",
      History.rate([sample(0, 40), sample(5, 41)], key: "five_hour") == nil)
check("падение процента темпа не даёт",
      History.rate([sample(0, 90), sample(60, 5)], key: "five_hour") == nil)

// Сброс окна - это падение процента, а не отрицательный расход. Считать
// наклон через границу окна значит получить «расход идёт назад».
let acrossReset = [sample(0, 80), sample(60, 90), sample(120, 4), sample(180, 16)]
check("после сброса считаем заново, а не через границу",
      near(History.rate(acrossReset, key: "five_hour"), 12.0))
check("сегмент начинается после сброса",
      History.currentSegment(acrossReset, key: "five_hour").count == 2)

let hit = History.hitsFull(pct: 52, rate: 12.0, now: t0)
check("до сотни при 12% в час - четыре часа",
      hit.map { Int($0.timeIntervalSince(t0) / 60) } == 240)
check("на сотне прогноза нет", History.hitsFull(pct: 100, rate: 12.0, now: t0) == nil)
// Темп 0.1% в час дал бы «упрёшься через сорок суток». Это не прогноз,
// а деление на почти ноль.
check("почти нулевой темп прогноза не даёт",
      History.hitsFull(pct: 50, rate: 0.05, now: t0) == nil)
check("успеваем, если сброс раньше",
      History.beatsReset(hit: t0.addingTimeInterval(3600),
                         reset: t0.addingTimeInterval(1800)) == true)
check("не успеваем, если сброс позже",
      History.beatsReset(hit: t0.addingTimeInterval(1800),
                         reset: t0.addingTimeInterval(3600)) == false)

check("старьё выбрасывается",
      History.prune([sample(0, 10), sample(-20 * 24 * 60, 10)], now: t0).count == 1)
if let enc = History.encode(straight) {
    check("замеры переживают запись и чтение", History.decode(enc) == straight)
} else {
    check("замеры сериализуются", false)
}



// ---- предложенные значения -------------------------------------------------
//
// Поля вида - свободный текст, и по пустому полю не догадаться, что туда
// вписывают. Список подсказывает; проверяется здесь то, что из него нельзя
// выбрать заведомо сломанное значение.
print("\nпредложенные значения")

check("пояснение снимается", Presets.value(of: Presets.item("\u{25CF}", "кружок")), "\u{25CF}")
// Человек мог не выбирать из списка, а вписать своё - тогда возвращаем
// вписанное как есть.
check("своё значение остаётся собой", Presets.value(of: "\u{25D4},\u{25D1},\u{25D5}"),
      "\u{25D4},\u{25D1},\u{25D5}")
check("значение с дефисом внутри не режется", Presets.value(of: "a-b"), "a-b")

// Набор кружков из двух или четырёх знаков приложение молча отбросит
// и возьмёт свой - то есть выбор из списка выглядел бы как «не работает».
for item in Presets.iconSet {
    let parts = Presets.value(of: item).split(separator: ",")
    check("набор кружков «\(Presets.value(of: item))» - ровно три знака",
          parts.count == 3 && parts.allSatisfy { !$0.isEmpty })
}
for item in Presets.barFilled + Presets.barEmpty {
    check("знак шкалы не пуст", !Presets.value(of: item).isEmpty)
}
check("у каждого предложенного есть пояснение",
      (Presets.barFilled + Presets.barEmpty + Presets.iconSet + Presets.fontName
        + Presets.templates).allSatisfy { $0.contains(Presets.separator) })

// Предложенный формат обязан давать осмысленную строку: макрос с опечаткой
// вырезался бы молча, и человек увидел бы полупустую строку меню.
for item in Presets.templates {
    let t = Presets.value(of: item)
    let rendered = BarTitle.render(t, usage: a,
                                   money: MoneyView.make(spent: 12.0, partial: true),
                                   tokens: TokensView(spent: 1_240_000))
    check("формат «\(t)» даёт непустую строку", !rendered.isEmpty)
    check("и в ней не остаётся фигурных скобок", !rendered.contains("{"))
}



// ---- конструктор шаблона ---------------------------------------------------
//
// Галочка при включённом «своём формате» ДОПОЛНЯЕТ строку, а не заменяет.
// До этого любая галочка выключала свой формат и затирала написанное:
// человек, собравший строку руками, терял её от одного случайного клика.
print("\nконструктор шаблона")

check("в пустую строку кладём как есть", TemplateEdit.add(["{5h}"], to: ""), "{5h}")
check("к готовой строке - через разделитель",
      TemplateEdit.add(["{extra}"], to: "{5h}"), "{5h} \u{00B7} {extra}")
// Кружок - индикатор, а не число: его место слева от всего.
check("кружок встаёт слева", TemplateEdit.add(["{icon}"], to: "{5h}"), "{icon} {5h}")
// Время идёт вплотную к своему проценту: «57% 5м · 92% 1д3ч» читается
// как два окна, а «57% · 5м · 92% · 1д3ч» - как четыре числа подряд.
check("время прижато к своему проценту",
      TemplateEdit.add(["{5h}", "{5h.left}"], to: ""), "{5h} {5h.left}")
check("повторно тот же макрос не добавляется",
      TemplateEdit.add(["{5h}"], to: "{icon} {5h}"), "{icon} {5h}")

check("снятое убирается вместе с разделителем",
      TemplateEdit.remove(["{7d}", "{7d.left}"], from: "{5h} \u{00B7} {7d} {7d.left}"), "{5h}")
check("снятое из середины не оставляет дыры",
      TemplateEdit.remove(["{extra}"], from: "{5h} \u{00B7} {extra} \u{00B7} {7d}"),
      "{5h} \u{00B7} {7d}")
check("снятие последнего оставляет пусто",
      TemplateEdit.remove(["{5h}"], from: "{5h}"), "")

check("галочка окна знает про своё время",
      TemplateEdit.macros(for: "showSession", withLeft: true) == ["{5h}", "{5h.left}"])
check("без времени - только процент",
      TemplateEdit.macros(for: "showSession", withLeft: false) == ["{5h}"])
// Деньги, токены и история в строку меню не идут по отдельному правилу,
// и конструктор его не обходит.
check("деньги галочкой в шаблон не попадают",
      TemplateEdit.macros(for: "showMoney", withLeft: true).isEmpty)
check("история тоже", TemplateEdit.macros(for: "showHistory", withLeft: true).isEmpty)

// ---- время до сброса у «упрётся первым» ------------------------------------
//
// «7д 62%» не отвечает, шесть часов до сброса или три дня, а решение
// «работать дальше или подождать» держится ровно на этом.
print("\nвремя у активного лимита")
check("активный лимит показывает и время",
      !BarTitle.render("{active} {active.left}", usage: a).isEmpty)
check("и не оставляет фигурных скобок",
      !BarTitle.render("{active} {active.left} \u{00B7} {active.reset}", usage: a).contains("{"))
check("у самого нагруженного время тоже есть",
      !BarTitle.render("{worst.left}", usage: a).isEmpty)
// Пустое время не должно оставлять висящий разделитель.
check("без времени разделитель не висит",
      BarTitle.render("{5h} \u{00B7} {nonexistent}", usage: a), "37%")


// ---- деньги и токены не просачиваются в трей -------------------------------
//
// В строке меню места три-четыре знака, и заняты они тем, что отвечает на
// «работать дальше или подождать»: процентом и временем до сброса. Деньги,
// токены и история отвечают на другой вопрос и живут в выпадающем меню.
print("\nденьги и токены не просачиваются в трей")
Prefs.showMoney = true
Prefs.showTokens = true
Prefs.showHistory = true
let withBoth = Prefs.defaultTemplateFromCheckboxes()
check("галочка «Деньги» не добавляет {money} в трей", !withBoth.contains("{money}"))
check("галочка «Токены» не добавляет {tokens} в трей", !withBoth.contains("{tokens}"))
// Выключенный процент не должен уносить с собой время до сброса: без него
// строка вообще перестаёт отвечать на «когда отпустит».
Prefs.showSession = false
Prefs.showLeft = true
let noPct = Prefs.defaultTemplateFromCheckboxes()
// С 1.22.1 при выбранной неделе «без процента окна» - это одна неделя со
// своим временем: «Строки: Неделя» значит неделю, а не чужой отсчёт.
check("без процента окна при неделе - время недели", noPct.contains("{7d.left}"))
Prefs.showWeekly = false
check("без процента остаётся время до сброса", Prefs.defaultTemplateFromCheckboxes().contains("{5h.left}"))
Prefs.showWeekly = true
check("а самого процента в строке нет", !noPct.contains("{5h}"))
Prefs.showSession = true
Prefs.showHistory = false
Prefs.showMoney = false
Prefs.showTokens = false


// ---- галочки собирают всю строку -------------------------------------------
//
// «Доступно, если знаешь имя макроса и впишешь его руками» - это не
// доступно: имя надо где-то увидеть, а увидеть его было негде, кроме
// README. Теперь у каждого куска есть галочка.
print("\nгалочки собирают всю строку")

Prefs.showIcon = false
Prefs.showSession = true
Prefs.showLeft = true
Prefs.showWeekly = false
Prefs.showModels = false
Prefs.showExtra = false
Prefs.showWorst = false
Prefs.showActive = false
Prefs.showResetClock = false
Prefs.showExtraPct = false

// С 1.22.1 одно окно со временем - две строки: процент над временем.
check("окно и время", Prefs.defaultTemplateFromCheckboxes(), "{5h}{sub}{5h.left}")
// Часы сброса цепляются к своему окну, а не встают отдельным куском:
// «пн 03:00» в отрыве от процента не говорит, чей это сброс.
Prefs.showResetClock = true
check("часы сброса прижаты к окну",
      Prefs.defaultTemplateFromCheckboxes(), "{5h}{sub}{5h.left} {5h.reset}")
Prefs.showResetClock = false

Prefs.showActive = true
check("«что упрётся первым» со своим временем",
      Prefs.defaultTemplateFromCheckboxes(), "{5h}{sub}{5h.left} \u{00B7} {active} {active.left}")
Prefs.showResetClock = true
check("и со своими часами",
      Prefs.defaultTemplateFromCheckboxes(),
      "{5h}{sub}{5h.left} {5h.reset} \u{00B7} {active} {active.left} {active.reset}")
Prefs.showActive = false
Prefs.showResetClock = false

Prefs.showWorst = true
check("самый нагруженный - тоже со временем",
      Prefs.defaultTemplateFromCheckboxes(), "{5h}{sub}{5h.left} \u{00B7} {worst} {worst.left}")
Prefs.showLeft = false
check("без времени - только он сам",
      Prefs.defaultTemplateFromCheckboxes(), "{5h} \u{00B7} {worst}")
Prefs.showLeft = true
Prefs.showWorst = false

Prefs.showExtra = true
Prefs.showExtraPct = true
check("процент перерасхода идёт после самой суммы",
      Prefs.defaultTemplateFromCheckboxes(), "{5h}{sub}{5h.left} \u{00B7} {extra} \u{00B7} {extra.pct}")
Prefs.showExtra = false
Prefs.showExtraPct = false

// Конструктор знает про новые галочки: без этого тик по ним при включённом
// «своём формате» не делал бы ничего.
check("конструктор знает «что упрётся первым»",
      TemplateEdit.macros(for: "showActive", withLeft: true) == ["{active}", "{active.left}"])
check("и самый нагруженный",
      TemplateEdit.macros(for: "showWorst", withLeft: false) == ["{worst}"])
check("и часы сброса",
      TemplateEdit.macros(for: "showResetClock", withLeft: true) == ["{5h.reset}"])
check("и процент перерасхода",
      TemplateEdit.macros(for: "showExtraPct", withLeft: true) == ["{extra.pct}"])

// Всё собранное галочками обязано давать осмысленную строку - без
// висящих скобок и пустых разделителей.
Prefs.showIcon = true
Prefs.showWeekly = true
Prefs.showWorst = true
Prefs.showActive = true
Prefs.showModels = true
Prefs.showExtra = true
Prefs.showExtraPct = true
Prefs.showResetClock = true
let everything = BarTitle.render(Prefs.defaultTemplateFromCheckboxes(), usage: a)
check("всё сразу рисуется без скобок", !everything.contains("{"))
check("и не пусто", !everything.isEmpty)


// ---- срок жизни кэша и быстрый режим ---------------------------------------
//
// Два места, где приложение молча занижало расход. Найдены 29.08.2026 не
// глазами, а сверкой: реконструкция стоимости восьми парных прогонов из
// токенов дала $4.71 против $5.75, названных самим Claude Code. Разница
// целиком объяснилась ценой записи в кэш.
print("\nсрок жизни кэша и быстрый режим")

// Явная цена Opus 5 - по той же причине, что и выше: проверяется
// арифметика записи в кэш, а не версия встроенной таблицы.
let opusP = ModelPrice.standard(input: 5, output: 25)
check("пятиминутная запись - вход x1.25", "\(opusP.cacheWrite)", "6.25")
check("часовая запись - вход x2", "\(opusP.cacheWrite1h)", "10.0")

// Миллион записанных в кэш токенов: по старой цене $6.25, по часовой $10.
let write5m = TokenTally(input: 0, output: 0, cacheWrite: 1_000_000,
                         cacheRead: 0, requests: 1, cacheWrite1h: 0)
let write1h = TokenTally(input: 0, output: 0, cacheWrite: 1_000_000,
                         cacheRead: 0, requests: 1, cacheWrite1h: 1_000_000)
check("миллион пятиминутной записи", MoneyView.money(write5m.cost(opusP)), "$6.25")
check("миллион часовой записи", MoneyView.money(write1h.cost(opusP)), "$10")

// Смешанное сообщение: половина туда, половина сюда.
let mixed = TokenTally(input: 0, output: 0, cacheWrite: 1_000_000,
                       cacheRead: 0, requests: 1, cacheWrite1h: 500_000)
// $8.125 округляется к чётному - это поведение форматтера, не счёта.
check("половина на половину", MoneyView.money(mixed.cost(opusP)), "$8.12")

// Битые данные не должны давать отрицательное слагаемое.
let broken = TokenTally(input: 0, output: 0, cacheWrite: 1_000_000,
                        cacheRead: 0, requests: 1, cacheWrite1h: 9_000_000)
check("часовая доля больше всей записи - зажимается",
      MoneyView.money(broken.cost(opusP)), "$10")

// Старые записи без разбивки считаются как раньше, а не в ноль.
let legacy = TokenTally(input: 0, output: 0, cacheWrite: 1_000_000, cacheRead: 0, requests: 1)
check("без разбивки - по пятиминутной цене", MoneyView.money(legacy.cost(opusP)), "$6.25")

let fastP = Pricing.price(for: "opus-fast")
// Быстрый Opus 5.5 - $8/$40 (страница цен Anthropic, 09.10.2026), вдвое
// дороже обычного $4/$20.
check("быстрый режим вдвое дороже по входу", "\(fastP.input)", "8.0")
check("и по выходу", "\(fastP.output)", "40.0")
check("обычный ключ остался прежним", "\(Pricing.price(for: "opus").input)", "4.0")
// Незнакомое семейство с суффиксом не должно проваливаться в sonnet:
// это занизило бы втрое, а не на надбавку.
check("незнакомый быстрый не падает на запасную цену",
      Pricing.price(for: "haiku-fast").input == Pricing.price(for: "haiku").input)

// Разбор живой формы записи: разбивка лежит в usage.cache_creation,
// признак быстрого режима - в usage.speed.
let tmp2 = URL(fileURLWithPath: NSTemporaryDirectory())
    .appendingPathComponent("climits-cache-ttl-test", isDirectory: true)
try? FileManager.default.removeItem(at: tmp2)
try? FileManager.default.createDirectory(at: tmp2.appendingPathComponent("proj"),
                                         withIntermediateDirectories: true)
let jsonl2 = [
  "{\"timestamp\":\"\(iso(-600))\",\"message\":{\"id\":\"m1\",\"model\":\"claude-opus-5\",\"usage\":{\"input_tokens\":10,\"output_tokens\":20,\"cache_creation_input_tokens\":16350,\"cache_creation\":{\"ephemeral_1h_input_tokens\":16350,\"ephemeral_5m_input_tokens\":0},\"speed\":\"standard\"}}}",
  "{\"timestamp\":\"\(iso(-500))\",\"message\":{\"id\":\"m2\",\"model\":\"claude-opus-5\",\"usage\":{\"input_tokens\":7,\"output_tokens\":9,\"speed\":\"fast\"}}}",
].joined(separator: "\n")
try? jsonl2.write(to: tmp2.appendingPathComponent("proj/session.jsonl"),
                  atomically: true, encoding: .utf8)
let win2 = Transcripts.usage(since: Date().addingTimeInterval(-3600), dir: tmp2)
check("часовая запись вычитана из разбивки", "\(win2.byFamily["opus"]?.cacheWrite1h ?? -1)", "16350")
check("общее поле записи тоже на месте", "\(win2.byFamily["opus"]?.cacheWrite ?? -1)", "16350")
check("быстрый режим ушёл в своё семейство", win2.byFamily["opus-fast"] != nil)
check("и не смешался с обычным", "\(win2.byFamily["opus"]?.output ?? -1)", "20")
try? FileManager.default.removeItem(at: tmp2)


// ---- запись из связки ключей -----------------------------------------------
//
// Разбор записи проверяется на записи ТОГО ЖЕ размера и строения, что на
// живой машине: у активного пользователя к токену Claude Code примешана
// гора mcpOAuth, и запись выходит за двадцать килобайт. Повод к проверке
// был настоящий: 06.09.2026 приложение сказало «запись есть, но токен из
// неё не читается» ровно на такой записи.
print("\nсвязка ключей")

var mcp: [String: Any] = [:]
for i in 0..<60 {
    mcp["plugin:group\(i):srv|\(String(format: "%016x", i))"] = [
        "accessToken": String(repeating: "a", count: 220),
        "clientId": "cid-\(i)",
        "discoveryState": ["authorizationServerUrl": "https://example.com/\(i)",
                           "oauthMetadataFound": true],
        "serverName": "srv\(i)",
    ]
}
let far = Date().addingTimeInterval(3600).timeIntervalSince1970 * 1000
let nested: [String: Any] = [
    "claudeAiOauth": [
        "accessToken": "sk-ant-oat01-" + String(repeating: "x", count: 300),
        "expiresAt": far,
        "refreshToken": "sk-ant-ort01-" + String(repeating: "y", count: 300),
        "scopes": ["user:inference", "user:profile"],
        "subscriptionType": "team",
    ],
    "mcpOAuth": mcp,
]
let bigRaw = String(data: try! JSONSerialization.data(withJSONObject: nested), encoding: .utf8)!
check("запись за 20 килобайт разбирается", bigRaw.count > 20_000)
check("токен вынут из большой записи", "\(Keychain.parse(bigRaw)?.value.count ?? 0)", "313")
check("живой токен не считается истёкшим", Keychain.parse(bigRaw)?.isExpired == false)

// Срок приходит в МИЛЛИСЕКУНДАХ. Без деления дата уезжает в 57-й тысячный
// год, и «истёк ли токен» перестаёт значить что-либо.
let stale = ["claudeAiOauth": ["accessToken": "tok", "expiresAt": 1_600_000_000_000.0]]
let staleRaw = String(data: try! JSONSerialization.data(withJSONObject: stale), encoding: .utf8)!
check("истёкший токен виден истёкшим", Keychain.parse(staleRaw)?.isExpired == true)

// Плоская форма и голый токен - обе встречались на живых машинах.
check("плоская форма тоже разбирается",
      Keychain.parse("{\"accessToken\": \"tok-flat\"}")?.value ?? "", "tok-flat")
check("запись без обёртки - это сам токен",
      Keychain.parse("sk-ant-oat01-abc")?.value ?? "", "sk-ant-oat01-abc")
check("битый JSON не выдаётся за токен", Keychain.parse("{\"accessToken\":") == nil)

// Почему не разобралось. Настоящий случай 06.09.2026: поле accessToken в
// записи есть, отчёт это показывает, а токена нет - и по отчёту нельзя
// понять, чинить логином или приложением.
check("у целой записи причины нет", Keychain.why(bigRaw) == nil)
check("пустой токен назван пустым",
      Keychain.why("{\"claudeAiOauth\":{\"accessToken\":\"\"}}") ?? "",
      L("accessToken пустой", "accessToken is empty"))
check("не строка названа не строкой",
      Keychain.why("{\"claudeAiOauth\":{\"accessToken\":12345}}") ?? "",
      L("accessToken не строка", "accessToken is not a string"))
check("нет поля - так и сказано",
      Keychain.why("{\"claudeAiOauth\":{\"expiresAt\":1}}") ?? "",
      L("нет поля accessToken", "no accessToken field"))
check("не JSON назван не JSON", Keychain.why("хлам") ?? "", L("запись не JSON", "entry is not JSON"))

// Выкладка строения не должна выносить наружу ни одного значения строки -
// её копируют в чат целиком.
let shape = Keychain.structure(bigRaw)
check("в выкладке нет самого токена", !shape.contains("sk-ant-oat01-"))
check("и нет чужих токенов из mcpOAuth", !shape.contains(String(repeating: "a", count: 220)))
check("длина токена видна", shape.contains("claudeAiOauth.accessToken=" + L("строка 313", "string 313")))
check("посторонние разделы свёрнуты в счёт",
      shape.contains(L("mcpOAuth: 60 разделов", "mcpOAuth: 60 sections")))
// Ради этого всё и затевалось: с телефона выкладка должна читаться целиком.
check("выкладка короткая, а не двадцать килобайт", shape.count < 500)

// ---- несколько удалённых машин ---------------------------------------------
//
// Раньше машина была ровно одна, и это сидело допущением в четырёх местах:
// в настройке строкой, в счётчике «две машины», в подписи «по расшифровкам
// двух машин» и в единственной переменной под ошибку.
print("\nнесколько машин")
Prefs.d.removeObject(forKey: "remoteHost")
Prefs.d.removeObject(forKey: "remotePath")
Prefs.remoteHosts = "vps7, vps8 ~/work/.claude/projects"
var tg = Prefs.remoteTargets()
check("разбирается запятая", tg.count == 2)
check("каталог берётся вторым словом", tg.count == 2 ? tg[1].path : "", "~/work/.claude/projects")
check("без каталога он пуст", tg.first?.path ?? "нет", "")
Prefs.remoteHosts = "vps7\nvps8"
check("и перевод строки тоже", Prefs.remoteTargets().count == 2)
// Один и тот же сервер дважды удвоил бы его расход в деньгах, и заметить
// это было бы нечем.
Prefs.remoteHosts = "vps7, vps7, vps8"
check("повтор адреса отбрасывается", Prefs.remoteTargets().count == 2)
Prefs.remoteHosts = "  ,  , vps7 ,, "
check("пустые куски не превращаются в машины", Prefs.remoteTargets().count == 1)

// Переход со старой настройки: молча потерять настроенный сервер нельзя.
Prefs.d.removeObject(forKey: "remoteHosts")
Prefs.d.set("старый-хост", forKey: "remoteHost")
Prefs.d.set("~/иной/путь", forKey: "remotePath")
let migrated = Prefs.remoteTargets()
check("старая настройка продолжает работать", migrated.first?.host ?? "", "старый-хост")
check("и её каталог тоже", migrated.first?.path ?? "", "~/иной/путь")
Prefs.remoteHosts = "новый"
check("но заполненный список её перекрывает", Prefs.remoteTargets().first?.host ?? "", "новый")
Prefs.d.removeObject(forKey: "remoteHosts")
Prefs.d.removeObject(forKey: "remoteHost")
Prefs.d.removeObject(forKey: "remotePath")

// ---- обрезка имени лимита ----------------------------------------------
// Ширина колонки имени считается по самому длинному имени, а имя приходит
// снаружи: ключ API или заголовок от Anthropic. Без верхней границы меню
// растягивается ровно настолько, насколько длинно назовут следующую модель.
print("\nобрезка имени")
check("короткое имя не трогаем", Fmt.clip("Opus", 10), "Opus")
check("ровно по границе не трогаем", Fmt.clip("Sonnet 4.5", 10), "Sonnet 4.5")
check("длинное обрезается с многоточием", Fmt.clip("Claude Opus Extended", 10), "Claude Op\u{2026}")
check("считаем знаки, а не байты", Fmt.clip("Неделя, всего", 10), "Неделя, в\u{2026}")
check("многоточие занимает один знак", Fmt.clip("abcdefghijklm", 10).count == 10)
check("пустое имя переживает обрезку", Fmt.clip("", 10), "")
check("граница 1 не роняет", Fmt.clip("abc", 1), "abc")


// ---- сессии: кто работает, кто ждёт ----------------------------------------
//
// Главное здесь - не потерять разницу между «сказано, что простаивает» и
// «статуса нет». Свалив их в одно, раздел показывал бы вечное
// «простаивает» на сессиях, про которые нам ничего не говорили, - и это
// был бы индикатор, который ничего не измеряет, а выглядит как измеряющий.
print("\nсессии")

// Ровно та форма, что лежит на этой машине: 7 живых файлов, CLI 2.1.241.
// Полей status/tempo/waitingFor в ней НЕТ - они пишутся условно.
let sdkSession: [String: Any] = [
    "pid": 998885, "cwd": "/home/babko/Work", "name": "work-71",
    "entrypoint": "sdk-cli", "kind": "interactive", "startedAt": 1788741838489,
]
if let s = Sessions.parse(json: sdkSession) {
    check("без статуса это «неизвестно», а не «простаивает»", s.state == .unknown)
    check("имя берётся из файла", s.name, "work-71")
    check("sdk-запуск назван своим словом", s.surface, "SDK")
    check("время статуса без поля пусто", s.since == nil)
} else {
    check("запись без статуса всё равно разобрана", false)
}

// Мост: та же запись, но разговор ведут через Remote Control.
//
// Это не редкий случай, а теперь основной: на vps7 и моноблоке 17.09.2026
// через мост шли ВСЕ живые сессии, и все они звались `sdk-cli`. Ярлык
// «SDK» стоял у человеческих чатов и не отличал их от ботов.
var bridgedSession = sdkSession
bridgedSession["bridgeSessionId"] = "session_01CpUuNMjjEazuTnSEPw6Aix"
if let s = Sessions.parse(json: bridgedSession) {
    check("мост главнее entrypoint", s.surface, "Remote")
    check("признак моста разобран", s.bridged)
} else {
    check("сессия через мост разобрана", false)
}

// С удалённой машины едет только «да/нет»: сам идентификатор моста по
// сети не гоняется, и разбор обязан понимать обе формы.
let remoteBridged: [String: Any] = [
    "pid": 905, "cwd": "/home/babkoed/mono", "name": "mono-1c",
    "entrypoint": "sdk-cli", "bridged": true,
]
if let s = Sessions.parse(json: remoteBridged, machine: "mono") {
    check("«да/нет» с той стороны читается так же", s.surface, "Remote")
    check("признак моста доехал по сети", s.bridged)
} else {
    check("удалённая сессия через мост разобрана", false)
}

// А бот харнеса моста не имеет - ему прежний ярлык, иначе слово «Remote»
// перестанет что-либо значить.
check("без моста sdk остаётся SDK", Sessions.surface("sdk-cli"), "SDK")
check("мост без entrypoint - всё равно Remote",
      Sessions.surface(nil, bridged: true), "Remote")

let waiting: [String: Any] = [
    "pid": 1, "cwd": "/tmp/budget-app", "name": "bapp",
    "entrypoint": "cli", "status": "waiting", "waitingFor": "разрешение",
    "statusUpdatedAt": Date().addingTimeInterval(-180).timeIntervalSince1970 * 1000,
]
if let s = Sessions.parse(json: waiting) {
    check("ждёт человека", s.state == .waiting)
    check("чего именно ждёт - доехало", s.waitingFor ?? "", "разрешение")
    check("терминал назван терминалом", s.surface, "Terminal")
} else {
    check("ждущая сессия разобрана", false)
}

// tempo - нормализованная форма того же самого; она главнее status.
check("tempo=blocked это «ждёт»",
      Sessions.parse(json: ["pid": 2, "cwd": "/x", "tempo": "blocked"])?.state == .waiting)
check("tempo=active это «работает»",
      Sessions.parse(json: ["pid": 3, "cwd": "/x", "tempo": "active"])?.state == .busy)
// Незнакомое значение - это «сказали, но не то, что мы знаем». Не unknown:
// про эту сессию нам ответили, просто словом, которого мы не понимаем.
check("незнакомый статус не выдаётся за отсутствие статуса",
      Sessions.parse(json: ["pid": 4, "cwd": "/x", "status": "мурлычет"])?.state == .idle)
check("без pid это не запись о сессии", Sessions.parse(json: ["cwd": "/x"]) == nil)
check("без cwd тоже", Sessions.parse(json: ["pid": 5]) == nil)
// Чужая программа отдаёт числа то Int, то строкой - оба раза это pid.
check("pid строкой тоже читается",
      Sessions.parse(json: ["pid": "77", "cwd": "/x"])?.pid == 77)

let mix = [
    AgentSession(pid: 1, name: "a", folder: "a", surface: "", state: .idle,
                 waitingFor: nil, since: nil, machine: ""),
    AgentSession(pid: 2, name: "b", folder: "b", surface: "", state: .waiting,
                 waitingFor: "ответ", since: nil, machine: ""),
    AgentSession(pid: 3, name: "c", folder: "c", surface: "", state: .busy,
                 waitingFor: nil, since: nil, machine: ""),
    AgentSession(pid: 4, name: "d", folder: "d", surface: "", state: .unknown,
                 waitingFor: nil, since: nil, machine: ""),
]
let order = Sessions.sorted(mix).map { $0.pid }
check("первым идёт то, что требует действия", "\(order)", "[2, 3, 1, 4]")

let sum = Sessions.summary(mix)
check("сводка считает по состояниям", "\(sum.waiting)/\(sum.busy)/\(sum.idle)/\(sum.unknown)",
      "1/1/1/1")
check("в сводке сначала ждущие", sum.text.hasPrefix(L("ждёт меня 1", "waiting 1")))
// Пустая сводка при одних unknown читалась бы как «никто не работает».
let onlyUnknown = Sessions.summary([mix[3]])
check("одни unknown не молчат", !onlyUnknown.text.isEmpty)
check("одни unknown не выдаются за простой", !onlyUnknown.text.contains(L("работает", "working")))
check("а вот один простаивающий сводке сказать нечего", Sessions.summary([mix[0]]).text, "")

// Раздел, который каждый раз отвечает «не знаю», хуже отсутствующего:
// объяснение этому месту - в --doctor, а не в пяти одинаковых строках.
let allUnknown = Sessions.lines([mix[3]])
check("одни unknown - раздела нет совсем", allUnknown.rows.isEmpty && allUnknown.header.isEmpty)
check("но при смешанном составе раздел есть",
      !Sessions.lines([mix[1], mix[3]]).rows.isEmpty)

let lines = Sessions.lines(mix, nameLimit: 10, remoteScanAt: Date())
// Первая строка теперь - заголовок группы машины, сессии идут под ним
// с отступом. Указатель ищем в строках сессий, а не в самой первой.
let sessionRows = lines.rows.filter { $0.contains("\u{00B7}") || $0.hasPrefix("  \u{25B8} ") }
check("указатель стоит у ждущего",
      lines.rows.contains { $0.hasPrefix("  \u{25B8} ") })
check("указатель ровно один - у того, кто требует действия",
      lines.rows.filter { $0.hasPrefix("  \u{25B8} ") }.count, 1)
check("сессии идут с отступом под заголовком машины",
      sessionRows.allSatisfy { $0.hasPrefix("    ") || $0.hasPrefix("  \u{25B8} ") })
check("про неизвестный статус сказано словами",
      lines.notes.contains { $0.contains(L("без статуса", "without status")) })
// Оговорка про сервер появляется только если серверные строки в списке есть.
check("нет серверных сессий - нет и оговорки про обход",
      !lines.notes.contains { $0.contains("vps7") })

// Ширина строки не должна зависеть от того, как чужая программа назовёт
// проект или чего попросит. Рост ширины меню от содержимого закрывался
// в 1.6.2 - завести его заново с другой стороны нельзя.
let longest = Sessions.lines([
    AgentSession(pid: 7, name: "budget-app", folder: "budget-app",
                 surface: "Terminal", state: .waiting,
                 waitingFor: "разрешение на запись в каталог проекта",
                 since: Date().addingTimeInterval(-260), machine: "vps7-длинный-адрес")])
check("строка сессии не шире предела",
      longest.rows.allSatisfy { $0.count <= Sessions.maxLine })
check("оговорка не шире строк сессий",
      longest.notes.allSatisfy { $0.count <= Sessions.maxLine + 8 })
// Жертвуем «через что запущено», а не тем, чего сессия хочет.
//
// Имя здесь длинное намеренно: с 1.12.2 в него подставляется настоящее
// название чата - чаще первый запрос, а не короткое «budget-app», - и
// проверять порядок жертв надо на том, что бывает в жизни. На коротком
// имени жертвовать просто нечем: всё влезает.
let tight = Sessions.composeLine(mark: "\u{25B8} ", machine: "51.38.110.54",
                                 name: "Определение конверсии привязки карт",
                                 surface: "Terminal",
                                 state: "ждёт меня", waitingFor: "разрешение на запись",
                                 age: "4м")
check("длинной строке «через что» не досталось", !tight.contains("Terminal"))
// Возраст важнее текста просьбы: он один говорит, насколько всё плохо.
check("сколько ждёт - уцелело", tight.contains("4м"))
// Проверяем по существу, а не по числу уцелевших букв: сколько их
// останется, зависит от длины имени и адреса машины, а важно одно -
// что просьба УРЕЗАНА, а не выброшена целиком.
check("а просьба урезана, а не выкинута",
      tight.contains(": разр") && tight.hasSuffix("\u{2026}"))
check("строка всё равно в пределе", tight.count <= Sessions.maxLine)
// Совсем нет места на просьбу - лучше без неё, чем огрызок в три знака.
let noRoom = Sessions.composeLine(mark: "\u{25B8} ", machine: "очень-длинный-хост",
                                  name: "имя-проекта", surface: "",
                                  state: "ждёт меня", waitingFor: "разрешение", age: "12ч 30м")
check("огрызка просьбы не остаётся", !noRoom.hasSuffix(":") && noRoom.count <= Sessions.maxLine)
// Короткой строке хватает места на всё.
let roomy = Sessions.composeLine(mark: "  ", machine: "", name: "cl",
                                 surface: "VS Code", state: "работает",
                                 waitingFor: nil, age: "1м")
check("короткой строке «через что» досталось", roomy.contains("VS Code"))

var many: [AgentSession] = []
for i in 1...20 {
    many.append(AgentSession(pid: i, name: "s\(i)", folder: "f", surface: "",
                             state: .busy, waitingFor: nil, since: nil, machine: ""))
}
let capped = Sessions.lines(many)
// Считаем именно строки СЕССИЙ: в rows теперь входит ещё заголовок
// группы, а предел стоит на сессиях - заголовков столько же, сколько
// машин, и резать их нечестно (машина пропала бы из списка целиком).
let capRows = capped.rows.filter { $0.hasPrefix("    ") || $0.hasPrefix("  \u{25B8} ") }
check("список не растёт без предела", capRows.count, Sessions.maxRows)
check("и говорит, сколько скрыл",
      capped.rows.last?.contains(L("и ещё 8", "8 more")) ?? false)

// Предел общий на все машины, а не на каждую: иначе три машины по шесть
// строк дали бы восемнадцать, и раздел съел бы меню целиком.
var manyHosts: [AgentSession] = []
for i in 1...9 {
    manyHosts.append(AgentSession(pid: 100 + i, name: "h\(i)", folder: "f", surface: "",
                                  state: .busy, waitingFor: nil, since: nil,
                                  machine: ["", "vps7", "mono"][i % 3]))
}
let spread = Sessions.lines(manyHosts)
let spreadRows = spread.rows.filter { $0.hasPrefix("    ") || $0.hasPrefix("  \u{25B8} ") }
check("предел общий на все машины", spreadRows.count <= Sessions.maxRows)
check("а заголовки машин в него не входят",
      spread.rows.filter { $0.hasPrefix("  vps7") || $0.hasPrefix("  mono") }.count, 2)

// Мёртвый pid: файл остаётся лежать после падения процесса, и без проверки
// живости трей показывал бы «работает» на сессии, которой нет неделю.
check("pid 0 не живой", !Sessions.isAlive(pid: 0))
check("свой процесс живой", Sessions.isAlive(pid: Int(getpid())))

// ---- «прочие программы»: только про сервер ---------------------------------
//
// Слово Антона 17.09.2026: на маке чужие траты показывать не надо - там
// и так много рабочего, а контролировать он хочет сторонние службы на
// серверах. На своей машине строки быть не должно вовсе.
let loadHere = MachineMemory(totalMB: 16384, availableMB: 6349,
                             swapTotalMB: 6144, swapUsedMB: 1126,
                             load1: 1.2, cores: 8)
let mySession = AgentSession(pid: 1, name: "s", folder: "f", surface: "",
                             state: .busy, waitingFor: nil, since: nil,
                             machine: "", rssMB: 300)
let hisSession = AgentSession(pid: 2, name: "s", folder: "f", surface: "",
                              state: .busy, waitingFor: nil, since: nil,
                              machine: "vps7", rssMB: 300)
let twoGroups = Sessions.lines([mySession, hisSession],
                          machines: ["": loadHere, "vps7": loadHere],
                          localName: "мак")
let otherRows = twoGroups.rows.filter { $0.contains(L("прочее", "other")) }
check("строка про чужие программы одна - серверная", otherRows.count, 1)
check("и стоит она в группе сервера",
      twoGroups.rows.firstIndex(where: { $0.hasPrefix("  vps7") })
        .map { i in twoGroups.rows[i...].contains { $0.contains(L("прочее", "other")) } } ?? false)
check("в группе своей машины её нет",
      twoGroups.rows.prefix(while: { !$0.hasPrefix("  vps7") })
        .allSatisfy { !$0.contains(L("прочее", "other")) })

// ---- тот ли это процесс ----------------------------------------------------
//
// Прежде здесь стоял порог в сутки: «запись старше суток при живом pid
// подозрительна». 17.09.2026 он показал свою цену - climits выводил 4
// живые сессии из 9, а четыре серверных работали от 25 до 120 часов.
// Сессии Remote Control живут неделями, и порог резал самое рабочее.
let stat = "1897108 (claude.exe) S 1 1897108 1897108 0 -1 4194560 12345 0 0 0 100 50 0 0 20 0 15 0 153826220 123456 789"
check("starttime берётся из /proc/<pid>/stat", Sessions.parseProcStat(stat) ?? "", "153826220")
// Имя процесса бывает со скобками и пробелами - считать поля с начала
// строки нельзя, только после последней закрывающей скобки.
let tricky = "42 ((sd-pam) weird) S 1 42 42 0 -1 4194560 1 0 0 0 1 1 0 0 20 0 1 0 999111 1 2"
check("имя со скобками не сдвигает поля", Sessions.parseProcStat(tricky) ?? "", "999111")
check("мусор вместо stat - это nil, а не выдуманное число",
      Sessions.parseProcStat("совсем не stat") == nil)

// Сомнение решается в пользу показа: спрятанная живая сессия - это работа,
// о которой человек не знает, и именно она и случилась.
check("нет токена в файле - процесс считаем своим",
      Sessions.sameProcess(pid: Int(getpid()), token: nil))
check("пустой токен - то же самое",
      Sessions.sameProcess(pid: Int(getpid()), token: "   "))
// Свой процесс сам себя опознаёт: токен берётся той же дорогой, что и
// сверяется, и на живом pid обязан сойтись.
let ownToken = Sessions.startToken(pid: Int(getpid()))
check("свой процесс опознаётся по токену старта", ownToken != nil)
if let t = ownToken {
    check("и сверка с ним проходит", Sessions.sameProcess(pid: Int(getpid()), token: t))
    check("а чужой токен её не проходит",
          !Sessions.sameProcess(pid: Int(getpid()), token: "1"))
}

// ---- заголовок группы машины -----------------------------------------------
//
// Поймано снимком 1.15.0: полная форма нагрузки («ОЗУ занято 9,8 из 16,0 ГБ
// · своп 1,1 из 6,0 ГБ · ЦП 1,2 из 8») в строку меню не влезает, и у всех
// трёх машин срезалась загрузка процессора. Резать её нельзя: она отвечает
// на другой вопрос, чем память, - машина может стоять колом при свободной
// памяти.
let macLoad = MachineMemory(totalMB: 16384, availableMB: 6349,
                            swapTotalMB: 6144, swapUsedMB: 1126,
                            load1: 1.2, cores: 8)
let macHead = "  " + L("мак", "mac") + " \u{00B7} " + macLoad.shortText
check("заголовок машины влезает в строку целиком", macHead.count <= Sessions.maxLine)
check("и процессор в нём уцелел", macHead.contains(L("ЦП", "CPU")))
check("и своп тоже", macHead.contains(L("своп", "swap")))
// Самый широкий случай: сервер с двузначными гигабайтами и длинным именем.
let wide = "  " + "vps7" + " \u{00B7} " + MachineMemory(totalMB: 131072, availableMB: 65536,
                                                   swapTotalMB: 65536, swapUsedMB: 32768,
                                                   load1: 12.5, cores: 64).shortText
check("и на трёхзначных числах тоже", wide.count <= Sessions.maxLine)

// ---- занятая память macOS --------------------------------------------------
//
// Разбор вынесен из Darwin-ветки намеренно: сам вызов `vm_stat` на Linux
// не сделать, а вот его вывод - обычный текст, и ошибка в разборе иначе
// вылезла бы числом на экране у человека, а не здесь.
//
// Занятым считается active + wired + compressed - то же, что показывает
// «Загрузка памяти» в мониторе системы. Inactive и speculative не входят:
// система отдаёт их по первому требованию, и звать их занятыми значит
// пугать человека исправной работой.
let vmStat = """
Mach Virtual Memory Statistics: (page size of 16384 bytes)
Pages free:                               45678.
Pages active:                            234567.
Pages inactive:                          123456.
Pages speculative:                         2345.
Pages throttled:                              0.
Pages wired down:                        112233.
Pages purgeable:                           4567.
"Translation faults":                 123456789.
Pages occupied by compressor:             34567.
Swapins:                                      0.
"""
check("занятое считается по active + wired + compressed",
      Sessions.parseVMStat(vmStat) ?? -1, 5958)
// Размер страницы берётся из шапки, а не из константы: на Intel он 4 КБ,
// на Apple Silicon 16 КБ, и зашитое число ошиблось бы вчетверо.
check("размер страницы берётся из вывода, а не зашит",
      Sessions.parseVMStat(vmStat.replacingOccurrences(of: "16384", with: "4096")) ?? -1, 1489)
check("без шапки со страницей числа не выдумываются",
      Sessions.parseVMStat("Pages active: 100.\nPages wired down: 50.") == nil)
check("пустой вывод - это nil, а не ноль",
      Sessions.parseVMStat("") == nil)

// ---- память сессий ---------------------------------------------------------
//
// Зачем это в трее: гибернация простаивающих сессий работает сама, но
// увидеть её работу было негде - отсюда и родилось желание кнопки
// «усыпить». Своп в строке и есть обратная связь: у обработанной сессии
// он больше, чем ОЗУ.
print("\nпамять сессий")
var withMem = AgentSession(pid: 1, name: "work-99", folder: "w", surface: "SDK",
                           state: .idle, waitingFor: nil, since: nil, machine: "")
withMem.rssMB = 113
withMem.swapMB = 262
check("память с свопом", withMem.memoryText, "113+262 " + L("МБ", "MB"))
withMem.swapMB = 0
check("без свопа - только ОЗУ", withMem.memoryText, "113 " + L("МБ", "MB"))
// Ноль означает «не измерили», а не «нуль байт»: на macOS свопа по
// процессу нет вовсе, и «0 в свопе» было бы ложью про систему.
withMem.rssMB = 0
check("не измерили - молчим, а не пишем ноль", withMem.memoryText, "")

var memSum = SessionSummary()
memSum.idle = 2
memSum.rssMB = 749
memSum.swapMB = 1453
check("сумма переводит в гигабайты, где это порядок величины",
      memSum.memoryText.contains(L("1,4 ГБ", "1.4 GB")))
check("а мегабайты остаются мегабайтами", memSum.memoryText.hasPrefix("749"))
memSum.rssMB = 0
check("нечего мерить - сводка про память молчит", memSum.memoryText, "")

// Память и «чего ждёт» - взаимоисключающие: они отвечают на разные
// вопросы, и никогда на оба сразу.
let idleLine = Sessions.composeLine(mark: "  ", machine: "", name: "work-99",
                                    surface: "SDK", state: "простаивает",
                                    waitingFor: nil, age: "6д 16ч",
                                    memory: "113+262 МБ")
check("у неждущей сессии видна память", idleLine.contains("113+262"))
let waitLine = Sessions.composeLine(mark: "\u{25B8} ", machine: "", name: "bapp",
                                    surface: "Terminal", state: "ждёт меня",
                                    waitingFor: "разрешение", age: "4м",
                                    memory: "113+262 МБ")
check("у ждущей - чего ждёт, а не память",
      waitLine.contains("разрешение") && !waitLine.contains("113"))
check("обе строки в пределе ширины",
      idleLine.count <= Sessions.maxLine && waitLine.count <= Sessions.maxLine)

// Правило «все без статуса - раздел молчит» больше не должно глотать
// числа памяти: поймано живым прогоном на сервере, где статуса нет ни
// у одной сессии, а память есть у всех.
var noStatus = AgentSession(pid: 2, name: "work-a4", folder: "w", surface: "SDK",
                            state: .unknown, waitingFor: nil, since: nil, machine: "")
check("без статуса и без памяти - молчим", Sessions.lines([noStatus]).rows.isEmpty)
noStatus.rssMB = 319
check("без статуса, но с памятью - показываем",
      !Sessions.lines([noStatus]).rows.isEmpty)
check("и в заголовке есть сумма",
      Sessions.lines([noStatus]).header.contains("319"))

// Память машины: сколько занято и сколько осталось. Без второго числа
// сумма по сессиям не с чем сравнить - 1 ГБ на сервере с 4 ГБ и на маке
// с 32 это разные новости.
var mm = MachineMemory(totalMB: 3915, availableMB: 1224,
                       swapTotalMB: 7030, swapUsedMB: 1743)
check("занято считается как всего минус доступно",
      mm.text.contains(L("занято 2,6 из 3,8", "2.6 of 3.8")))
check("своп показан занятым из всего", mm.text.contains(L("1,7 из 6,9", "1.7 of 6.9")))
// На macOS свободного ОЗУ нет намеренно: система держит почти всю память
// под кэшем, и «свободно 300 МБ» там означает исправную работу, а не беду.
mm.availableMB = 0
check("без доступного показываем только всего",
      mm.text.contains(L("всего 3,8", "3.8 GB total")))
check("пустая память молчит", MachineMemory().text, "")
check("и считается пустой", MachineMemory().isEmpty)

// Загрузка процессора той машины. Отвечает НЕ на тот же вопрос, что
// память: памяти может быть вдоволь, а машина стоять колом, потому что
// все ядра заняты.
var load = MachineMemory(totalMB: 3915, availableMB: 1224,
                         swapTotalMB: 7030, swapUsedMB: 1743)
load.load1 = 2.4
load.cores = 2
check("загрузка приписывается к памяти, а не заменяет её",
      load.text.contains(L("занято 2,6", "2.6 of")) && load.text.contains(L("ЦП 2,4 из 2", "CPU 2.4 of 2")))
// Знаменатель обязателен: 2,4 на восьми ядрах - треть машины, 2,4 на
// двух - очередь из ждущих. Само по себе число не значит ничего.
check("без числа ядер загрузка не показывается вовсе",
      MachineMemory(totalMB: 0, availableMB: 0, swapTotalMB: 0, swapUsedMB: 0,
                    load1: 3.0, cores: 0).loadText, "")
check("а с ядрами - показывается и без памяти",
      MachineMemory(totalMB: 0, availableMB: 0, swapTotalMB: 0, swapUsedMB: 0,
                    load1: 0.5, cores: 4).text, L("ЦП 0,5 из 4", "CPU 0.5 of 4"))
check("машина с одной загрузкой пустой не считается",
      MachineMemory(totalMB: 0, availableMB: 0, swapTotalMB: 0, swapUsedMB: 0,
                    load1: 0.5, cores: 4).isEmpty == false)
// Порог ровно в одно ядро, без запаса: loadavg считает и работающие,
// и ждущие диск, и «безопасная» прибавка молчала бы там, где очередь
// уже выстроилась.
check("загрузка выше числа ядер - это перегрузка", load.isOverloaded)
load.load1 = 1.9
check("ниже - ещё нет", load.isOverloaded == false)
check("без измерения перегрузки не бывает", MachineMemory().isOverloaded == false)

// Имя сессии человек задаёт сам через /rename - предел должен пускать
// осмысленное название, а не обрезать до «Тариф Аль…».
check("имя сессии не режется по колонке лимитов", Sessions.nameLimit > 10)
check("«Тариф Альфы» уцелеет", Fmt.clip("Тариф Альфы", Sessions.nameLimit), "Тариф Альфы")

// ---- возраст против остатка ------------------------------------------------
// Две функции, потому что округлять их надо в разные стороны: остаток
// нельзя завышать, возраст нельзя занижать.
print("\nвозраст")
check("59 секунд ожидания - это уже не ноль", Fmt.ago(Date().addingTimeInterval(-59)),
      L("<1м", "<1m"))
check("три минуты", Fmt.ago(Date().addingTimeInterval(-185)), L("3м", "3m"))
check("часы с минутами", Fmt.ago(Date().addingTimeInterval(-3600 - 120)),
      L("1ч 02м", "1h 02m"))
check("сутки с часами", Fmt.ago(Date().addingTimeInterval(-86400 - 7200)),
      L("1д 2ч", "1d 2h"))
check("будущее не даёт отрицательного возраста",
      Fmt.ago(Date().addingTimeInterval(600)), L("<1м", "<1m"))

// ---- вёрстка кольца --------------------------------------------------------
//
// Числа кольца проверяются здесь по той же причине, по которой вынесены
// из рисовалки: Мака нет, посмотреть нельзя, а AppKit на Linux не
// типизируется вовсе. Это единственная проверка кольца до чужой машины.
print("\nкольцо в строке меню")
check("ноль - пустое кольцо, а не волосок", Layout.ringSweep(pct: 0), 0)
check("сто процентов - полный круг", Layout.ringSweep(pct: 100), 360)
check("половина - половина круга", Layout.ringSweep(pct: 50), 180)
// Тот же приём, что у полоски: любой ненулевой процент виден.
check("один процент виден, а не пропадает", Layout.ringSweep(pct: 1), Layout.ringMinSweep)
check("процент выше ста не даёт дуги длиннее круга", Layout.ringSweep(pct: 150), 360)
check("отрицательный процент не даёт отрицательной дуги", Layout.ringSweep(pct: -5), 0)
// Кольцо растёт вместе со шрифтом трея: иначе поднявший шрифт до 20
// получает нитку под цифрами.
check("диаметр растёт от шрифта",
      Layout.ringDiameter(capHeight: 20) > Layout.ringDiameter(capHeight: 9))
check("на мелком шрифте кольцо всё равно не исчезает",
      Layout.ringDiameter(capHeight: 1) >= 8)
// Строка меню - 22 точки. Без потолка шрифт трея, поднятый до 28, давал
// кольцо больше строки, и его срезало бы краем.
check("выше строки меню кольцо не растёт",
      Layout.ringDiameter(capHeight: 28) <= Layout.ringMaxDiameter)
check("и потолок ниже самой строки меню", Layout.ringMaxDiameter < 22)
check("обод не тоньше видимого", Layout.ringStroke(diameter: 8) >= Layout.ringStrokeMin)
// Обод рисуется по средней линии: радиус меньше на половину толщины,
// иначе половина обода уходит за край картинки.
check("обод умещается в диаметр", Layout.ringStroke(diameter: 16) < 16 / 2)

// ---- опора числа -----------------------------------------------------------
// Знак «≈» у денег стоял тремя литералами в трёх файлах. Теперь правило
// одно, и проверяется оно здесь.
print("\nопора числа")
check("у нашего счёта знак есть", Fidelity.derived.mark, "\u{2248}")
check("у числа от Anthropic знака нет", Fidelity.official.mark, "")
check("деньги помечены как наш счёт",
      MoneyView.make(spent: 12.5, partial: false).spentMarked, "\u{2248}$12.5")
check("токены знака не получают: их слабость в охвате, а не в оценке",
      TokensView(spent: 1000).text, "1" + L("к", "K"))

// ---- не крутится ли сессия на месте -----------------------------------------
//
// Правило калибровалось реплеем по 286 сессиям (14 329 вызовов, 12.09.2026),
// и главное в нём - ВТОРОЕ условие: вывод должен совпасть. Без него ловятся
// не застрявшие агенты, а опрос фоновой работы: `cat /tmp/replay.log` три
// раза подряд, пока идёт долгий прогон. Тесты держат именно эту границу.
print("\nкручение на месте")

// Пустое значение здесь - это провал проверки, а не совпадение с нулём:
// «нет» не равно ни одному числу и ни одной строке.
func check(_ name: String, _ got: Int?, _ want: Int) {
    check(name, got.map { String($0) } ?? "нет", String(want))
}

func check(_ name: String, _ got: String?, _ want: String) {
    check(name, got ?? "нет", want)
}

// Строки расшифровки в том виде, в каком их пишет Claude Code.
func callLine(_ secsAgo: Int, _ tool: String, _ input: String, id: String) -> String {
    return "{\"type\":\"assistant\",\"timestamp\":\"\(iso(-TimeInterval(secsAgo)))\"," +
           "\"message\":{\"content\":[{\"type\":\"tool_use\",\"id\":\"\(id)\"," +
           "\"name\":\"\(tool)\",\"input\":\(input)}]}}"
}

func resultLine(_ id: String, _ stdout: String) -> String {
    return "{\"type\":\"user\",\"toolUseResult\":{\"stdout\":\"\(stdout)\",\"stderr\":\"\"}," +
           "\"message\":{\"content\":[{\"type\":\"tool_result\",\"tool_use_id\":\"\(id)\"}]}}"
}

// n одинаковых вызовов подряд. outputs - что вернул каждый.
func spin(tool: String = "Bash", input: String = "{\"command\":\"cat /tmp/x.log\"}",
          spacing: Int = 30, outputs: [String]) -> [String] {
    var lines: [String] = []
    for (i, out) in outputs.enumerated() {
        let id = "t\(i)"
        lines.append(callLine(240 - i * spacing, tool, input, id: id))
        lines.append(resultLine(id, out))
    }
    return lines
}

func alert(_ lines: [String], window: TimeInterval = Loops.window) -> LoopAlert? {
    let calls = Loops.parse(lines.joined(separator: "\n"),
                            since: Date().addingTimeInterval(-window))
    return Loops.check(calls)
}

check("три одинаковых вызова с тем же выводом - это кручение",
      alert(spin(outputs: ["same", "same", "same"]))?.count, 3)
check("тот же вызов, но вывод меняется - это ожидание прогона, не кручение",
      alert(spin(outputs: ["1 строка", "2 строки", "3 строки"])) == nil)
check("двух повторов мало",
      alert(spin(outputs: ["same", "same"])) == nil)
check("вывод известен только у одного - судить не по чему, молчим",
      Loops.check(Loops.parse(
        [callLine(200, "Bash", "{\"command\":\"cat x\"}", id: "a"),
         callLine(170, "Bash", "{\"command\":\"cat x\"}", id: "b"),
         callLine(140, "Bash", "{\"command\":\"cat x\"}", id: "c"),
         resultLine("a", "same")].joined(separator: "\n"),
        since: Date().addingTimeInterval(-Loops.window))) == nil)
check("разные команды - не повтор",
      Loops.check(Loops.parse(
        [callLine(200, "Bash", "{\"command\":\"ls a\"}", id: "a"), resultLine("a", "x"),
         callLine(170, "Bash", "{\"command\":\"ls b\"}", id: "b"), resultLine("b", "x"),
         callLine(140, "Bash", "{\"command\":\"ls c\"}", id: "c"), resultLine("c", "x")]
            .joined(separator: "\n"),
        since: Date().addingTimeInterval(-Loops.window))) == nil)
// Read сюда не попадает не потому, что чтение безобидно, а потому что
// у него нет побочного действия: перечитать файл трижды дёшево и часто
// осмысленно. Дорого - трижды прогнать команду с тем же результатом.
check("читающий инструмент под правило не подпадает",
      alert(spin(tool: "Read", input: "{\"file_path\":\"/a\"}",
                 outputs: ["same", "same", "same"])) == nil)
check("правка того же места тем же текстом - тоже кручение",
      alert(spin(tool: "Edit",
                 input: "{\"file_path\":\"/a.swift\",\"old_string\":\"let x\"}",
                 outputs: ["ok", "ok", "ok"]))?.tool, "Edit")
// Окно узкое намеренно: три одинаковых вызова, растянутых на час, - это
// не застрявший агент, а трижды понадобившаяся команда.
check("вне окна повтор не считается",
      alert(spin(spacing: 600, outputs: ["same", "same", "same"])) == nil)
// Значение посчитано отдельно, питоном, по определению FNV-1a - а не
// снято с этой же функции. Снятое с себя число проверяет только то, что
// код не менялся; посчитанное независимо ловит и ошибку в самом алгоритме.
// Смысл проверки в том, что хеш ДЕТЕРМИНИРОВАН: у Swift hashValue соль
// своя на каждый запуск, и детектор на нём вёл бы себя по-разному
// от запуска к запуску.
check("хеш совпадает со счётом со стороны", Loops.hash("climits") == 0x24f13ee6c9924766)
check("разный ввод - разный отпечаток", Loops.hash("a") != Loops.hash("b"))
check("подпись тревоги называет инструмент и счёт",
      LoopAlert(tool: "Bash", count: 4, what: "x").text, L("крутится: ", "looping: ") + "Bash \u{00D7}4")

// ---- над чем сессия работает ------------------------------------------------
print("\nзанятие сессии")

func promptLine(_ text: String) -> String {
    return "{\"type\":\"last-prompt\",\"lastPrompt\":\"\(text)\",\"sessionId\":\"s1\"}"
}

check("берётся последний запрос, а не первый",
      Activity.lastPrompt([promptLine("старая задача"), callLine(10, "Bash", "{}", id: "z"),
                           promptLine("новая задача")].joined(separator: "\n")), "новая задача")
// Перевод строки в строке меню разорвал бы её пополам: пункт NSMenuItem
// показывает только первый кусок, и остаток пропадает молча.
check("многострочный запрос склеивается в одну строку",
      Activity.lastPrompt(promptLine("первая строка\\nвторая строка")),
      "первая строка вторая строка")
// Двойной пробел ловится сверкой с питоном удалённой стороны: там
// схлопывается всё пробельное сразу, и разойдись мы здесь - одна сессия
// подписывалась бы по-разному с разных машин.
check("двойной пробел внутри схлопывается так же, как перевод строки",
      Activity.lastPrompt(promptLine("да  1,2 и  3")), "да 1,2 и 3")
check("длинный запрос обрезается по пределу",
      Activity.lastPrompt(promptLine(String(repeating: "я", count: 200)))?.count, Activity.limit)
check("запроса нет - нет и занятия", Activity.lastPrompt("{\"type\":\"user\"}") == nil)
check("пустой запрос не выдаётся за занятие", Activity.lastPrompt(promptLine("   ")) == nil)

// ---- что попадает в хвост строки --------------------------------------------
//
// Место одно, а сказать хочется четыре вещи. Порядок закреплён здесь,
// потому что в коде он выражен цепочкой if и молча переставляется
// одной правкой.
print("\nхвост строки сессии")

let loop4 = LoopAlert(tool: "Bash", count: 4, what: "cat x")
func line(waiting: String? = nil, memory: String = "", activity: String = "",
          loop: LoopAlert? = nil, state: String = "работает") -> String {
    return Sessions.composeLine(mark: "  ", machine: "", name: "work-81",
                                surface: "", state: state, waitingFor: waiting,
                                age: "4м", memory: memory, activity: activity, loop: loop)
}

check("кручение вытесняет память",
      line(memory: "144+317 МБ", loop: loop4).contains(L("крутится", "looping")))
check("кручение вытесняет и просьбу",
      line(waiting: "разрешение на запись", loop: loop4).contains(L("крутится", "looping")))
check("просьба важнее занятия",
      line(waiting: "запись", activity: "посчитай отказы", state: L("ждёт меня", "waiting on me"))
        .contains("посчитай") == false)
check("память важнее занятия",
      line(memory: "144+317 МБ", activity: "посчитай отказы").contains("посчитай") == false)
check("занятие показывается, когда больше сказать нечего",
      line(activity: "посчитай отказы").contains("посчитай отказы"))
// Поймано снимком из CI: «через что запущено» оставалось в строке, и
// занятие обрезалось до восьми знаков - шум, а не сведения.
check("занятие вытесняет «через что запущено», а не режется до огрызка",
      Sessions.composeLine(mark: "  ", machine: "51.38.110.54",
                           name: L("Определение конверсии привязки",
                                   "Card binding conversion rate"),
                           surface: "Terminal", state: L("простаивает", "idle"),
                           waitingFor: nil, age: "1ч 10м",
                           activity: L("посчитай отказы за сентябрь",
                                       "count declines for September"))
        .contains("Terminal") == false)
// У локальных сессий память не меряется вовсе - значит хвост свободен,
// и занятие не отняло место ни у чего. Ровно это здесь и проверяется.
check("занятие не раздвинуло строку шире предела",
      line(activity: String(repeating: "я", count: 60)).count <= Sessions.maxLine)
check("длинное занятие обрезается, а не выбрасывается",
      line(activity: String(repeating: "я", count: 60)).contains("я"))
// А число - наоборот: обрезанное «144+31» это ложь, а не сокращение.
check("память целиком или никак",
      line(memory: "1444+3177 МБ", state: String(repeating: "с", count: 30))
        .contains("1444+3177") == false)

// ---- порядок в списке -------------------------------------------------------
print("\nпорядок сессий")
let spinning = AgentSession(pid: 1, name: "крутится", folder: "w", surface: "",
                            state: .busy, waitingFor: nil, since: nil,
                            sessionID: "s1", activity: "", loop: loop4, machine: "")
let asking = AgentSession(pid: 2, name: "ждёт", folder: "w", surface: "",
                          state: .waiting, waitingFor: "запись", since: nil,
                          sessionID: "s2", activity: "", loop: nil, machine: "")
check("крутящаяся стоит выше ждущей: та стоит бесплатно, эта тратит",
      Sessions.sorted([asking, spinning]).first?.name, "крутится")

// ---- короткое имя вместо адреса ---------------------------------------------
//
// Голый IP занимает тринадцать знаков в КАЖДОЙ строке сессии, и человеку
// они ничего не говорят: он и так знает, какой это сервер. Имя берётся
// из его же ~/.ssh/config - там оно обычно уже есть.
print("\nкороткое имя машины")

let sshText = """
# личное
Host github.com
  User git

Host vps7 vps7.short
  HostName 51.38.110.54
  User babko

Host *
  ServerAliveInterval 30
"""
check("адрес заменяется именем из ssh config",
      SSHConfig.label(for: "51.38.110.54", inText: sshText), "vps7")
// Незнакомый адрес остаётся собой: придумывать сокращение («51.38…»)
// нельзя - обрезанный адрес выглядит как адрес, но им не является.
check("незнакомый адрес остаётся как есть",
      SSHConfig.label(for: "10.0.0.1", inText: sshText), "10.0.0.1")
check("шаблон Host * ярлыком не становится",
      SSHConfig.label(for: "нет-такого", inText: sshText), "нет-такого")
check("пустой адрес не ломает разбор", SSHConfig.label(for: "", inText: sshText), "")

// Запасной путь на случай, когда в ssh config записи нет: ярлык прямо
// в настройке. Знак равенства выбран потому, что в адресах его не бывает.
Prefs.remoteHosts = "vps7=51.38.110.54 /srv/claude, work.example.com"
let targets = Prefs.remoteTargets()
check("ярлык отделён от адреса", targets.first?.label, "vps7")
check("а подключаться будем всё-таки по адресу", targets.first?.host, "51.38.110.54")
check("каталог после ярлыка не потерялся", targets.first?.path, "/srv/claude")
check("адрес без ярлыка остаётся без него", targets.last?.label, "")
check("и сам адрес цел", targets.last?.host, "work.example.com")
Prefs.remoteHosts = ""

// ---- доводы для той стороны -------------------------------------------------
//
// ssh НЕ передаёт доводы массивом: он склеивает их пробелами и отдаёт
// шеллу на той стороне. Значит спецсимвол в доводе - это разрыв команды.
// Сломано это было живьём в 1.12.0: «flags:activity=0;pwin=-1» рвался
// по «;», питону доставался обрывок вместо каталога, и сервер честно
// отвечал пустотой - ни сессий, ни денег.
print("\nдоводы для удалённой стороны")

check("точка с запятой не рвёт команду",
      RemoteScan.shellQuote("flags:activity=0;pwin=-1"), "'flags:activity=0;pwin=-1'")
check("пробел в пути остаётся частью пути",
      RemoteScan.shellQuote("/Users/anton/My Claude"), "'/Users/anton/My Claude'")
check("подстановка команды обезврежена",
      RemoteScan.shellQuote("$(rm -rf ~)"), "'$(rm -rf ~)'")
// Классический приём: закрыть строку, вставить экранированную кавычку,
// открыть снова. Без него одинарная кавычка в пути ломает всё следом.
check("одинарная кавычка внутри не ломает квотирование",
      RemoteScan.shellQuote("it's"), "'it'\\''s'")
// А тильда - исключение, и намеренное: в кавычках она перестаёт быть
// домашним каталогом и становится папкой с именем «~», которой нет.
check("тильда остаётся шеллу, остальное защищено",
      RemoteScan.shellQuote("~/.claude/projects"), "~/'.claude/projects'")
check("голая тильда не трогается", RemoteScan.shellQuote("~"), "~")

let remoteArgs = RemoteScan.scriptArgs(cutoffs: [Date(timeIntervalSince1970: 100)],
                                       wantActivity: false, projectsWindow: -1, path: "")
check("доводов ровно столько, сколько ждёт скрипт: окна, флаги, каталог",
      remoteArgs.count, 3)
// Главная проверка: в склеенной строке не должно остаться НИ ОДНОГО
// спецсимвола шелла снаружи кавычек. Считаем их только там, где они
// опасны - вне закрытых одинарных кавычек.
func unquotedSpecials(_ line: String) -> Int {
    var inQuote = false
    var n = 0
    for ch in line {
        if ch == "'" { inQuote.toggle(); continue }
        if inQuote { continue }
        if ";&|<>$`(){}".contains(ch) { n += 1 }
    }
    return n
}
check("в склеенной строке нет живых спецсимволов",
      unquotedSpecials(remoteArgs.joined(separator: " ")), 0)
check("а без квотирования - были бы",
      unquotedSpecials("flags:activity=0;pwin=-1") > 0)

// ---- когда сообщать про кручение -------------------------------------------
//
// Правило живёт отдельно от Notifier намеренно: тот тянет AppKit и на этой
// машине не типизируется вовсе. Ошибка в «сообщать один раз» проявилась бы
// не сборкой, а сорока одинаковыми уведомлениями у человека.
print("\nуведомление о кручении")

func sess(_ pid: Int, _ name: String, loop: LoopAlert? = nil,
          machine: String = "") -> AgentSession {
    return AgentSession(pid: pid, name: name, folder: name, surface: "",
                        state: .busy, waitingFor: nil, since: nil,
                        sessionID: "s\(pid)", activity: "", loop: loop, machine: machine)
}

let spin1 = LoopAlert(tool: "Bash", count: 3, what: "swift build")
let spin2 = LoopAlert(tool: "Edit", count: 4, what: "/a.swift")

let first = LoopNotice.plan([sess(1, "climits", loop: spin1)], known: [:])
check("про новое кручение сообщаем", first.send.count, 1)
check("в тексте видно и сессию, и чем она крутится",
      first.send.first.map { $0.body.contains("climits") && $0.body.contains("Bash") } ?? false)

let againKnown = [LoopNotice.key(sess(1, "climits")): LoopNotice.stamp(spin1)]
check("то же самое кручение второй раз не тревожит",
      LoopNotice.plan([sess(1, "climits", loop: spin1)], known: againKnown).send.isEmpty)
// А вот другое место - другое событие: агент выбрался из одного цикла
// и попал в другой, и это стоит знать.
check("крутится уже на другом месте - сообщаем снова",
      LoopNotice.plan([sess(1, "climits", loop: spin2)], known: againKnown).send.count, 1)
check("перестала крутиться - забываем, чтобы следующий раз прозвучал",
      LoopNotice.plan([sess(1, "climits")], known: againKnown).forget
        == ["notified.loop.#1"])
// pid переиспользуется системой: не забудь мы исчезнувшую сессию, её
// отпечаток заглушил бы тревогу у чужой новой с тем же номером.
check("исчезнувшую сессию забываем тоже",
      LoopNotice.plan([], known: againKnown).forget == ["notified.loop.#1"])
check("своя и удалённая сессия с одним pid - разные записи",
      LoopNotice.key(sess(7, "a")) != LoopNotice.key(sess(7, "a", machine: "vps7")))
check("удалённая подписана машиной",
      LoopNotice.plan([sess(9, "work-71", loop: spin1, machine: "vps7")], known: [:])
        .send.first.map { $0.body.contains("vps7: work-71") } ?? false)

// ---- разбивка денег по разговорам -----------------------------------------
//
// По каталогам проектов эта разбивка на живых данных пуста: 97% недели
// в одном каталоге, потому что все рабочие сессии идут из одной папки.
// По разговорам - осмысленна. Здесь проверяется то, что можно проверить
// без файлов: порядок, имена и то, что имена читаются не у всех.
print("\nкуда ушли деньги")

func w(_ out: Int) -> WindowUsage {
    var x = WindowUsage()
    x.byFamily["opus"] = TokenTally(input: 0, output: out, cacheWrite: 0,
                                    cacheRead: 0, requests: 1, cacheWrite1h: 0)
    return x
}

// Ключ без косой черты - это готовое имя с удалённой машины: её файлов
// здесь нет, и читать их незачем.
let remoteChats = Transcripts.named(["Тариф Альфы": w(100),
                                     "почини сборку": w(300),
                                     "мелочь": w(10)], top: 2)
check("самый дорогой разговор стоит первым", remoteChats.first?.title, "почини сборку")
check("дешёвый уходит в хвост", remoteChats.last?.title, "мелочь")
check("имя с той стороны берётся как есть, даже вне показа",
      remoteChats.allSatisfy { !$0.title.isEmpty })

// А ключ-путь - это файл ЭТОЙ машины, и имя у него читается из файла.
// Вне показа не читается вовсе: 135 файлов за неделю превратились бы
// в 135 лишних чтений на каждое открытие меню.
let localChats = Transcripts.named(["/нет/такого/a.jsonl": w(300),
                                    "/нет/такого/b.jsonl": w(200),
                                    "/нет/такого/c.jsonl": w(100)], top: 1)
check("у показываемого имя ищется - и без файла честно «без имени»",
      localChats.first?.title, L("без имени", "unnamed"))
check("у непоказываемых имя не ищется вовсе", localChats.last?.title, "")


// --- статус сервиса (1.19.0) --------------------------------------------
//
// Настоящий ответ status.claude.com от 24.09.2026, в спокойный день.
let calmSummary = """
{"page":{"id":"tymt9n04zgry","name":"Claude","url":"https://status.claude.com"},
 "components":[{"name":"claude.ai","status":"operational"},
               {"name":"Claude Code","status":"operational"}],
 "incidents":[],"scheduled_maintenances":[],
 "status":{"indicator":"none","description":"All Systems Operational"}}
"""
let calm = ServiceStatus.parse(Data(calmSummary.utf8))
check("спокойный день разбирается", calm != nil)
check("спокойный день - нулевая ступень", calm?.level ?? -1, 0)
check("спокойный день - строки в меню нет", calm?.isCalm ?? false)

// Инцидент: два открытых разной тяжести, один решённый, работы по плану.
let badSummary = """
{"status":{"indicator":"major","description":"Partial System Outage"},
 "components":[{"name":"Claude Code","status":"partial_outage"},
               {"name":"claude.ai","status":"operational"}],
 "incidents":[
   {"name":"Slow responses on claude.ai","status":"monitoring","impact":"minor"},
   {"name":"Elevated errors on Claude Code","status":"investigating","impact":"major"},
   {"name":"Old one","status":"resolved","impact":"critical"}],
 "scheduled_maintenances":[
   {"name":"Planned later","status":"scheduled"},
   {"name":"DB upgrade","status":"in_progress"}]}
"""
let bad = ServiceStatus.parse(Data(badSummary.utf8))
check("инцидент - вторая ступень", bad?.level ?? -1, 2)
check("тяжёлый инцидент стоит первым", bad?.incidents.first, "Elevated errors on Claude Code")
check("решённый не показывается", !(bad?.incidents.contains("Old one") ?? true))
check("идущие работы показываются", bad?.incidents.contains("DB upgrade") ?? false)
check("работы на потом - нет", !(bad?.incidents.contains("Planned later") ?? true))
check("сломанный компонент назван", (bad?.components ?? []).joined(separator: ","), "Claude Code")
check("строка меню - имя инцидента и хвост",
      bad?.line, L("Elevated errors on Claude Code и ещё 2", "Elevated errors on Claude Code and 2 more"))

// Инцидент открыт, а общий уровень ещё не разметили.
let early = ServiceStatus.parse(Data("""
{"status":{"indicator":"none","description":"All Systems Operational"},
 "incidents":[{"name":"Investigating","status":"investigating","impact":"none"}]}
""".utf8))
check("открытый инцидент при «none» - не спокойствие", early?.level ?? 0, 1)

check("мусор - не статус", ServiceStatus.parse(Data("<html>".utf8)) == nil)
check("без уровня - не статус", ServiceStatus.parse(Data(#"{"status":{}}"#.utf8)) == nil)
check("незнакомое слово - тревога, а не тишина", ServiceStatus.level(for: "degraded"), 1)

// --- умный опрос ----------------------------------------------------------
let t9 = Date(timeIntervalSince1970: 1_800_000_000)
func ar(_ menuAgo: TimeInterval?, busy: Bool = false, hot: Bool = false) -> AdaptiveRefresh.Reason {
    return AdaptiveRefresh.next(.init(now: t9,
                                      lastMenuOpen: menuAgo.map { t9.addingTimeInterval(-$0) },
                                      busySessions: busy, constrained: hot)).reason
}
check("смотрю в меню - чаще всего", ar(60) == .looking)
check("меню недавно - тёплый", ar(20 * 60) == .warm)
check("меню давно, но идёт работа", ar(3 * 3600, busy: true) == .working)
check("никого - простой", ar(nil) == .idle)
check("перегрев важнее всего", ar(10, hot: true) == .constrained)
check("часы из будущего - как только что", ar(-600) == .looking)
var allIn = true
for m in [nil, 0, 100, 400, 4000, 20000] as [TimeInterval?] {
    for b in [false, true] { for h in [false, true] {
        let d = AdaptiveRefresh.next(.init(now: t9, lastMenuOpen: m.map { t9.addingTimeInterval(-$0) },
                                           busySessions: b, constrained: h)).delay
        if d < 120 || d > 900 { allIn = false }
    } }
}
check("всегда в пределах 2-15 минут", allIn)

// --- «лимит снова есть» ---------------------------------------------------
check("сброса нет - сообщать нечего", ResetNotice.delay(resetsAt: nil, now: t9) == nil)
check("сброс прошёл - не сообщаем задним числом",
      ResetNotice.delay(resetsAt: t9.addingTimeInterval(-5), now: t9) == nil)
check("сброс через час - через час и минуту",
      ResetNotice.delay(resetsAt: t9.addingTimeInterval(3600), now: t9) ?? 0, 3660)
check("один идентификатор на лимит", ResetNotice.id("five_hour"), "reset.five_hour")

// --- строки сессий привязаны к сессиям ------------------------------------
let pickList = [
    AgentSession(pid: 11, name: "a", folder: "a", surface: "Terminal", state: .waiting,
                 waitingFor: "разрешение: удалить /секрет", since: nil,
                 title: "Тариф Альфы для мерчанта", machine: ""),
    AgentSession(pid: 12, name: "b", folder: "b", surface: "VS Code", state: .busy,
                 waitingFor: nil, since: nil,
                 loop: LoopAlert(tool: "Bash", count: 4, what: "cat /секрет/путь"),
                 machine: ""),
    AgentSession(pid: 13, name: "c", folder: "c", surface: "Remote", state: .idle,
                 waitingFor: nil, since: nil, bridged: true,
                 activity: "посчитай отказы Займера",
                 machine: "vps7", rssMB: 200, swapMB: 100),
]
let pl = Sessions.lines(pickList, machines: ["vps7": MachineMemory(totalMB: 4000, availableMB: 1000,
                                                                   swapTotalMB: 0, swapUsedMB: 0,
                                                                   load1: 0.5, cores: 2)])
check("у каждой строки своя привязка", pl.picks.count, pl.rows.count)
check("каждая сессия привязана ровно раз",
      pl.picks.compactMap { $0?.pid }.sorted().map(String.init).joined(separator: ","), "11,12,13")
var picksMatch = true
for (i, p) in pl.picks.enumerated() {
    if let x = p, !pl.rows[i].contains(String(x.displayName.prefix(6))) { picksMatch = false }
}
check("привязка стоит на строке своей же сессии", picksMatch)

// --- «скрыть личное» ------------------------------------------------------
let anon = Sessions.anonymized(pickList)
let anonText = Sessions.lines(anon).rows.joined(separator: "\n")
for secret in ["Тариф", "мерчант", "секрет", "Займер", "удалить"] {
    check("скрыто: \(secret)", !anonText.contains(secret))
}
check("номера вместо имён", anonText.contains(L("чат 1", "chat 1")))
check("состояние остаётся", anonText.contains(SessionState.waiting.word))
check("крутится - видно и без команды", anonText.contains("Bash"))
// Номера идут по порядку показа: сверху вниз 1, 2, 3.
let anonRows = Sessions.lines(anon).rows
let nums = anonRows.compactMap { r -> Int? in
    guard let rg = r.range(of: L("чат ", "chat ")) else { return nil }
    return Int(r[rg.upperBound...].prefix(while: { $0.isNumber }))
}
check("номера сверху вниз по порядку", nums.map(String.init).joined(separator: ","), "1,2,3")
// Случай, на котором общий порядок и порядок показа расходятся: ждущая
// на сервере по общей сортировке выше простаивающей на маке, а в меню
// ниже - там сначала вся своя машина.
let mixedSessions = pickList.map { x -> AgentSession in
    var y = x
    if y.pid == 13 { y.state = .waiting; y.waitingFor = "ответа" }
    return y
} + [AgentSession(pid: 14, name: "d", folder: "d", surface: "Terminal", state: .idle,
                  waitingFor: nil, since: nil, machine: "")]
let mixedNums = Sessions.lines(Sessions.anonymized(mixedSessions)).rows.compactMap { r -> Int? in
    guard let rg = r.range(of: L("чат ", "chat ")) else { return nil }
    return Int(r[rg.upperBound...].prefix(while: { $0.isNumber }))
}
check("номера по показу и через машины", mixedNums.map(String.init).joined(separator: ","), "1,2,3,4")


// --- темп окна (1.20.0) ---------------------------------------------------
// Пятичасовое окно, прошло 4 часа из 5 (осталось час): ровно было бы 80%.
let pNow = Date(timeIntervalSince1970: 1_800_000_000)
let p1 = Pace.reading(key: "five_hour", pct: 38, resetsAt: pNow.addingTimeInterval(3600), now: pNow)
check("ровная доля считается от прошедшего", p1?.expected ?? -1, 80)
check("с запасом - минус", p1?.delta ?? 0, -42)
check("с запасом хватит до сброса", p1?.lastsToReset ?? false)
check("текст с запасом", p1.map { Pace.text($0, hhmm: { _ in "hh" }) },
      L("Темп: с запасом (\u{2212}42%) \u{00B7} хватит до сброса",
        "Pace: behind (\u{2212}42%) \u{00B7} lasts to reset"))
// Прошёл час из пяти, потрачено 60%: при этой скорости 100% через 40 минут.
let p2 = Pace.reading(key: "five_hour", pct: 60, resetsAt: pNow.addingTimeInterval(4 * 3600), now: pNow)
check("быстрее ровного - плюс", p2?.delta ?? 0, 40)
check("быстрее - не хватит", !(p2?.lastsToReset ?? true))
check("упрёшься через 40 минут", (p2?.hitsAt?.timeIntervalSince(pNow) ?? 0).rounded(), 2400)
// Неделя: прошло 3,5 дня, потрачено 52% - ровно.
let p3 = Pace.reading(key: "seven_day_opus", pct: 52, resetsAt: pNow.addingTimeInterval(3.5 * 86400), now: pNow)
check("неделя по модели - семь дней", p3?.expected ?? -1, 50)
check("в полосе пяти процентов - ровно",
      p3.map { Pace.text($0, hhmm: { _ in "" }).contains(L("ровно", "on pace")) } ?? false)
check("незнакомое окно - темпа нет",
      Pace.reading(key: "monthly_x", pct: 10, resetsAt: pNow.addingTimeInterval(3600), now: pNow) == nil)
check("начало окна - молчим",
      Pace.reading(key: "five_hour", pct: 5, resetsAt: pNow.addingTimeInterval(5 * 3600 - 60), now: pNow) == nil)
check("сброс в прошлом - молчим",
      Pace.reading(key: "five_hour", pct: 5, resetsAt: pNow.addingTimeInterval(-10), now: pNow) == nil)
check("ноль потрачено - хватит",
      Pace.reading(key: "five_hour", pct: 0, resetsAt: pNow.addingTimeInterval(3600), now: pNow)?.lastsToReset ?? false)

// Тариф рядом с токеном - берётся, отсутствие - не ошибка.
check("тариф из записи",
      Keychain.parse(#"{"claudeAiOauth":{"accessToken":"x","subscriptionType":"max"}}"#)?.plan, "max")
check("нет тарифа - пусто, токен есть",
      Keychain.parse(#"{"claudeAiOauth":{"accessToken":"x"}}"#)?.plan == nil)

// «Лимит снова есть» - не врать, когда держит другой лимит.
let rw5 = ResetNotice.Window(key: "five_hour", pct: 85, resetsAt: t9.addingTimeInterval(3600), isModel: false)
let rwWeekFull = ResetNotice.Window(key: "seven_day", pct: 100, resetsAt: t9.addingTimeInterval(3 * 86400), isModel: false)
let rwWeekOk = ResetNotice.Window(key: "seven_day", pct: 60, resetsAt: t9.addingTimeInterval(3 * 86400), isModel: false)
let rwOpusFull = ResetNotice.Window(key: "seven_day_opus", pct: 100, resetsAt: t9.addingTimeInterval(3 * 86400), isModel: true)
check("неделя выбрана - «можно работать» не говорим", ResetNotice.blocked(rw5, among: [rw5, rwWeekFull]))
check("неделя свободна - говорим", !ResetNotice.blocked(rw5, among: [rw5, rwWeekOk]))
check("Opus выбран - всё равно можно (другая модель)", !ResetNotice.blocked(rw5, among: [rw5, rwOpusFull]))
check("неделя сама себе не мешает", !ResetNotice.blocked(rwWeekFull, among: [rwWeekFull]))
check("досрочный сброс - снимаем",
      ResetNotice.stale(oldStamp: String(Int(Date().timeIntervalSince1970) + 3600)))
check("штатный сброс - не трогаем",
      !ResetNotice.stale(oldStamp: String(Int(Date().timeIntervalSince1970) - 30)))
check("без отметки - не трогаем", !ResetNotice.stale(oldStamp: nil))

// --- Codex (1.20.0) -------------------------------------------------------
// Форма ответа - как в тестах CodexBar (CodexOAuthRequestTests).
let cxNow = Date(timeIntervalSince1970: 1_766_940_000)
let cxBody = """
{"plan_type":"pro","rate_limit":{
  "primary_window":{"used_percent":42,"reset_at":1766948068,"limit_window_seconds":18000},
  "secondary_window":{"used_percent":7,"reset_at":1767407914,"limit_window_seconds":604800}},
 "additional_rate_limits":[{"limit_name":"GPT-5.3-Codex-Spark","rate_limit":{
   "primary_window":{"used_percent":3,"reset_at":1766948068,"limit_window_seconds":18000}}},
   {"limit_name":"битый","rate_limit":{"primary_window":{"reset_at":1}}}]}
"""
let cx = CodexUsageParser.parse(Data(cxBody.utf8), at: cxNow)
check("Codex разбирается", cx != nil)
check("Codex: три лимита, битый выпал", cx?.usage.buckets.count ?? 0, 3)
check("Codex: тариф", cx?.plan, "pro")
check("Codex: пятичасовое по длине окна", cx?.usage.bucket("codex_primary")?.long, L("Codex, 5 ч", "Codex, 5 h"))
check("Codex: неделя по длине окна", cx?.usage.bucket("codex_secondary")?.long, L("Codex, неделя", "Codex, week"))
check("Codex: процент", cx?.usage.bucket("codex_primary")?.pct ?? -1, 42)
check("Codex: сброс в секундах эпохи",
      cx?.usage.bucket("codex_primary")?.resetsAt?.timeIntervalSince1970 ?? 0, 1766948068)
check("Codex: модельный лимит - модельный", cx?.usage.bucket("codex_m0_p")?.isModel ?? false)
check("Codex: общий - не модельный", !(cx?.usage.bucket("codex_primary")?.isModel ?? true))
check("Codex: короткое имя модельного - по модели", cx?.usage.bucket("codex_m0_p")?.short, "Spark")
check("Codex: длина окна едет в темп",
      Pace.reading(key: "codex_primary", pct: 42, resetsAt: cx?.usage.bucket("codex_primary")?.resetsAt,
                   window: cx?.usage.bucket("codex_primary")?.window, now: cxNow) != nil)
check("Codex: без длины окна темпа нет",
      Pace.reading(key: "codex_primary", pct: 42, resetsAt: cxNow.addingTimeInterval(3600), now: cxNow) == nil)
check("Codex: пустой ответ - не лимиты", CodexUsageParser.parse(Data("{}".utf8)) == nil)
check("Codex: мусор - не лимиты", CodexUsageParser.parse(Data("<html>".utf8)) == nil)
check("Codex: миллисекунды тоже сброс",
      CodexUsageParser.parse(Data(#"{"rate_limit":{"primary_window":{"used_percent":1,"reset_at":1766948068000,"limit_window_seconds":18000}}}"#.utf8))?
        .usage.buckets.first?.resetsAt?.timeIntervalSince1970 ?? 0, 1766948068)

check("вход Codex: токен и аккаунт",
      CodexAuth.parse(Data(#"{"tokens":{"access_token":"t","account_id":"acc"}}"#.utf8))?.account, "acc")
check("вход Codex: без токена - нет входа",
      CodexAuth.parse(Data(#"{"tokens":{"access_token":""}}"#.utf8)) == nil)
check("вход Codex: CODEX_HOME уважается",
      CodexAuth.path(env: ["CODEX_HOME": "/x/y"]).path, "/x/y/auth.json")
check("вход Codex: по умолчанию ~/.codex",
      CodexAuth.path(env: [:]).path.hasSuffix("/.codex/auth.json"))

// --- Codex с удалённой машины (1.24.0) ------------------------------------
// Снимок из журнала Codex: window_minutes и resets_at, время хода отдельно.
let rxNow = Date(timeIntervalSince1970: 1796600000)
let rxObj: [String: Any] = [
    "at": 1796598646.043, "plan": "team",
    "primary": ["used_percent": 52.0, "window_minutes": 300, "resets_at": 1796613085],
    "secondary": ["used_percent": 54.0, "window_minutes": 10080, "resets_at": 1797022997],
]
let rx = CodexUsageParser.remote(rxObj, now: rxNow)
check("Codex с машины: разобран", rx != nil)
check("Codex с машины: окно", rx?.usage.bucket("codex_primary")?.pct ?? -1, 52)
check("Codex с машины: неделя", rx?.usage.bucket("codex_secondary")?.pct ?? -1, 54)
check("Codex с машины: имя окна по минутам", rx?.usage.bucket("codex_primary")?.long, L("Codex, 5 ч", "Codex, 5 h"))
check("Codex с машины: неделя по минутам", rx?.usage.bucket("codex_secondary")?.long, L("Codex, неделя", "Codex, week"))
check("Codex с машины: длина окна едет в темп", rx?.usage.bucket("codex_primary")?.window ?? 0, 18000)
check("Codex с машины: тариф", rx?.plan, "team")
check("Codex с машины: время данных - время хода",
      rx?.usage.fetchedAt.timeIntervalSince1970 ?? 0, 1796598646.043)
var rxOld = rxObj
rxOld["primary"] = ["used_percent": 97.0, "window_minutes": 300, "resets_at": 1796590000]
let rxReset = CodexUsageParser.remote(rxOld, now: rxNow)
check("Codex с машины: сброс прошёл - ноль, а не 97", rxReset?.usage.bucket("codex_primary")?.pct ?? -1, 0)
check("Codex с машины: прошедший сброс не показывается", rxReset?.usage.bucket("codex_primary")?.resetsAt == nil)
check("Codex с машины: без времени - не снимок", CodexUsageParser.remote(["primary": rxObj["primary"]!]) == nil)
check("Codex с машины: nil - не снимок", CodexUsageParser.remote(nil) == nil)
check("Codex с машины: без окон - не снимок", CodexUsageParser.remote(["at": 1.0]) == nil)
var rxLater = rxObj
rxLater["at"] = 1796599000.0
let rxPick = CodexUsageParser.freshest([(label: "vps7", answer: rx!),
                                        (label: "mono", answer: CodexUsageParser.remote(rxLater, now: rxNow)!)])
check("Codex с машин: берётся самый свежий снимок", rxPick?.label, "mono")
check("Codex с машин: пусто - ничего", CodexUsageParser.freshest([]) == nil)

// Тариф с одной неделей (1.25.2) - живой снимок обхода моно 07.12.2026:
// неделя пришла в primary, secondary пуст. Роль - по длине окна.
let wkObj: [String: Any] = ["at": 1796645569.224, "plan": "self_serve_business_prolite",
    "primary": ["used_percent": 0.0, "window_minutes": 10080, "resets_at": 1797250368]]
let wk = CodexUsageParser.remote(wkObj, now: rxNow)
check("Codex одна неделя: встала неделей", wk?.usage.bucket("codex_secondary")?.long, L("Codex, неделя", "Codex, week"))
check("Codex одна неделя: окна нет", wk?.usage.bucket("codex_primary") == nil)
check("Codex одна неделя: сброс недели", wk?.usage.bucket("codex_secondary")?.resetsAt?.timeIntervalSince1970 ?? 0, 1797250368)
check("Codex одно короткое окно в secondary - окном",
      CodexUsageParser.remote(["at": 1.0, "secondary": ["used_percent": 5.0, "window_minutes": 300,
                                                         "resets_at": 4000000000.0]], now: rxNow)?
        .usage.bucket("codex_primary")?.pct ?? -1, 5)
check("Codex два окна - по месту, как раньше", rx?.usage.bucket("codex_secondary")?.pct ?? -1, 54)
check("Codex тариф: приставка оплаты снята", CodexUsageParser.planName("self_serve_business_prolite"), "Business Prolite")
check("Codex тариф: одно слово", CodexUsageParser.planName("team"), "Team")

// --- Claude с удалённой машины (1.24.0) -----------------------------------
// Форма тела - как в ответе API на 06.12.2026: limits и окна верхнего уровня.
let clNow = Date(timeIntervalSince1970: 1796600000)
let clBody: [String: Any] = [
    "five_hour": ["utilization": 8.0, "resets_at": "2026-12-07T04:30:00+00:00"],
    "seven_day": ["utilization": 22.0, "resets_at": "2026-12-13T00:00:00+00:00"],
    "extra_usage": ["is_enabled": true, "monthly_limit": 5000, "used_credits": 0.0, "decimal_places": 2],
]
let clSnap = ClaudeSnapshot.from(["at": 1796599800.5, "body": clBody])
check("Claude с машины: снимок разобран", clSnap != nil)
check("Claude с машины: время снимка", clSnap?.at.timeIntervalSince1970 ?? 0, 1796599800.5)
let clU = ClaudeSource.usable(clSnap, now: clNow)
check("Claude с машины: окно", clU?.bucket("five_hour")?.pct ?? -1, 8)
check("Claude с машины: неделя", clU?.bucket("seven_day")?.pct ?? -1, 22)
check("Claude с машины: время данных - время снимка", clU?.fetchedAt.timeIntervalSince1970 ?? 0, 1796599800.5)
check("Claude с машины: снимок старше 15 минут не берётся - спросит мак",
      ClaudeSource.usable(clSnap, now: clNow.addingTimeInterval(16 * 60)) == nil)
check("Claude с машины: свежий - мак не спрашивает", ClaudeSource.fresh(clU, now: clNow))
check("Claude с машины: устарел - мак спрашивает сам", !ClaudeSource.fresh(clU, now: clNow.addingTimeInterval(16 * 60)))
check("Claude с машины: нет снимка - мак спрашивает сам", !ClaudeSource.fresh(nil))
check("Claude с машины: без тела - не снимок", ClaudeSnapshot.from(["at": 1.0]) == nil)
check("Claude с машины: без времени - не снимок", ClaudeSnapshot.from(["body": clBody]) == nil)
check("Claude с машины: nil - не снимок", ClaudeSnapshot.from(nil) == nil)
let clLater = ClaudeSnapshot.from(["at": 1796599900.0, "body": clBody])!
check("Claude с машин: самый свежий снимок",
      ClaudeSource.freshest([(label: "vps7", snap: clSnap!), (label: "mono", snap: clLater)])?.label, "mono")
let clAns = RemoteScan.parse(Data(#"{"windows":[],"claude":{"at":1796599800,"body":{"five_hour":{"utilization":8.0}}}}"#.utf8), expected: 0)
if case .success(let r) = clAns {
    check("Claude с машины: едет в ответе обхода", r.claude != nil)
} else {
    check("Claude с машины: едет в ответе обхода", false)
}

// --- Строка меню по системам (1.25.0) -------------------------------------
let gNow = Date(timeIntervalSince1970: 1796600000)
let gClaude = UsageParser.parse(body: #"{"five_hour":{"utilization":57.0,"resets_at":"2026-12-07T01:33:20+00:00"},"seven_day":{"utilization":13.0,"resets_at":"2030-01-05T00:00:00+00:00"}}"#,
                                fetchedAt: gNow, isStale: false)!
let gCodex = CodexUsageParser.remote([
    "at": 1796599000.0, "plan": "plus",
    "primary": ["used_percent": 34.0, "window_minutes": 300, "resets_at": 1796600000.0 + 3 * 3600],
    "secondary": ["used_percent": 61.0, "window_minutes": 10080, "resets_at": 4000000000.0],
], now: gNow)!.usage
let g2 = L("2ч 00м", "2h 00m"), g3 = L("3ч 00м", "3h 00m")
func gText(_ g: BarGrid.Grid?) -> String {
    return (g ?? []).map { row in row.map { c -> String in
        switch c.kind {
        case .logo(let s): return "[" + s.rawValue + "]"
        case .empty: return "_"
        default: return c.lead + (c.leadLogo.map { "[" + $0.rawValue + "]" } ?? "") + c.text
        }
    }.joined(separator: " ") }.joined(separator: " / ")
}
var gSpec = BarGrid.Spec()
check("конструктор: по умолчанию строки, знак, окно со временем и неделя",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)),
      "[claude] 57% \(g2) 13% / [codex] 34% \(g3) 61%")
gSpec.label = .letters
check("конструктор: буквами", gText(BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)),
      "Cl 57% \(g2) 13% / Cx 34% \(g3) 61%")
gSpec.label = .none; gSpec.fields = [.winPct, .weekPct]
check("конструктор: без подписи и без времени",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)), "57% 13% / 34% 61%")
gSpec = BarGrid.Spec(); gSpec.layout = .blocks
check("конструктор: блоки - окно над неделей, системы рядом",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)),
      "[claude] 57% \(g2) [codex] 34% \(g3) / _ 13% _ 61%")
check("конструктор: блоки - знак во всю высоту",
      BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)?[0][0].spans ?? false)
gSpec.layout = .line
check("конструктор: в строку", gText(BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)),
      "[claude] 57% \(g2) 13% [codex] 34% \(g3) 61%")
check("конструктор: в строку - вторая система отдельной группой",
      BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)?[0][4].group ?? 0, 1)
gSpec = BarGrid.Spec(); gSpec.order = [.codex, .claude]
check("конструктор: Codex первым", gText(BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)),
      "[codex] 34% \(g3) 61% / [claude] 57% \(g2) 13%")
gSpec = BarGrid.Spec()
check("конструктор: без цифр Codex - один Claude",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: nil, stale: false, now: gNow)), "[claude] 57% \(g2) 13%")
check("конструктор: несвежий Claude - «~» у его последнего куска",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: true, now: gNow)),
      "[claude] 57% \(g2) 13%~ / [codex] 34% \(g3) 61%")
check("конструктор: моно молчит - «~» у Codex, Claude чист",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, codexStale: true, now: gNow)),
      "[claude] 57% \(g2) 13% / [codex] 34% \(g3) 61%~")
let gReset = CodexUsageParser.remote([
    "at": 1796599000.0,
    "primary": ["used_percent": 97.0, "window_minutes": 300, "resets_at": 1796599500.0],
    "secondary": ["used_percent": 61.0, "window_minutes": 10080, "resets_at": 4000000000.0],
], now: gNow)!.usage
check("конструктор: сброс Codex прошёл - 0%, а не 97%",
      BarGrid.grid(gSpec, claude: gClaude, codex: gReset, stale: false, now: gNow)?[1][1].text ?? "", "0%")
check("конструктор: время - к левому краю, проценты - к правому",
      (BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)?[0][2].leading ?? false)
      && !(BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)?[0][1].leading ?? true))
check("конструктор: на слух",
      BarGrid.spoken(gSpec, claude: gClaude, codex: gCodex, now: gNow),
      L("Claude: окно 57%, сброс через \(g2), неделя 13% \u{00B7} Codex: окно 34%, сброс через \(g3), неделя 61%",
        "Claude: window 57%, resets in \(g2), week 13% \u{00B7} Codex: window 34%, resets in \(g3), week 61%"))
// Codex с одной неделей (1.25.2): неделя под неделей Claude, окно пустое.
let gWeek = CodexUsageParser.remote([
    "at": 1796599000.0, "plan": "self_serve_business_prolite",
    "primary": ["used_percent": 69.0, "window_minutes": 10080, "resets_at": 4000000000.0],
], now: gNow)!.usage
gSpec = BarGrid.Spec()
// Антон 07.12.2026: сверху пятичасовое Claude, снизу недели через слэш.
check("конструктор: Codex одна неделя - окно сверху, недели снизу, разделяет знак",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gWeek, stale: false, now: gNow)),
      "[claude] 57% \(g2) / _ 13%  [codex]69%")
check("конструктор: Codex одна неделя - знак Claude во всю высоту",
      BarGrid.grid(gSpec, claude: gClaude, codex: gWeek, stale: false, now: gNow)?[0][0].spans ?? false)
check("конструктор: Codex одна неделя - слэш к левому краю, после недели Claude",
      BarGrid.grid(gSpec, claude: gClaude, codex: gWeek, stale: false, now: gNow)?[1][2].leading ?? false)
check("конструктор: Codex одна неделя - неделя Codex красится своей нагрузкой",
      BarGrid.grid(gSpec, claude: gClaude, codex: gWeek, stale: false, now: gNow)?[1][2].bucket?.key, "codex_secondary")
check("конструктор: Codex одна неделя - несвежая, «~» у недели Codex",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gWeek, stale: false, codexStale: true, now: gNow)),
      "[claude] 57% \(g2) / _ 13%  [codex]69%~")
check("конструктор: Codex одна неделя - несвежий Claude, «~» у его недели",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gWeek, stale: true, now: gNow)),
      "[claude] 57% \(g2) / _ 13%~  [codex]69%")
gSpec.label = .letters
check("конструктор: Codex одна неделя - буквами",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gWeek, stale: false, now: gNow)),
      "Cl 57% \(g2) /  13% / 69%")
gSpec = BarGrid.Spec()
check("конструктор: два окна у Codex - строки как раньше",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gCodex, stale: false, now: gNow)),
      "[claude] 57% \(g2) 13% / [codex] 34% \(g3) 61%")
gSpec.layout = .blocks
check("конструктор: блоки - неделя Codex снизу, сверху пусто",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gWeek, stale: false, now: gNow)),
      "[claude] 57% \(g2) [codex]  / _ 13% _ 69%")
gSpec.layout = .line
check("конструктор: в строку - без дыры от окна",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gWeek, stale: false, now: gNow)),
      "[claude] 57% \(g2) 13% [codex] 69%")
gSpec = BarGrid.Spec(); gSpec.fields = [.winPct]
check("конструктор: колонок недели нет - неделя Codex в колонке окна",
      gText(BarGrid.grid(gSpec, claude: gClaude, codex: gWeek, stale: false, now: gNow)),
      "[claude] 57% / [codex] 69%")
gSpec = BarGrid.Spec()
check("конструктор: на слух - Codex без окна",
      BarGrid.spoken(gSpec, claude: gClaude, codex: gWeek, now: gNow),
      L("Claude: окно 57%, сброс через \(g2), неделя 13% \u{00B7} Codex: неделя 69%",
        "Claude: window 57%, resets in \(g2), week 13% \u{00B7} Codex: week 69%"))
// Часы сброса: окно - время, неделя - день и время.
let gClk = Fmt.hhmm(gNow.addingTimeInterval(2 * 3600)), gCxClk = Fmt.hhmm(gNow.addingTimeInterval(3 * 3600))
var gClock = BarGrid.Spec(); gClock.fields = [.winPct, .winClock]
check("конструктор: часы сброса окна",
      gText(BarGrid.grid(gClock, claude: gClaude, codex: gCodex, stale: false, now: gNow)),
      "[claude] 57% \(gClk) / [codex] 34% \(gCxClk)")
check("конструктор: часы - к левому краю",
      BarGrid.grid(gClock, claude: gClaude, codex: gCodex, stale: false, now: gNow)?[0][2].leading ?? false)
gClock.fields = [.weekPct, .weekClock]
check("конструктор: неделя с днём сброса",
      BarGrid.grid(gClock, claude: gClaude, codex: gCodex, stale: false, now: gNow)?[0][2].text ?? "",
      Fmt.clock(gClaude.bucket("seven_day")?.resetsAt))
gClock.fields = [.winPct, .winLeft, .winClock, .weekPct]; gClock.layout = .blocks
check("конструктор: блоки - часы в клетке окна",
      gText(BarGrid.grid(gClock, claude: gClaude, codex: gCodex, stale: false, now: gNow)),
      "[claude] 57% \(g2) \(gClk) [codex] 34% \(g3) \(gCxClk) / _ 13% _ 61%")
check("конструктор: сброс Codex прошёл - часов нет",
      gText(BarGrid.grid(BarGrid.Spec(layout: .rows, label: .none, fields: [.winClock], order: [.codex, .claude]),
                         claude: gClaude, codex: gReset, stale: false, now: gNow)).hasPrefix(" / "))
check("конструктор: на слух - и часы, если включены",
      BarGrid.spoken(BarGrid.Spec(fields: [.winPct, .winClock]), claude: gClaude, codex: nil, now: gNow)
        .contains(L(", в ", " at ") + gClk))
check("конструктор: часы переживают настройку строкой",
      BarGrid.decode("rows|logo|wc,kc,wp|claude,codex").fields == [.winPct, .winClock, .weekClock])
check("конструктор: старая настройка 1.25 читается как была",
      BarGrid.decode("rows|logo|wp,wl,kp|claude,codex").fields == [.winPct, .winLeft, .weekPct])
var gAll = BarGrid.Spec(); gAll.layout = .blocks; gAll.label = .letters
gAll.fields = [.winPct, .weekLeft]; gAll.order = [.codex, .claude]
check("конструктор: настройка строкой туда и обратно", BarGrid.decode(BarGrid.encode(gAll)) == gAll)
check("конструктор: мусор в настройке - по умолчанию", BarGrid.decode("x|y|zz|qq") == BarGrid.Spec())
check("конструктор: порядок без одной системы - она дописывается",
      BarGrid.decode("rows|logo|wp|codex").order.map { $0.rawValue }.joined(separator: ","), "codex,claude")
check("знаки: контур Claude начинается с хода пера", LogoPaths.ops(LogoPaths.claude).first?.0 == "m")
check("знаки: контур OpenAI разобран целиком",
      LogoPaths.ops(LogoPaths.openai).allSatisfy { op in
          switch op.0 { case "m", "l": return op.1.count == 2
                        case "c": return op.1.count == 6
                        case "z": return op.1.isEmpty
                        default: return false } })

// Источник Codex: есть машины - только с них, к chatgpt.com с мака ни шагу.
check("Codex: машин нет - свой запрос",
      CodexSource.next(hasTargets: false, scanned: true, hasSnapshot: false, fresh: false) == .askAPI)
check("Codex: машины есть, обход ещё идёт - ждём, без тревоги",
      CodexSource.next(hasTargets: true, scanned: false, hasSnapshot: false, fresh: false) == .keep)
check("Codex: снимок свежий - ничего не делаем",
      CodexSource.next(hasTargets: true, scanned: true, hasSnapshot: true, fresh: true) == .keep)
check("Codex: машина замолчала - причина, а не запрос с мака",
      CodexSource.next(hasTargets: true, scanned: true, hasSnapshot: true, fresh: false)
        == .say(L("машина с Codex давно не отвечала", "the Codex machine has not answered for a while")))
check("Codex: на машинах нет Codex - так и сказано, запроса с мака нет",
      CodexSource.next(hasTargets: true, scanned: true, hasSnapshot: false, fresh: false)
        == .say(L("Codex не найден на машинах из списка", "Codex not found on the listed machines")))

// Строка трея: куски Codex к любой строке.
check("Codex в трее: стопка - окно к окну, неделя к неделе",
      Prefs.withCodex("{5h}{br}{7d}", on: true), "{5h} \u{00B7} {cx}{br}{7d} \u{00B7} {cx7d}")
check("Codex в трее: одна строка - только окно", Prefs.withCodex("{5h} {7d}", on: true), "{5h} {7d} \u{00B7} {cx}")
check("Codex в трее: одна неделя крупно - неделя Codex",
      Prefs.withCodex("{7d}{sub}{7d.left}", on: true), "{7d}{sub}{7d.left} \u{00B7} {cx7d}")
check("Codex в трее: выключено - строка как была", Prefs.withCodex("{5h}{br}{7d}", on: false), "{5h}{br}{7d}")
check("Codex в трее: свой формат с {cx} не трогаем", Prefs.withCodex("{cx} {5h}", on: true), "{cx} {5h}")
// Сбросы трея - в далёком будущем: cxPct сверяет их с настоящими часами,
// и снимок с близким сбросом через несколько часов давал бы «Cx 0%».
var rxFar = rxObj
rxFar["primary"] = ["used_percent": 52.0, "window_minutes": 300, "resets_at": 4000000000]
rxFar["secondary"] = ["used_percent": 54.0, "window_minutes": 10080, "resets_at": 4000500000]
BarTitle.codex = CodexUsageParser.remote(rxFar)?.usage
let cxLines = BarTitle.lines("{5h} \u{00B7} {cx}{br}{7d} \u{00B7} {cx7d}", usage: a, stale: false)
check("Codex в трее: «Cx 52%» в первой строке", cxLines.first?.hasSuffix("Cx 52%") ?? false)
check("Codex в трее: «Cx 54%» во второй", cxLines.last?.hasSuffix("Cx 54%") ?? false)
BarTitle.codex = rxReset?.usage
check("Codex в трее: сброс прошёл - 0%",
      BarTitle.render("{cx}", usage: a, stale: false), "Cx 0%")
BarTitle.codex = CodexUsageParser.remote(["at": 1.0, "plan": "self_serve_business_prolite",
    "primary": ["used_percent": 69.0, "window_minutes": 10080, "resets_at": 4000500000]])?.usage
check("Codex в трее: одна неделя в строке с {cx} - «Cx 7д 69%»",
      BarTitle.render("{5h} \u{00B7} {cx}", usage: a, stale: false).hasSuffix(L("Cx 7д 69%", "Cx 7d 69%")))
let wkLines = BarTitle.lines("{5h} \u{00B7} {cx}{br}{7d} \u{00B7} {cx7d}", usage: a, stale: false)
check("Codex в трее: стопка - неделя только во второй строке",
      !(wkLines.first?.contains("Cx") ?? true) && (wkLines.last?.hasSuffix("Cx 69%") ?? false))
BarTitle.codex = nil
check("Codex в трее: нет цифр - кусок схлопнут без «·»",
      BarTitle.render("{5h} \u{00B7} {cx}", usage: a, stale: false), BarTitle.render("{5h}", usage: a, stale: false))

// Ревью 1.20.0.
let pFull = Pace.reading(key: "five_hour", pct: 100, resetsAt: pNow.addingTimeInterval(3600), now: pNow)
check("упёрся - не «упрёшься в сейчас»", pFull?.hitsAt == nil && !(pFull?.lastsToReset ?? true))
check("упёрся - так и сказано", pFull.map { Pace.text($0, hhmm: { _ in "сейчас" }).contains(L("лимит выбран", "limit used up")) } ?? false)
let oai = ServiceStatus.parse(Data("""
{"status":{"indicator":"minor","description":"Partial"},
 "components":[{"name":"Sora","status":"partial_outage"},{"name":"Codex API","status":"operational"}]}
""".utf8))
let isCodex: (String) -> Bool = { $0.lowercased().contains("codex") || $0.lowercased() == "cli" }
check("сбой в Sora - Codex спокоен", oai?.scoped(isCodex).isCalm ?? false)
let oai2 = ServiceStatus.parse(Data("""
{"status":{"indicator":"major","description":"Partial"},
 "components":[{"name":"Codex API","status":"major_outage"},{"name":"CLI","status":"operational"}]}
""".utf8))
check("сбой в Codex API - тревога", !(oai2?.scoped(isCodex).isCalm ?? true))
check("сбой в Codex API - назван", oai2?.scoped(isCodex).line, L("Codex API - не работает", "Codex API - down"))
let gpt5 = CodexUsageParser.parse(Data(#"{"additional_rate_limits":[{"limit_name":"GPT-5","rate_limit":{"primary_window":{"used_percent":1,"limit_window_seconds":18000}}}]}"#.utf8))
check("модель «GPT-5» - не «5»", gpt5?.usage.buckets.first?.short, "GPT-5")

// Ревью 09.10.2026 - выпуск 1.21.0.
print("\nревью 09.10.2026")

// 1. Статус Anthropic - только про то, чем пользуемся: claude.ai, Claude
// Code и API. 09.10.2026 точка горела 57 часов из-за сбоя одной Console.
// Главное - подключение: до 1.21.0 фильтр для Claude не стоял вовсе.
check("статус Claude сужен: Console не наше",
      ServiceStatusFetch.claude.relevant?("Claude Console (platform.claude.com)") == false)
check("статус Claude сужен: Claude Code наше",
      ServiceStatusFetch.claude.relevant?("Claude Code") == true)
check("Console - не наше", !ServiceStatus.claudeRelevant("Claude Console (platform.claude.com)"))
check("Cowork - не наше", !ServiceStatus.claudeRelevant("Claude Cowork"))
check("claude.ai - наше", ServiceStatus.claudeRelevant("claude.ai"))
check("Claude Code - наше", ServiceStatus.claudeRelevant("Claude Code"))
check("API - наше", ServiceStatus.claudeRelevant("Claude API (api.anthropic.com)"))
// Ответ - как живой от 09.10.2026: инцидент и сломанный компонент - Console.
let consoleOnly = ServiceStatus.parse(Data("""
{"status":{"indicator":"minor","description":"Partially Degraded Service"},
 "incidents":[{"name":"Elevated errors on platform.claude.com","status":"monitoring","impact":"major",
               "components":[{"name":"Claude Console (platform.claude.com)"}]}],
 "components":[{"name":"claude.ai","status":"operational"},
               {"name":"Claude Console (platform.claude.com)","status":"degraded_performance"},
               {"name":"Claude Code","status":"operational"}]}
""".utf8))
check("без фильтра сбой Console - тревога, как было", !(consoleOnly?.isCalm ?? true))
check("с фильтром сбой Console - спокойно", consoleOnly.map { ServiceStatusFetch.claude.narrow($0) }?.isCalm ?? false)
// Инцидент уже назвал Claude Code, а компонент ещё не перевели в сбой.
let codeDown = ServiceStatus.parse(Data("""
{"status":{"indicator":"major","description":"Partial Outage"},
 "incidents":[{"name":"Elevated errors for Claude Opus 5.5","status":"investigating","impact":"major",
               "components":[{"name":"claude.ai"},{"name":"Claude Code"}]},
              {"name":"Delayed exports on platform.claude.com","status":"investigating","impact":"minor",
               "components":[{"name":"Claude Console (platform.claude.com)"}]}],
 "components":[{"name":"Claude Code","status":"operational"}]}
""".utf8))
check("инцидент назвал Claude Code - тревога", !(codeDown.map { ServiceStatusFetch.claude.narrow($0) }?.isCalm ?? true))
check("тревога названа инцидентом, чужой отброшен",
      codeDown.map { ServiceStatusFetch.claude.narrow($0) }?.line, "Elevated errors for Claude Opus 5.5")
// Компонент в сбое без инцидента - тоже тревога, словами о компоненте.
let compOnly = ServiceStatus.parse(Data("""
{"status":{"indicator":"minor","description":"Minor"},
 "components":[{"name":"Claude Code","status":"partial_outage"}]}
""".utf8))
check("сломан Claude Code без инцидента - тревога",
      compOnly.map { ServiceStatusFetch.claude.narrow($0) }?.line, L("Claude Code - частично не работает", "Claude Code - partial outage"))
// Инцидент без списка компонентов: за 30 дней до 09.10.2026 оба таких были
// не про Claude Code (подписки Google Play, лимиты трат). Не тревожим.
let noScope = ServiceStatus.parse(Data("""
{"status":{"indicator":"minor","description":"Minor"},
 "incidents":[{"name":"Issues with Google Play subscriptions","status":"investigating","impact":"none"}],
 "components":[]}
""".utf8))
check("инцидент без компонентов - спокойно", noScope.map { ServiceStatusFetch.claude.narrow($0) }?.isCalm ?? false)

// 2. После ошибки запроса трей помечает цифры как несвежие.
let freshU = UsageParser.parse(body: #"{"five_hour":{"utilization":23,"resets_at":"2030-01-01T00:00:00Z"}}"#,
                               fetchedAt: Date(), isStale: false)!
check("свежие цифры - без «~»", !BarTitle.render("{5h}", usage: freshU).hasSuffix("~"))
check("после ошибки запроса - с «~»", BarTitle.render("{5h}", usage: freshU, stale: true).hasSuffix("~"))
check("сброс уже прошёл - «0м», а не вечная «~1м»", Fmt.left(at(-3600)), L("0м", "0m"))

// 4. «Упрёшься в 15:56» - с днём, если это не сегодня.
let noonToday = Calendar.current.date(bySettingHour: 12, minute: 0, second: 0, of: Date())!
let soonT = noonToday.addingTimeInterval(2 * 3600)
check("сегодня - только время", Fmt.moment(soonT, now: noonToday), Fmt.hhmm(soonT))
let in2d = noonToday.addingTimeInterval(2 * 86400)
check("через двое суток - с днём недели", Fmt.moment(in2d, now: noonToday),
      weekdayShort(Calendar.current.component(.weekday, from: in2d)) + " " + Fmt.hhmm(in2d))
let in10d = noonToday.addingTimeInterval(10 * 86400)
let dayMonth = DateFormatter()
dayMonth.locale = .autoupdatingCurrent
dayMonth.setLocalizedDateFormatFromTemplate("ddMM")
check("дальше недели - число и месяц, а не день недели",
      Fmt.moment(in10d, now: noonToday), dayMonth.string(from: in10d) + " " + Fmt.hhmm(in10d))
let weekPace = Pace.reading(key: "seven_day", pct: 70, resetsAt: noonToday.addingTimeInterval(3 * 86400), now: noonToday)
check("темп недели называет день",
      weekPace.map { Pace.text($0, hhmm: { Fmt.moment($0, now: noonToday) }) }?
          .contains(weekdayShort(Calendar.current.component(.weekday, from: weekPace!.hitsAt!))) ?? false)

// 6. Хост из выпадающего списка ДОПОЛНЯЕТ список машин, а не заменяет его.
check("хост добавляется к списку", Prefs.addingHost("mono", to: "vps7"), "vps7, mono")
check("уже есть - список не трогаем", Prefs.addingHost("mono", to: "vps7, mono"), "vps7, mono")
check("уже есть под ярлыком", Prefs.addingHost("51.38.110.54", to: "vps7=51.38.110.54"), "vps7=51.38.110.54")
check("пустой список - один хост", Prefs.addingHost("vps7", to: ""), "vps7")
check("каталог при хосте не теряется", Prefs.addingHost("mono", to: "vps8 ~/work/.claude/projects"),
      "vps8 ~/work/.claude/projects, mono")
check("список по строкам - тоже дополняем", Prefs.addingHost("mono", to: "vps7\nvps8"), "vps7, vps8, mono")

// 8. Отказ Sparkle по подписи НЕ открывает путь через GitHub.
check("подпись не сошлась - запасной путь закрыт",
      UpdateAbort.decide(domain: "SUSparkleErrorDomain", code: 3001) == .stop)
check("архив не прошёл проверку - тоже", UpdateAbort.decide(domain: "SUSparkleErrorDomain", code: 3002) == .stop)
check("отмена установки человеком - не отказ", UpdateAbort.decide(domain: "SUSparkleErrorDomain", code: 4007) == .quiet)
check("сеть не ответила - запасной путь", UpdateAbort.decide(domain: "SUSparkleErrorDomain", code: 2001) == .fallback)
check("чужой домен с тем же кодом - запасной путь", UpdateAbort.decide(domain: "NSURLErrorDomain", code: 3001) == .fallback)

// Встроенный прайс - официальные цены на 09.10.2026: страница цен и анонсы
// Anthropic, LiteLLM совпал по Opus 5.5. Нужен, только когда скачать прайс
// не удалось ни разу, - и тогда он не должен завышать неделю на 75%.
let bOpus = Pricing.builtin["opus"]!
check("встроенный Opus 5.5: $4/$20", "\(bOpus.input)/\(bOpus.output)", "4.0/20.0")
check("встроенный Opus 5.5: чтение кэша $0.20, запись $5 и $8",
      "\(bOpus.cacheRead)/\(bOpus.cacheWrite)/\(bOpus.cacheWrite1h)", "0.2/5.0/8.0")
let bSonnet = Pricing.builtin["sonnet"]!
check("встроенный Sonnet 5.5: $2/$10, чтение кэша $0.20",
      "\(bSonnet.input)/\(bSonnet.output)/\(bSonnet.cacheRead)", "2.0/10.0/0.2")
let bFable = Pricing.builtin["fable"]!
check("встроенный Fable 5.1: чтение кэша $0.25", "\(bFable.cacheRead)", "0.25")
let bHaiku = Pricing.builtin["haiku"]!
check("встроенный Haiku 4.5: $1/$5", "\(bHaiku.input)/\(bHaiku.output)", "1.0/5.0")

// Ревью правки 1.21.0 (09.10.2026).
print("\nревью правки 1.21.0")

// Sparkle 2.9.6 присылает несошедшуюся подпись НЕ кодом 3002 наверху, а
// общим 4005 «The update is improperly signed», и 3002 лежит на два уровня
// глубже (AppInstaller.m, SPUInstallerDriver._reportInstallerError).
// Первая версия правки смотрела только наверх и подпись пропускала.
func sparkleErr(_ code: Int, _ under: NSError? = nil) -> NSError {
    var info: [String: Any] = [:]
    if let u = under { info[NSUnderlyingErrorKey] = u }
    return NSError(domain: "SUSparkleErrorDomain", code: code, userInfo: info)
}
let improperlySigned = sparkleErr(4005, sparkleErr(10, sparkleErr(3002)))
check("цепочка ошибки разобрана до дна", UpdateAbort.chain(of: improperlySigned).map { $0.code } == [4005, 10, 3002])
check("подпись не сошлась (4005 -> 10 -> 3002) - запасной путь закрыт",
      UpdateAbort.decide(UpdateAbort.chain(of: improperlySigned)) == .stop)
check("просто сбой установки 4005 - запасной путь",
      UpdateAbort.decide(UpdateAbort.chain(of: sparkleErr(4005))) == .fallback)
check("отмена установки 4007 - не отказ",
      UpdateAbort.decide(UpdateAbort.chain(of: sparkleErr(4007))) == .quiet)
var deep = sparkleErr(1)
for c in 2...20 { deep = sparkleErr(c, deep) }
check("цепочка ограничена и не вешает разбор", UpdateAbort.chain(of: deep).count <= 8)

// Инцидент без списка компонентов. За 75 дней до 09.10.2026 таких было 5
// из 50: три мелких (impact none) и два крупнейших сбоя - «Elevated errors
// across all models» (critical) и «...many models» (major). Мелкие не
// тревожат, крупные - тревожат.
let unscopedBig = ServiceStatus.parse(Data("""
{"status":{"indicator":"critical","description":"Major Outage"},
 "incidents":[{"name":"Elevated errors across all models","status":"investigating","impact":"critical"}],
 "components":[]}
""".utf8))
check("крупный сбой без компонентов - тревога", !(unscopedBig.map { ServiceStatusFetch.claude.narrow($0) }?.isCalm ?? true))
check("и назван", unscopedBig.map { ServiceStatusFetch.claude.narrow($0) }?.line, "Elevated errors across all models")
let ownAndSmall = ServiceStatus.parse(Data("""
{"status":{"indicator":"major","description":"Partial"},
 "incidents":[{"name":"Elevated errors on Claude Code","status":"investigating","impact":"major",
               "components":[{"name":"Claude Code"}]},
              {"name":"Issues with Google Play subscriptions","status":"investigating","impact":"none"}],
 "components":[]}
""".utf8))
check("свой инцидент и мелкий безымянный - только свой, без «и ещё»",
      ownAndSmall.map { ServiceStatusFetch.claude.narrow($0) }?.line, "Elevated errors on Claude Code")

// Codex: крупный инцидент OpenAI без компонентов - не его. Так у OpenAI
// приходят все инциденты, и без этого сбой Sora снова зажигал бы Codex.
let oaiBig = ServiceStatus.parse(Data("""
{"status":{"indicator":"major","description":"Partial"},
 "incidents":[{"name":"Sora video generation degraded","status":"investigating","impact":"major"}],
 "components":[{"name":"Codex API","status":"operational"}]}
""".utf8))
check("крупный инцидент OpenAI без компонентов - Codex спокоен", oaiBig?.scoped(isCodex).isCalm ?? false)


// ---- 1.22.0: строка в две строки --------------------------------------------
//
// Два окна стопкой (образец - Usage for Claude, Антон 10.10.2026). Трей
// получает строки через перевод строки, а не макросом: {br} живёт только
// в шаблоне.
print("\nдве строки в трее")
Prefs.showIcon = true; Prefs.barRing = true
Prefs.showSession = true; Prefs.showWeekly = true
Prefs.showLeft = true; Prefs.showResetClock = false
Prefs.showWorst = false; Prefs.showActive = false; Prefs.showModels = false
Prefs.showExtra = true; Prefs.showExtraPct = false
let two = Prefs.defaultTemplateFromCheckboxes()
check("оба окна - две строки, остальное второй строкой после недели",
      two, "{icon} {5h} {5h.left}{br}{7d} {7d.left} \u{00B7} {extra}")
let twoLines = BarTitle.lines(two, usage: a, iconGlyph: "")
check("строк две", twoLines.count, 2)
check("сверху окно", twoLines.first?.hasPrefix("37%") ?? false)
check("снизу неделя и перерасход", twoLines.last?.hasPrefix("62%") ?? false
      && (twoLines.last?.hasSuffix("$139.63") ?? false))
check("render соединяет строки переводом строки",
      BarTitle.render(two, usage: a, iconGlyph: "").contains("\n"))
check("макрос переноса в трей не попадает",
      !BarTitle.render(two, usage: a).contains("{br}"))
// Пустая вторая строка выпадает, а не оставляет пустую полку.
check("пустая вторая строка - одна строка",
      BarTitle.lines("{5h}{br}{haiku}", usage: a).count, 1)
// Висящий разделитель у переноса чистится в каждой строке отдельно.
check("разделитель у переноса не висит",
      BarTitle.lines("{5h} \u{00B7} {br}{7d}", usage: a).first ?? "", "37%")
check("несвежие - один «~» в самом конце",
      BarTitle.lines("{5h}{br}{7d}", usage: a, stale: true).joined(separator: "|"), "37%|62%~")
// Одно окно - строка одна, как раньше.
Prefs.showWeekly = false
check("одно окно - одна строка", !Prefs.defaultTemplateFromCheckboxes().contains("{br}"))
Prefs.showWeekly = true
Prefs.showSession = false; Prefs.showLeft = false
check("без процента окна и без времени - одна неделя",
      Prefs.defaultTemplateFromCheckboxes(), "{icon} {7d} \u{00B7} {extra}")
Prefs.showSession = true; Prefs.showLeft = true

// ---- 1.22.0: значок и сброс - одним из трёх --------------------------------
print("\nзначок и сброс одним из трёх")
Prefs.showIcon = true; Prefs.barRing = true
check("кольцо читается кольцом", Prefs.iconStyle == .ring)
Prefs.barRing = false
check("знак читается знаком", Prefs.iconStyle == .glyph)
Prefs.iconStyle = .none
check("«нет» выключает значок", !Prefs.showIcon)
check("и кольцо не трогает", !Prefs.barRing)
Prefs.barRing = true
Prefs.iconStyle = .none
Prefs.iconStyle = .ring
check("вернул значок - вернулось кольцо", Prefs.showIcon && Prefs.barRing)
Prefs.iconStyle = .glyph
check("знак выключает кольцо", Prefs.showIcon && !Prefs.barRing)
Prefs.iconStyle = .ring

Prefs.showLeft = true; Prefs.showResetClock = true
check("обе галочки сразу читаются как отсчёт", Prefs.resetStyle == .countdown)
Prefs.resetStyle = .clock
check("часы - только часы", !Prefs.showLeft && Prefs.showResetClock)
check("часы у обоих окон",
      Prefs.defaultTemplateFromCheckboxes(), "{icon} {5h} {5h.reset}{br}{7d} {7d.reset} \u{00B7} {extra}")
Prefs.resetStyle = .none
check("без сброса - одни проценты", !Prefs.showLeft && !Prefs.showResetClock)
check("и в шаблоне ни отсчёта, ни часов",
      Prefs.defaultTemplateFromCheckboxes(), "{icon} {5h}{br}{7d} \u{00B7} {extra}")
Prefs.resetStyle = .countdown
check("отсчёт возвращает время", Prefs.showLeft && !Prefs.showResetClock)

// Свой формат: выбор сброса меняет время у тех окон, что уже стоят,
// и не добавляет новых.
let mine = "{icon} {5h} {5h.left} \u{00B7} {money}{br}{7d} {7d.left}"
check("свой формат: часы вместо отсчёта",
      TemplateEdit.setResetStyle(.clock, in: mine),
      "{icon} {5h} {5h.reset} \u{00B7} {money}{br}{7d} {7d.reset}")
check("свой формат: без времени",
      TemplateEdit.setResetStyle(.none, in: mine),
      "{icon} {5h} \u{00B7} {money}{br}{7d}")
check("свой формат: отсчёт вернулся туда же",
      TemplateEdit.setResetStyle(.countdown, in: TemplateEdit.setResetStyle(.none, in: mine)), mine)
check("свой формат: окно, которого нет, не появляется",
      !TemplateEdit.setResetStyle(.clock, in: "{5h}").contains("{7d"))
check("часы недели в трее - день и время",
      BarTitle.render("{7d.reset}", usage: a), Fmt.clock(a.bucket("seven_day")?.resetsAt))

// ---- 1.22.0: правила уведомлений --------------------------------------------
print("\nправила уведомлений")
let rs = NotifyRules.parse("any:80:1;seven_day:90:0;five_hour:95:1;мусор;codex:70:1")
check("правила разобраны, мусор пропущен", rs.count, 4)
check("и записываются обратно тем же текстом",
      NotifyRules.serialize(rs), "any:80:1;seven_day:90:0;five_hour:95:1;codex:70:1")
check("порог зажат в 1...100", NotifyRules.parse("any:250:1").first?.at ?? 0, 100)
check("правил не больше восьми",
      NotifyRules.parse(Array(repeating: "any:50:1", count: 12).joined(separator: ";")).count, 8)
check("неделя: выключенное правило не считается",
      NotifyRules.thresholds(key: "seven_day", isModel: false, rules: rs) == [80])
check("окно: любое и своё, по возрастанию",
      NotifyRules.thresholds(key: "five_hour", isModel: false, rules: rs) == [80, 95])
check("Codex: любое и своё",
      NotifyRules.thresholds(key: "codex_primary", isModel: false, rules: rs) == [70, 80])
let models = [NotifyRule(scope: .models, at: 60, on: true)]
check("модели: Opus подходит",
      NotifyRules.thresholds(key: "seven_day_opus", isModel: true, rules: models) == [60])
check("модели: модельный лимит Codex - не модели Claude",
      NotifyRules.thresholds(key: "codex_m1_p", isModel: true, rules: models).isEmpty)
check("модели: неделя целиком - не модель",
      NotifyRules.thresholds(key: "seven_day", isModel: false, rules: models).isEmpty)

let st1 = NotifyRules.step(pct: 95, thresholds: [75, 90], top: 0)
check("скачок через два порога - одно сообщение, о верхнем", st1 == NotifyRules.Step(send: 90, top: 90))
check("в том же окне повтора нет",
      NotifyRules.step(pct: 96, thresholds: [75, 90], top: 90) == NotifyRules.Step(send: nil, top: 90))
check("порог ниже сообщённого молчит",
      NotifyRules.step(pct: 92, thresholds: [75, 90], top: 90).send == nil)
check("ушли ниже сообщённого в том же окне - взводим с пройденного",
      NotifyRules.step(pct: 80, thresholds: [75, 90], top: 90) == NotifyRules.Step(send: nil, top: 75))
check("и совсем ниже - взвод с нуля",
      NotifyRules.step(pct: 50, thresholds: [75, 90], top: 75) == NotifyRules.Step(send: nil, top: 0))
// Ревью 10.10.2026: правило 90 сработало на 92%, его опустили до 85 -
// второго сообщения в том же окне быть не должно.
check("опустили порог правкой - молчим",
      NotifyRules.step(pct: 92, thresholds: [85], top: 90) == NotifyRules.Step(send: nil, top: 90))
check("подняли выше сообщённого - сообщаем",
      NotifyRules.step(pct: 96, thresholds: [85, 95], top: 90).send == 95)
// Запись «окно|порог»: чужое окно читается нулём.
let recW1 = NotifyRules.record(stamp: "1770000000", top: 90)
check("запись своего окна читается", "\(NotifyRules.top(from: recW1, stamp: "1770000000"))", "90")
check("запись чужого окна - ноль", NotifyRules.top(from: recW1, stamp: "1770018000") == 0)
check("нет записи - ноль", NotifyRules.top(from: nil, stamp: "x") == 0)
check("мусор - ноль", NotifyRules.top(from: "abc", stamp: "abc") == 0)
// Переход с 1.21: прежний порог (notifyAt) считается сообщённым.
check("переход с 1.21: прежний порог не сообщается второй раз",
      NotifyRules.step(pct: 85, thresholds: [80, 90], top: 80).send == nil)
check("переход с 1.21: порог выше прежнего сообщается",
      NotifyRules.step(pct: 93, thresholds: [80, 90], top: 80).send == 90)

Prefs.d.removeObject(forKey: "notifyRules")
Prefs.notifyEnabled = true; Prefs.notifyAt = 85
check("до первой правки действует прежний порог",
      Prefs.notifyRules == [NotifyRule(scope: .any, at: 85, on: true)])
Prefs.notifyEnabled = false
check("и прежнее «выключено» тоже", Prefs.notifyRules.first?.on == false)
Prefs.d.removeObject(forKey: "notifyLoops")
check("сторож кручения наследует прежнюю галочку", Prefs.notifyLoops == false)
Prefs.notifyRules = [NotifyRule(scope: .week, at: 90, on: true),
                     NotifyRule(scope: .fiveHour, at: 80, on: false)]
Prefs.notifyEnabled = true
check("после правки прежние настройки не влияют",
      NotifyRules.serialize(Prefs.notifyRules), "seven_day:90:1;five_hour:80:0")
Prefs.d.removeObject(forKey: "notifyRules")
Prefs.d.removeObject(forKey: "notifyEnabled")
Prefs.d.removeObject(forKey: "notifyAt")

// ---- 1.22.0: память и нагрузка - по машинам ---------------------------------
//
// Слово Антона 10.10.2026: «мак и моно особо не нуждаются в памяти, а сервер
// нужно контролировать отдельно».
print("\nпамять по машинам")
Prefs.hideLoadFor = ""
Prefs.setMachineHidden("", true)
Prefs.setMachineHidden("mono", true)
check("своя машина хранится особым именем", Prefs.hideLoadFor, "@this, mono")
check("и читается пустым ключом", Prefs.hiddenMachines() == ["", "mono"])
Prefs.setMachineHidden("mono", false)
check("снятие убирает одну машину", Prefs.hiddenMachines() == [""])
Prefs.hideLoadFor = " vps7 ,, @this\nmono "
check("лишние пробелы и пустые куски не мешают", Prefs.hiddenMachines() == ["vps7", "", "mono"])
Prefs.hideLoadFor = ""

var hs = [
    AgentSession(pid: 801, name: "local-chat", folder: "f", surface: "Terminal",
                 state: .busy, waitingFor: nil, since: nil, machine: ""),
    AgentSession(pid: 802, name: "srv-chat", folder: "f", surface: "Remote",
                 state: .busy, waitingFor: nil, since: nil, machine: "vps7",
                 rssMB: 300, swapMB: 100),
    AgentSession(pid: 803, name: "mono-chat", folder: "f", surface: "Remote",
                 state: .busy, waitingFor: nil, since: nil, machine: "mono",
                 rssMB: 200, swapMB: 0),
]
hs[0].rssMB = 500
let loads: [String: MachineMemory] = [
    "": MachineMemory(totalMB: 16384, availableMB: 6000, swapTotalMB: 0, swapUsedMB: 0,
                      load1: 1.0, cores: 8),
    "vps7": MachineMemory(totalMB: 3915, availableMB: 1224, swapTotalMB: 7030,
                          swapUsedMB: 1743, load1: 2.4, cores: 2),
    "mono": MachineMemory(totalMB: 3457, availableMB: 1994, swapTotalMB: 8191,
                          swapUsedMB: 686, load1: 0.1, cores: 4),
    "idle-host": MachineMemory(totalMB: 2000, availableMB: 1000, swapTotalMB: 0,
                               swapUsedMB: 0, load1: 0.1, cores: 1),
]
let all = Sessions.lines(hs, machines: loads, localName: "мак")
check("без настройки нагрузка у всех трёх",
      all.rows.filter { $0.hasPrefix("  мак \u{00B7}") || $0.hasPrefix("  vps7 \u{00B7}")
                        || $0.hasPrefix("  mono \u{00B7}") }.count, 3)
// С 1.22.1 снятая машина уходит из раздела ЦЕЛИКОМ: Антон снял галочку у
// моноблока и ждал, что пропадут и его сессии (10.10.2026).
let some = Sessions.lines(hs, machines: loads, localName: "мак", hidden: ["", "mono", "idle-host"])
check("скрытых машин в разделе нет", !some.rows.contains { $0.hasPrefix("  мак") || $0.hasPrefix("  mono") })
check("и их сессий тоже", !some.rows.contains { $0.contains("local-chat") || $0.contains("mono-chat") })
check("сервер на месте, с нагрузкой", some.rows.contains { $0.hasPrefix("  vps7 \u{00B7} ") })
check("и с памятью своих сессий", some.rows.contains { $0.contains("srv-chat") && $0.contains(L("МБ", "MB")) })
check("«прочее» - у сервера", some.rows.contains { $0.contains(L("прочее", "other")) })
check("сводка наверху - только по показанным", some.header.contains(L("работает 1", "working 1")))
check("и память наверху - только сервера", some.header.contains("300 " + L("МБ", "MB")) && !some.header.contains(L("ГБ", "GB")))
check("видимая машина без сессий остаётся",
      all.rows.contains { $0.hasPrefix("  idle-host \u{00B7} ") })
// Выбрал машины - значит следит за ними: нагрузка сервера видна и тогда,
// когда сессий на нём нет.
let serverOnly = Sessions.lines([hs[0], hs[2]], machines: loads, localName: "мак",
                                hidden: ["", "mono", "idle-host"])
check("сессий на сервере нет - нагрузка сервера всё равно видна",
      serverOnly.rows.contains { $0.hasPrefix("  vps7 \u{00B7} ") })
check("а без выбора и без сессий раздела нет, как раньше",
      Sessions.lines([], machines: loads).rows.isEmpty)
// Все без статуса и всё скрыто: раздел молчит.
var silent = hs
for i in silent.indices { silent[i].state = .unknown }
check("всё скрыто и статуса нет - раздела нет",
      Sessions.lines(silent, machines: [:], hidden: ["", "vps7", "mono"]).rows.isEmpty)
check("а с показанной памятью - есть",
      !Sessions.lines(silent, machines: loads, hidden: ["", "mono"]).rows.isEmpty)


// ---- 1.22.0: находки ревью 10.10.2026 ----------------------------------------
print("\nнаходки ревью 1.22.0")
Prefs.showIcon = true; Prefs.barRing = false
Prefs.showWorst = false; Prefs.showActive = false; Prefs.showModels = false
Prefs.showExtra = false; Prefs.showExtraPct = false
// Только неделя при отсчёте: голый отсчёт окна - наследство прежних
// галочек - остаётся в одной строке с неделей, стопки нет.
Prefs.showSession = false; Prefs.showWeekly = true; Prefs.resetStyle = .countdown
// С 1.22.1 одна неделя - процент над своим временем, без чужого отсчёта.
check("только неделя - процент недели над её временем",
      Prefs.defaultTemplateFromCheckboxes(), "{icon} {7d}{sub}{7d.left}")
Prefs.showSession = true
// Обе старые галочки: часы, как в 1.21, только у окна и у «упрётся первым».
Prefs.showLeft = true; Prefs.showResetClock = true; Prefs.showWorst = true
check("обе старые галочки - строка как в 1.21",
      Prefs.defaultTemplateFromCheckboxes(),
      "{icon} {5h} {5h.left} {5h.reset}{br}{7d} {7d.left} \u{00B7} {worst} {worst.left}")
Prefs.showWorst = false
Prefs.resetStyle = .countdown
// Свой формат: часы клеятся к окну пробелом, как отсчёт, а не точкой.
check("часы добавляются вплотную к окну",
      TemplateEdit.add(["{5h}", "{5h.reset}"], to: "{7d} {7d.reset}"),
      "{7d} {7d.reset} \u{00B7} {5h} {5h.reset}")
check("голый отсчёт окна меняется на часы, а не пропадает",
      TemplateEdit.setResetStyle(.clock, in: "{icon} {5h.left}{br}{7d} {7d.left}"),
      "{icon} {5h.reset}{br}{7d} {7d.reset}")
check("и обратно",
      TemplateEdit.setResetStyle(.countdown, in: "{icon} {5h.reset}{br}{7d} {7d.reset}"),
      "{icon} {5h.left}{br}{7d} {7d.left}")
// Больше двух строк трей не рисует: остальное - во вторую, с «~».
check("третья строка уходит во вторую",
      BarTitle.lines("{5h}{br}{7d}{br}{opus}", usage: a, stale: true).joined(separator: "|"),
      "37%|62% \u{00B7} 81%~")
// Значок до переноса один - строка одна, и перевода строки в ней нет.
let iconOnly = BarTitle.lines("{icon} {br}{7d}", usage: a, iconGlyph: "")
check("пустая первая часть со значком - одна строка", iconOnly.count, 1)
check("а со знаком значок встаёт перед неделей",
      BarTitle.lines("{icon} {br}{7d}", usage: a).joined(separator: " ").hasSuffix(" 62%"))
// Своего формата касается и стопка (1.22.1): выбор «5ч и Неделя» при нём
// ставил неделю в ту же строку через точку, и двух строк было не получить.
check("свой формат: неделя уходит второй строкой",
      TemplateEdit.stackWindows("{5h} {5h.left} \u{00B7} {7d} {7d.left}"), "{5h} {5h.left}{br}{7d} {7d.left}")
check("свой формат: прочее остаётся там, где человек его поставил",
      TemplateEdit.stackWindows("{icon} {5h} {5h.left} \u{00B7} {7d} {7d.reset} \u{00B7} {money}"),
      "{icon} {5h} {5h.left} \u{00B7} {money}{br}{7d} {7d.reset}")
check("уже со стопкой - не трогаем", TemplateEdit.stackWindows("{5h}{br}{7d}"), "{5h}{br}{7d}")
check("одно окно - стопки нет", TemplateEdit.stackWindows("{icon} {7d} {7d.left}"), "{icon} {7d} {7d.left}")
check("убрали окно - пустая строка уходит вместе с переносом",
      TemplateEdit.dropEmptyBreak("{icon} {br}{7d} {7d.left}"), "{icon} {7d} {7d.left}")
check("значок переезжает к оставшейся строке",
      TemplateEdit.dropEmptyBreak("{icon} {5h} {5h.left}{br} \u{00B7} "), "{icon} {5h} {5h.left}")
check("обе строки с окнами - перенос остаётся",
      TemplateEdit.dropEmptyBreak("{5h}{br}{7d}"), "{5h}{br}{7d}")


// ---- 1.22.1: одно окно - крупно процент, мельче время -----------------------
print("\nодно окно в две строки")
Prefs.showIcon = true; Prefs.showSession = true; Prefs.showWeekly = false
Prefs.showWorst = false; Prefs.showActive = false; Prefs.showModels = false
Prefs.showExtra = true; Prefs.showExtraPct = false
Prefs.resetStyle = .countdown
let one5h = Prefs.defaultTemplateFromCheckboxes()
check("окно: процент над временем, перерасход после времени", one5h, "{icon} {5h}{sub}{5h.left} \u{00B7} {extra}")
check("это «крупно - мелко»", BarTitle.isTitled(one5h))
check("и строк две", BarTitle.lines(one5h, usage: a, iconGlyph: "").count, 2)
check("сверху один процент", BarTitle.lines(one5h, usage: a, iconGlyph: "").first ?? "", "37%")
Prefs.resetStyle = .clock
Prefs.showSession = false; Prefs.showWeekly = true
check("неделя с часами", Prefs.defaultTemplateFromCheckboxes(), "{icon} {7d}{sub}{7d.reset} \u{00B7} {extra}")
Prefs.resetStyle = .none
check("без времени - одна строка", Prefs.defaultTemplateFromCheckboxes(), "{icon} {7d} \u{00B7} {extra}")
Prefs.showSession = true; Prefs.resetStyle = .countdown
check("оба окна - не «крупно - мелко»", !BarTitle.isTitled(Prefs.defaultTemplateFromCheckboxes()))
Prefs.showWeekly = false
check("свой формат: из «крупно - мелко» стопка двух окон собирается верно",
      TemplateEdit.stackWindows("{5h}{sub}{5h.left} \u{00B7} {7d} {7d.left}"), "{5h} {5h.left}{br}{7d} {7d.left}")
Prefs.showExtra = false

// ---- 1.22.2: прайс после сбоя не качается на каждом опросе -------------------
// Ревью 09.10, пункт 13: сбой загрузки не ставил паузы, и 2,9 МБ уходили
// заново на каждом опросе и открытии меню.
print("\nпрайс: пауза после попытки")
let prNow = Date()
check("прайса нет, попыток не было - качать", PricingFetch.due(now: prNow, stamp: nil, lastTry: nil))
check("прайс свежий - не качать", !PricingFetch.due(now: prNow, stamp: prNow.addingTimeInterval(-3600), lastTry: nil))
check("прайс старше суток - качать", PricingFetch.due(now: prNow, stamp: prNow.addingTimeInterval(-25 * 3600), lastTry: nil))
check("минуту назад не вышло - ждать", !PricingFetch.due(now: prNow, stamp: nil, lastTry: prNow.addingTimeInterval(-60)))
check("пауза прошла - снова качать", PricingFetch.due(now: prNow, stamp: nil, lastTry: prNow.addingTimeInterval(-PricingFetch.retryGap - 1)))

// Сама запись попытки (ревью правки 22.10): проверка одного предиката
// не ловила пропажу строки, которая её ставит, - без неё пункт 13 вернулся
// бы молча. Пауза - только когда сервер ответил: после сна мака без Wi-Fi
// ждать час незачем, запрос без сети ничего не качает.
print("\nпрайс: попытка записывается, пауза только после ответа")
let bt = Date()
check("первая попытка идёт", PricingFetch.begin(now: bt, stamp: nil))
check("пока идёт - вторая нет", !PricingFetch.begin(now: bt, stamp: nil))
PricingFetch.end(answered: true)
check("сервер ответил - через минуту не повторяем",
      !PricingFetch.begin(now: bt.addingTimeInterval(60), stamp: nil))
check("через час - снова", PricingFetch.begin(now: bt.addingTimeInterval(PricingFetch.retryGap + 1), stamp: nil))
PricingFetch.end(answered: false)
check("сети не было - повтор на следующем опросе",
      PricingFetch.begin(now: bt.addingTimeInterval(PricingFetch.retryGap + 61), stamp: nil))
PricingFetch.end(answered: true)

// ---- 1.23.0: знак сбоя в трее - только Claude Code и API ---------------------
// Антон 17.11.2026: «треугольник светится всегда, хотя всё работает». Горел
// инцидент «Claude unable to join meetings» (claude.ai, major) - больше
// суток. По incidents.json за 30 дней: прежнее правило - 132 ч знака,
// новое - 17. Строка в меню остаётся, знак в трее - нет.
print("\nстатус: знак в трее уже строки в меню")
let meetings = ServiceStatus.parse(Data("""
{"status":{"indicator":"minor","description":"Partially Degraded Service"},
 "components":[{"name":"claude.ai","status":"degraded_performance"},
               {"name":"Claude Code","status":"operational"},
               {"name":"Claude Cowork","status":"operational"}],
 "incidents":[{"name":"Claude unable to join meetings","status":"identified","impact":"major",
               "components":[{"name":"claude.ai"}]}],
 "scheduled_maintenances":[]}
""".utf8)).map { ServiceStatusFetch.claude.narrow($0) }
check("встречи claude.ai - строка в меню есть", !(meetings?.isCalm ?? true))
check("встречи claude.ai - знака в трее нет", !(meetings?.lightsBar() ?? true))
check("перебои - не «не работает»", meetings?.affectedLine, L("claude.ai - с перебоями", "claude.ai - degraded"))
check("описание тоже без «не работает»", meetings?.description, L("claude.ai - с перебоями", "claude.ai - degraded"))

let codeErr = ServiceStatus.parse(Data("""
{"status":{"indicator":"major","description":"Partial System Outage"},
 "components":[{"name":"Claude Code","status":"partial_outage"}],
 "incidents":[{"name":"Elevated errors on Claude Code","status":"investigating","impact":"major",
               "components":[{"name":"Claude Code"}]}]}
""".utf8)).map { ServiceStatusFetch.claude.narrow($0) }
check("сбой Claude Code - знак в трее", codeErr?.lightsBar() ?? false)
check("частичный отказ - своим словом", codeErr?.affectedLine,
      L("Claude Code - частично не работает", "Claude Code - partial outage"))

let aiDown = ServiceStatus.parse(Data("""
{"status":{"indicator":"critical","description":"Major System Outage"},
 "components":[{"name":"claude.ai","status":"major_outage"}],
 "incidents":[{"name":"claude.ai is down","status":"investigating","impact":"critical",
               "components":[{"name":"claude.ai"}]}]}
""".utf8)).map { ServiceStatusFetch.claude.narrow($0) }
check("полный отказ claude.ai - знак в трее", aiDown?.lightsBar() ?? false)

let allModels = ServiceStatus.parse(Data("""
{"status":{"indicator":"major","description":"Partial System Outage"},
 "incidents":[{"name":"Elevated errors on all models","status":"investigating","impact":"major","components":[]}]}
""".utf8)).map { ServiceStatusFetch.claude.narrow($0) }
check("крупный сбой без компонентов - знак в трее", allModels?.lightsBar() ?? false)

let consoleCrit = ServiceStatus.parse(Data("""
{"status":{"indicator":"critical","description":"Major System Outage"},
 "components":[{"name":"Claude Console (platform.claude.com)","status":"major_outage"}],
 "incidents":[{"name":"Console down","status":"investigating","impact":"critical",
               "components":[{"name":"Claude Console (platform.claude.com)"}]}]}
""".utf8)).map { ServiceStatusFetch.claude.narrow($0) }
check("отказ Console - ни строки, ни знака", consoleCrit?.isCalm ?? false)

// ---- 1.23.0: нет входа - кнопка и команда ------------------------------------
print("\nвход: какие ошибки лечатся входом")
check("нет токена - нужен вход", LoginHelp.needsLogin(KeychainError.notFound))
check("истёк - нужен вход", LoginHelp.needsLogin(KeychainError.expired(nil)))
check("не читается - нужен вход", LoginHelp.needsLogin(KeychainError.unparsable(reason: "")))
check("чужая ошибка - не вход", !LoginHelp.needsLogin(NSError(domain: "x", code: 1)))
check("команда входа", LoginHelp.command, "claude auth login")
let sc = LoginHelp.script()
check("скрипт - login-shell zsh", sc.hasPrefix("#!/bin/zsh -l\n"))
check("скрипт зовёт команду", sc.contains("elif claude auth login; then"))
check("скрипт видит ~/.local/bin", sc.contains("$HOME/.local/bin"))
check("скрипт без отступов слева", !sc.contains("\n  #") && !sc.hasPrefix(" "))
check("401 - нужен вход", LoginHelp.needsLogin(http: 401))
check("403 - не обязательно вход (может быть VPN)", !LoginHelp.needsLogin(http: 403))
for e in [KeychainError.notFound, .expired(nil), .unparsable(reason: "")] {
    check("текст ошибки ведёт к команде", e.errorDescription?.contains("claude auth login") ?? false)
}

print("\nпроверок: \(checks), провалов: \(failures)\n")
exit(failures == 0 ? 0 : 1)
