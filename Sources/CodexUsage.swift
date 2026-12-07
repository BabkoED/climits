import Foundation

// Лимиты Codex (OpenAI) - второй провайдер.
//
// ЗАЧЕМ. Антон 24.09.2026: «у climits может быть много провайдеров. Это
// мы пока только клод используем. Вдруг когда-то и кодекс проверим». Раз
// так, место под второго провайдера закладывается сейчас, пока в коде
// один, - а не когда придётся растаскивать Claude из каждой функции.
//
// ОТКУДА. Так же, как делает CodexBar (MIT) и сама программа Codex:
//   токен  - ~/.codex/auth.json (или $CODEX_HOME/auth.json), поле
//            tokens.access_token, рядом tokens.account_id;
//   запрос - GET https://chatgpt.com/backend-api/wham/usage,
//            Authorization: Bearer, ChatGPT-Account-Id;
//   ответ  - rate_limit.primary_window / secondary_window:
//            used_percent, reset_at (секунды эпохи), limit_window_seconds.
// Эндпоинт не документирован - ровно как у Claude. Поэтому разбор
// терпимый: одно переименованное поле гасит один лимит, а не весь показ.
//
// ЧЕГО НЕТ. Живой проверки этого запроса: разбор сверен только с формой
// ответа из тестов CodexBar. У Антона Codex живёт на моно, и его цифры
// с 1.24.0 едут снимком из журнала по ssh - см. remote() ниже. Новые версии Codex умеют
// держать вход в связке ключей вместо файла - такой вход здесь не виден,
// раздел просто не появится.
enum CodexAuth {
    static func path(env: [String: String] = ProcessInfo.processInfo.environment) -> URL {
        if let h = env["CODEX_HOME"], !h.isEmpty {
            return URL(fileURLWithPath: h).appendingPathComponent("auth.json")
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex/auth.json")
    }

    // «Стоит» - это есть ВХОД ПО ПОДПИСКЕ, а не просто файл. У того, кто
    // работает в Codex по ключу API, в auth.json лежит OPENAI_API_KEY, а
    // tokens пуст: лимитов подписки у него нет, и раздел с вечным «нет
    // входа» менял бы ему меню ни за что (ревью 1.20.0).
    static var installed: Bool {
        guard let d = try? Data(contentsOf: path()) else { return false }
        return parse(d) != nil
    }

    struct Token {
        let value: String
        let account: String?
    }

    // Токен НЕ пишется ни в лог, ни на экран. Отсюда он уходит только
    // в заголовок запроса к тому же OpenAI, которому и принадлежит.
    static func parse(_ data: Data) -> Token? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let t = root["tokens"] as? [String: Any] else { return nil }
        let tok = (t["access_token"] as? String) ?? (t["accessToken"] as? String) ?? ""
        guard !tok.isEmpty else { return nil }
        let acc = (t["account_id"] as? String) ?? (t["accountId"] as? String)
        return Token(value: tok, account: (acc?.isEmpty ?? true) ? nil : acc)
    }
}

// Откуда брать цифры Codex (1.24.0). Антон 06.12.2026: «У меня есть кодекс
// на маке установлен. Если можно настроить так, чтобы climits узнавали
// данные из моно, а не из мака, будет удобнее». Поэтому: есть машины в
// списке - Codex ТОЛЬКО с них, свой вход на маке не читается и к
// chatgpt.com с мака запрос не идёт вовсе (OpenAI у него - через VPN моно).
// Свой запрос остаётся тем, у кого удалённых машин нет.
enum CodexSource {
    enum Step: Equatable {
        case keep            // цифры с машины свежие или обход ещё идёт - ничего не делать
        case say(String)     // сказать причину, цифры (если были) держать
        case askAPI          // машин нет - свой запрос по входу этой машины
    }

    static func next(hasTargets: Bool, scanned: Bool, hasSnapshot: Bool, fresh: Bool) -> Step {
        guard hasTargets else { return .askAPI }
        if fresh || !scanned { return .keep }
        return .say(hasSnapshot
            ? L("машина с Codex давно не отвечала", "the Codex machine has not answered for a while")
            : L("Codex не найден на машинах из списка", "Codex not found on the listed machines"))
    }
}

enum CodexUsageParser {
    // Имя окна по его длине: «5 часов», «неделя». Длину говорит ответ, и
    // сочинять имя по ключу («primary») значило бы показать слово API.
    static func names(seconds: Double) -> (short: String, long: String) {
        let h = Int((seconds / 3600).rounded())
        if h == 168 { return (L("7д", "7d"), L("неделя", "week")) }
        if h >= 24 && h % 24 == 0 { return (L("\(h / 24)д", "\(h / 24)d"), L("\(h / 24) дн.", "\(h / 24) days")) }
        if h >= 1 { return (L("\(h)ч", "\(h)h"), L("\(h) ч", "\(h) h")) }
        return (L("окно", "window"), L("окно", "window"))
    }

    private static func date(_ w: [String: Any], now: Date) -> Date? {
        if let t = jsonNumber(w["reset_at"]) ?? jsonNumber(w["resets_at"]) {
            // Секунды, но на всякий случай и миллисекунды: число больше
            // 10^11 секундами - это 5000-й год.
            return Date(timeIntervalSince1970: t > 1e11 ? t / 1000 : t)
        }
        if let s = jsonNumber(w["reset_after_seconds"]) { return now.addingTimeInterval(s) }
        return nil
    }

    private static func bucket(_ w: [String: Any]?, key: String, prefix: String,
                               rank: Int, scoped: Bool, now: Date) -> Bucket? {
        guard let w = w, let pct = jsonNumber(w["used_percent"]) else { return nil }
        let len = jsonNumber(w["limit_window_seconds"])
        let n: (short: String, long: String) = len.map { names(seconds: $0) }
            ?? (short: L("окно", "window"), long: L("окно", "window"))
        var b = Bucket(key: key, short: n.short, long: prefix + n.long,
                       percent: max(0, min(1000, pct)), resetsAt: date(w, now: now),
                       isActive: false, rank: rank, severity: "normal")
        b.window = len
        b.scoped = scoped
        if scoped {
            // В виде строками короткое имя - единственное, что различает
            // лимиты, и «5ч» у модельного совпадало с общим (снимок
            // 1.20.0-c). Берём хвост названия модели: «...-Codex-Spark» -
            // «Spark», и приписываем окно, если оно не пятичасовое.
            let full = prefix.trimmingCharacters(in: CharacterSet(charactersIn: ", "))
            // Хвост после последнего дефиса - только если это слово: у
            // «GPT-5» хвост «5» читался бы как «5 часов».
            let last = full.split(separator: "-").last.map(String.init) ?? full
            let tail = last.contains(where: { $0.isLetter }) ? last : full
            let short = String(tail.prefix(8))
            b = Bucket(key: b.key, short: n.short == L("5ч", "5h") ? short : short + " " + n.short,
                       long: b.long, percent: b.percent, resetsAt: b.resetsAt,
                       isActive: false, rank: rank, severity: "normal",
                       window: len, scoped: true)
        }
        return b
    }

    struct Answer {
        let usage: Usage
        let plan: String?
    }

    // Роль окна - по его длине, а не по месту в ответе (1.25.2). На тарифе
    // self_serve_business_prolite (07.12.2026) Codex прислал одно окно - и
    // это неделя, в поле primary, а secondary пуст. По месту неделя вставала
    // в колонку пятичасового окна, под окно Claude, а колонка недели
    // пустовала. Ключ codex_secondary - всегда неделя, codex_primary -
    // всегда короткое окно: по ним строится трей, темп и уведомления.
    // Два окна - как раньше по месту: их роли ответ уже разводит сам.
    static func roles(_ p: [String: Any]?, _ s: [String: Any]?) -> (win: [String: Any]?, week: [String: Any]?) {
        func long(_ w: [String: Any]) -> Bool? {
            guard let sec = jsonNumber(w["limit_window_seconds"]) else { return nil }
            return sec >= 6 * 86400
        }
        if let p = p, s == nil, long(p) == true { return (nil, p) }
        if let s = s, p == nil, long(s) == false { return (s, nil) }
        return (p, s)
    }

    // Тариф словом: «team» - «Team», «self_serve_business_prolite» -
    // «Business Prolite». Приставка self_serve_ - способ оплаты, а не
    // тариф, и в шапке карточки только съедала бы место. Слова не
    // сочиняем: только снимаем приставку и разбиваем по подчёркиванию.
    static func planName(_ raw: String) -> String {
        var t = raw
        for pre in ["self_serve_", "self-serve-"] where t.lowercased().hasPrefix(pre) {
            t = String(t.dropFirst(pre.count))
        }
        let words = t.split(whereSeparator: { $0 == "_" || $0 == "-" || $0 == " " })
            .map { $0.prefix(1).uppercased() + $0.dropFirst() }
        return words.isEmpty ? raw : words.joined(separator: " ")
    }

    static func parse(_ data: Data, at now: Date = Date()) -> Answer? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return parse(root: root, body: String(data: data, encoding: .utf8) ?? "", at: now)
    }

    // Снимок с удалённой машины (1.24.0): последний token_count из журнала
    // Codex, его привозит RemoteScan. Форма своя - window_minutes и
    // resets_at, - поэтому перекладывается в форму wham/usage и идёт тем же
    // разбором: имена окон, ключи codex_primary/secondary, темп и
    // уведомления остаются общими.
    //
    // Время данных - время ХОДА Codex, а не опроса: между ходами цифры не
    // меняются, и «обновлено только что» про снимок трёхчасовой давности
    // было бы неправдой.
    //
    // Окно, чей сброс уже прошёл, показывается нулём: старые 47% после
    // сброса - неправда, а новый ход принёс бы новый снимок.
    static func remote(_ any: Any?, now: Date = Date()) -> Answer? {
        guard let obj = any as? [String: Any],
              let at = jsonNumber(obj["at"]) else { return nil }
        var rl: [String: Any] = [:]
        for (src, dst) in [("primary", "primary_window"), ("secondary", "secondary_window")] {
            guard let w = obj[src] as? [String: Any], let pct = jsonNumber(w["used_percent"]) else { continue }
            var out: [String: Any] = ["used_percent": pct]
            if let m = jsonNumber(w["window_minutes"]) { out["limit_window_seconds"] = m * 60 }
            if let r = jsonNumber(w["resets_at"]) {
                let t = r > 1e11 ? r / 1000 : r
                if t <= now.timeIntervalSince1970 {
                    out["used_percent"] = 0
                } else {
                    out["reset_at"] = t
                }
            }
            rl[dst] = out
        }
        guard !rl.isEmpty else { return nil }
        var root: [String: Any] = ["rate_limit": rl]
        if let p = obj["plan"] as? String { root["plan_type"] = p }
        guard let a = parse(root: root, body: "", at: now) else { return nil }
        let u = a.usage
        let when = Date(timeIntervalSince1970: at > 1e11 ? at / 1000 : at)
        return Answer(usage: Usage(buckets: u.buckets, extra: u.extra, fetchedAt: min(when, now),
                                   isStale: false, rawBody: ""),
                      plan: a.plan)
    }

    // Из нескольких машин - самый свежий снимок: лимит один на аккаунт, и
    // два раздела Codex с разными цифрами только путали бы.
    static func freshest(_ list: [(label: String, answer: Answer)]) -> (label: String, answer: Answer)? {
        return list.max(by: { $0.answer.usage.fetchedAt < $1.answer.usage.fetchedAt })
    }

    static func parse(root: [String: Any], body: String, at now: Date) -> Answer? {
        var buckets: [Bucket] = []
        let rl = root["rate_limit"] as? [String: Any]
        let (winW, weekW) = roles(rl?["primary_window"] as? [String: Any],
                                  rl?["secondary_window"] as? [String: Any])
        if let b = bucket(winW, key: "codex_primary",
                          prefix: "Codex, ", rank: 0, scoped: false, now: now) { buckets.append(b) }
        if let b = bucket(weekW, key: "codex_secondary",
                          prefix: "Codex, ", rank: 1, scoped: false, now: now) { buckets.append(b) }
        // Лимиты по моделям (GPT-5.3-Codex-Spark и подобные). Битый элемент
        // выпадает сам, соседей не трогает.
        for (i, x) in ((root["additional_rate_limits"] as? [[String: Any]]) ?? []).enumerated() {
            let name = (x["limit_name"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? "model \(i + 1)"
            let r = x["rate_limit"] as? [String: Any]
            if let b = bucket(r?["primary_window"] as? [String: Any], key: "codex_m\(i)_p",
                              prefix: name + ", ", rank: 2, scoped: true, now: now) { buckets.append(b) }
            if let b = bucket(r?["secondary_window"] as? [String: Any], key: "codex_m\(i)_s",
                              prefix: name + ", ", rank: 2, scoped: true, now: now) { buckets.append(b) }
        }
        guard !buckets.isEmpty else { return nil }
        let plan = (root["plan_type"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let extra = Extra(enabled: false, usedMinor: nil, limitMinor: nil, exponent: 2,
                          currency: "USD", percentGiven: nil)
        return Answer(usage: Usage(buckets: buckets, extra: extra, fetchedAt: now,
                                   isStale: false, rawBody: body),
                      plan: plan)
    }
}
