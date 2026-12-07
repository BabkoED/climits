import AppKit

// Иконка в строке меню и выпадающее меню.

final class MenuBarController: NSObject, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var timer: Timer?
    private var usage: Usage?
    // Лимиты Claude с машины (1.24.0): последний годный снимок и её ярлык.
    // claudeSource - откуда цифры на экране сейчас: nil - запрос этого мака.
    private var claudeRemote: (label: String, usage: Usage)?
    private var claudeSource: String?
    // Время последнего замера, записанного в историю: один и тот же снимок
    // приезжает с каждым обходом, а дубль замера исказил бы темп.
    private var lastRecordedAt: Date?
    // Обход машин в пути (везёт снимок Claude) и опрос, который ждёт его
    // вместо своего запроса: без этого на холодном старте мак успевал
    // сходить в связку ключей и зажечь «нет входа» до прихода снимка.
    private var remoteScanInFlight = false
    private var claudeWaitsScan = false
    // Последний обход шёл без цифр Claude, и окна денег взяты наугад
    // («сейчас минус 5 часов»): с первыми цифрами его надо повторить.
    private var windowsGuessed = false
    private var lastError: String?
    // Последняя ошибка лечится входом в Claude Code (1.23.0): тогда вверху
    // меню красная строка и кнопки «Войти в терминале» / «Скопировать
    // команду», а в трее - ключ перед цифрами. Строкой lastError этого не
    // различить: вид ошибки там уже потерян.
    private var needsLogin = false
    // После нажатия «Войти» - частая проверка, пока вход не подхватится:
    // в простое обычный опрос ходит раз в 15 минут, и цифры после входа
    // выглядели бы так же мёртво, как до него.
    private var loginWatch: Timer?
    private var loginWatchUntil: Date?
    private var settingsWindow: SettingsWindowController?
    // Один запрос в полёте. Без этого совпавшие поводы обновиться - таймер,
    // открытие меню и ⌘R одновременно - дают три параллельных запроса
    // к эндпоинту, который и от одного-то огрызается.
    private var inFlight = false
    // Деньги и локальная оценка считаются по файлам на диске, поэтому живут
    // отдельно от ответа API и обновляются в фоне.
    private var sessionWindow = WindowUsage()
    private var weeklyWindow = WindowUsage()
    private var localEstimate: WindowUsage?
    // Посуточный расход за неделю и границы этих суток - для столбиков.
    private var dailyWindows: [WindowUsage] = []
    private var dayCutoffs: [Date] = []
    // Расход за последний час - для темпа.
    private var lastHour = WindowUsage()
    // Ключ текущего окна берётся из ответа, а не зашивается литералом.
    private var sessionKey = "five_hour"
    private var scanning = false
    private var lastScan: Date?
    // Вторая машина: сколько машин попало в счёт и чем кончилась попытка.
    // Молча считать одну, когда настроены две, нельзя - цифра занижается
    // в разы, а выглядит так же убедительно.
    private var machines = 1
    // Ошибки по хостам, а не одна: машин может быть несколько, и молчать
    // про упавшую нельзя - её расход просто не войдёт в счёт.
    private var remoteErrors: [String: String] = [:]
    // Новая версия, если фоновая проверка её нашла.
    private var pendingUpdate: String?
    // Когда меню открывали в последний раз - вход умного опроса. Только
    // в памяти: после перезапуска «смотрел ли человек» неизвестно, и это
    // честно считается «давно».
    private var lastMenuOpen: Date?
    // Снимок меню в CI: сессии там подставлены руками, и перечитывать их
    // с диска нельзя - на машине CI их нет, и раздел ушёл бы из кадра.
    private var shotMode = false

    // Сессии: кто работает, кто ждёт ответа. Два источника лежат отдельно
    // намеренно. Свои читаются дёшево и прямо перед показом меню - это
    // несколько маленьких файлов, а не обход расшифровок. Серверные
    // приезжают раз в обход, вместе с деньгами, и между обходами
    // устаревают - поэтому их возраст в меню подписан, а свои считаются
    // текущими.
    private var localSessions: [AgentSession] = []
    private var remoteSessions: [AgentSession] = []
    // Нагрузка машин: удалённая приезжает раз в обход вместе с деньгами,
    // своя мерится прямо перед показом меню - она дёшева и обязана быть
    // текущей, раз человек смотрит на неё сейчас.
    //
    // Своя вернулась 17.09.2026 вместе с группировкой по машинам: в 1.10.1
    // её убрали, потому что строка памяти была одна и отвечала про сервер.
    // Теперь у каждой машины свой заголовок, и пустой он бесполезен.
    private var remoteMemory: [String: MachineMemory] = [:]
    private var localMemory = MachineMemory()


    // Куда ушли деньги за недельное окно - по разговорам. Считается тем
    // же проходом, что и сами деньги, - отдельного чтения не стоит.
    private var chats: [Transcripts.ChatUsage] = []
    private var sessions: [AgentSession] {
        return Sessions.sorted(localSessions + remoteSessions)
    }

    override init() {
        super.init()
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        statusItem.button?.title = "Claude \u{2026}"
        let menu = NSMenu()
        menu.delegate = self
        // Без этого macOS сама гасит пункты без действия: строки лимитов
        // рисовались бы серыми, и цвет по нагрузке пропал бы вместе с ними.
        menu.autoenablesItems = false
        statusItem.menu = menu
        NotificationCenter.default.addObserver(
            self, selector: #selector(prefsChanged), name: .climitsPrefsChanged, object: nil)
        refresh(force: false)
        rearmTimer()
        // Тихая проверка остаётся на первом пути - он проверен временем.
        // Sparkle поднимается только по галочке и только для установки.
        SparkleBridge.shared.startIfEnabled()
        // Прайс тянем при запуске, а не по таймеру: сутки живут дольше
        // любого сеанса, и второй раз за день это всё равно не сработает.
        // Перерисовка нужна - цены поменяли деньги в уже показанной строке.
        PricingFetch.refreshIfStale { [weak self] in self?.updateTitle() }
    }

    // --- обновление ---------------------------------------------------------
    private var ttl: TimeInterval {
        // Кэш живёт не меньше минуты, даже если пользователь выставил
        // обновление раз в минуту: совпавшие по времени поводы обновиться
        // (таймер, открытие меню, ⌘R) не должны превращаться в три запроса.
        //
        // В умном режиме кэш короче самой частой ступени (2 минуты): иначе
        // таймер срабатывал бы вовремя и получал кэш, то есть ступень
        // «смотрю в меню» на деле была бы пятиминутной.
        //
        // И в фиксированном - на десять секунд короче интервала. Найдено
        // ревью 24.09.2026, ошибка старше этой версии: кэш жил ровно
        // интервал, таймер срабатывал через интервал после ПРОШЛОГО
        // срабатывания, а кэш писался на время ответа позже - и каждый
        // второй опрос попадал в кэш. «Раз в 5 минут» было раз в 10.
        if Prefs.adaptiveRefresh { return AdaptiveRefresh.fastest - 10 }
        return max(50, TimeInterval(Prefs.refreshInterval) - 10)
    }

    // Сколько ждать до следующего опроса и почему.
    private func nextDelay() -> TimeInterval {
        guard Prefs.adaptiveRefresh else { return TimeInterval(Prefs.refreshInterval) }
        let info = ProcessInfo.processInfo
        let hot = info.thermalState == .serious || info.thermalState == .critical
        // Работает ли что-то - по всем машинам: сессия на сервере тратит тот
        // же лимит, что и своя. Крутящаяся считается работающей - она тратит.
        //
        // Раздел сессий выключен - свои сессии не читаются вовсе, и работа
        // была бы не видна (ревью 24.09.2026). Тогда читаем их здесь, только
        // ради признака: это десяток файлов по полкилобайта.
        let pool = localSessions.isEmpty ? Sessions.read() + remoteSessions : sessions
        let busy = pool.contains { $0.state == .busy || $0.loop != nil }
        let r = AdaptiveRefresh.next(.init(now: Date(), lastMenuOpen: lastMenuOpen,
                                           busySessions: busy,
                                           constrained: info.isLowPowerModeEnabled || hot))
        return r.delay
    }

    func rearmTimer() {
        timer?.invalidate()
        // Таймер одноразовый: в умном режиме каждый следующий срок свой,
        // а повторяющийся таймер держал бы первый выбранный навсегда.
        // Для фиксированного интервала это то же самое - перевзвод на
        // каждом срабатывании с тем же числом.
        let t = Timer.scheduledTimer(withTimeInterval: nextDelay(),
                                     repeats: false) { [weak self] _ in
            self?.refresh(force: false)
            self?.rearmTimer()
        }
        // Без .common иконка перестаёт обновляться, пока открыто меню или
        // пользователь тащит окно: обычный режим RunLoop на это время встаёт.
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func refresh(force: Bool) {
        // В снимке CI всё подставлено руками, а сети и ключа там нет: опрос
        // поставил бы lastError, и в трее кадра появилось бы «~».
        if shotMode { return }
        // Прайс проверяем и здесь, а не только при запуске. Приложение в
        // трее живёт неделями между перезапусками: с проверкой только на
        // старте «раз в сутки» означало бы «один раз за всё время работы»,
        // и цены после подорожания так и остались бы прошлыми. Сам вызов
        // дешёвый - смотрит отметку времени и обычно сразу возвращается.
        PricingFetch.refreshIfStale { [weak self] in self?.updateTitle() }
        // Новая версия - по тому же правилу, что и прайс: раньше проверка шла
        // только при запуске, а приложение живёт неделями, и выпуск не
        // замечался до перезапуска (ревью 09.10.2026). Порог в сутки живёт
        // внутри Updater, так что лишних запросов к GitHub это не даёт.
        checkUpdatesQuietly()
        // Статус Anthropic - по тем же поводам, со своим порогом в пять
        // минут. Перерисовка только когда он сменился.
        ServiceStatusFetch.claude.refreshIfDue { [weak self] in self?.updateTitle() }
        // Второй провайдер - независимо от первого: упавший Claude не
        // должен останавливать Codex и наоборот.
        // Обход машин везёт снимки Claude и Codex (1.24.0), поэтому идёт
        // и без ответа Claude, и до первого ответа вовсе: иначе мак без
        // входа так и не узнал бы цифр с машины. Порог в две минуты внутри
        // обхода не даст частить.
        if !Prefs.remoteTargets().isEmpty { rescanTranscripts(for: usage) }
        if Prefs.codexEnabled {
            CodexAPI.status.refreshIfDue { }
            CodexAPI.shared.refreshIfDue(ttl: ttl, force: force) { [weak self] in
                let c = CodexAPI.shared
                if c.lastError == nil, let u = c.usage { Notifier.check(u) }
                self?.updateTitle()
            }
        }
        // Снимок Claude с машины свежий - берём его, а связку ключей и
        // Anthropic с мака не трогаем вовсе. Устарел - спрашиваем сами.
        if let r = claudeRemote, ClaudeSource.fresh(r.usage) {
            applyClaude(r.usage, source: r.label)
            refreshLocalSessions()
            updateTitle()
            return
        }
        // Обход машин в пути - ждём его снимка, а не идём к Anthropic сами.
        // Вернётся без годного снимка - сам и спросит (fetchClaudeHere).
        // Обход не стартовал из-за порога в две минуты - ждать нечего.
        if remoteScanInFlight {
            claudeWaitsScan = true
            refreshLocalSessions()
            updateTitle()
            return
        }
        fetchClaudeHere(force: force)
    }

    // Свой запрос лимитов Claude - по входу на этом маке.
    private func fetchClaudeHere(force: Bool) {
        if inFlight { return }
        inFlight = true
        UsageAPI.shared.fetch(ttl: ttl, force: force) { [weak self] result in
            guard let self = self else { return }
            self.inFlight = false
            switch result {
            case .success(let u):
                self.applyClaude(u, source: nil)
            case .failure(let e):
                // Прежние цифры не выбрасываем: если сеть моргнула, честнее
                // оставить их на экране и приписать причину в меню.
                self.lastError = e.errorDescription
                self.needsLogin = e.needsLogin
                // Ни ответа, ни кэша - остаётся посчитать по расшифровкам.
                // Это оценка расхода, а не остаток лимита, и подписана так же.
                if self.usage == nil { self.rescanLocalOnly() }
            }
            self.refreshLocalSessions()
            self.updateTitle()
        }
    }

    // Ответ Claude - свой или снимок с машины - применяется одним путём.
    private func applyClaude(_ u: Usage, source: String?) {
        usage = u
        claudeSource = source
        lastError = nil
        needsLogin = false
        stopLoginWatch()
        localEstimate = nil
        // Замер процентов кладём ВСЕГДА, даже когда история выключена:
        // включить её и увидеть пустоту - значит ждать ещё час, пока
        // накопится наклон. Файл от этого прирастает парой сотен байт
        // в час, и это дешевле, чем час без ответа. Один и тот же снимок
        // с машины - один замер.
        if lastRecordedAt != u.fetchedAt {
            lastRecordedAt = u.fetchedAt
            History.record(u.buckets.map {
                PctSample(at: u.fetchedAt, key: $0.key, pct: $0.pct)
            })
        }
        Notifier.check(u)
        rescanTranscripts(for: u, force: windowsGuessed)
    }

    // Свои сессии - десяток файлов по полкилобайта в ~/.claude/sessions.
    // Это не обход расшифровок, порога между чтениями здесь не нужно:
    // на живой машине весь каталог читается быстрее, чем перерисовывается
    // строка меню. Отдельная функция, а не строка внутри updateTitle,
    // чтобы чтение файлов не оказалось внутри отрисовки.
    private func refreshLocalSessions() {
        guard !shotMode else { return }
        guard Prefs.showSessions || Prefs.effectiveTemplate.contains("{sessions}") else {
            localSessions = []
            localMemory = MachineMemory()
            return
        }
        localMemory = Sessions.machineMemory()
        // Дочитывание по расшифровкам стоит дороже самих файлов сессий -
        // полмегабайта хвоста на живую сессию против полукилобайта, -
        // но идёт по тому же поводу и в том же потоке: на десятке сессий
        // это единицы миллисекунд, порога между чтениями оно не требует.
        localSessions = Sessions.enrich(Sessions.read(),
                                        watchLoops: Prefs.watchLoops,
                                        showActivity: Prefs.showActivity)
        // Про кручение сообщаем здесь, а не при показе меню: смысл сторожа
        // в том, чтобы сказать РАНЬШЕ, чем человек сам заглянет. Удалённые
        // сессии сюда входят - их тревогу посчитала та сторона, и она
        // такая же настоящая.
        Notifier.checkLoops(localSessions + remoteSessions)
    }

    // Разбор расшифровок - это чтение файлов, иногда сотен мегабайт. В
    // главном потоке это подвесило бы строку меню на секунды.
    //
    // Реже, чем раз в две минуты, не пересчитываем: обход дерева проектов -
    // это десятки мегабайт чтения, а таймер, открытие меню и ⌘R дают поводов
    // куда чаще. Замер на живой машине: 61 МБ и 222 файла за один проход.
    private static let rescanGap: TimeInterval = 120

    private func rescanTranscripts(for u: Usage?, force: Bool = false) {
        // Codex с машин (1.24.0) едет тем же обходом - без него при
        // выключенных деньгах раздел Codex так и стоял бы пустым.
        guard Prefs.showMoney || Prefs.showTokens || Prefs.showHistory || Prefs.codexEnabled
                || !Prefs.remoteTargets().isEmpty else { return }
        if scanning { return }
        if !force, let last = lastScan, Date().timeIntervalSince(last) < MenuBarController.rescanGap {
            return
        }
        sessionKey = u?.session?.key ?? "five_hour"
        let sessionStart = u?.session.map { Money.windowStart(for: $0, isSession: true) }
            ?? Date().addingTimeInterval(-5 * 3600)
        let weeklyStart = u?.bucket("seven_day").map { Money.windowStart(for: $0, isSession: false) }
            ?? Date().addingTimeInterval(-7 * 86400)

        // Суточные границы и последний час идут тем же проходом по файлам:
        // передать восемь границ вместо двух стоит столько же, сколько две,
        // а второй обход - это те же десятки мегабайт чтения заново.
        let days = Prefs.showHistory ? Trend.dayCutoffs(days: 7) : []
        let burnStart = Date().addingTimeInterval(-3600)
        var cutoffs = [sessionStart, weeklyStart]
        cutoffs += days
        if Prefs.showHistory { cutoffs.append(burnStart) }

        scanning = true
        windowsGuessed = (u == nil)
        let targets = Prefs.remoteTargets()
        remoteScanInFlight = !targets.isEmpty
        DispatchQueue.global(qos: .utility).async { [weak self] in
            // Разбивка по проектам - за НЕДЕЛЬНОЕ окно (в списке границ
            // оно второе). Пятичасовое на этот вопрос не отвечает: в нём
            // обычно один проект, и разбивка показывала бы сама себя.
            var byChat: [String: WindowUsage] = [:]
            var w = Transcripts.usage(cutoffs: cutoffs, projects: &byChat, projectsWindow: 1)

            // Удалённые машины считаются тем же способом каждая на своей
            // стороне и складываются сюда. Ошибки не глотаем: без них
            // «считаю все» и «одна не ответила» выглядят одинаково.
            //
            // Хосты опрашиваются ПАРАЛЛЕЛЬНО. Последовательно три хоста при
            // сторожевом таймере в минуту дают три минуты худшего случая -
            // дольше, чем порог между обходами, то есть обход не успевал бы
            // закончиться до следующего. Работа здесь целиком в ожидании
            // сети, так что параллель ничего не стоит.
            var answers: [String: Result<RemoteScan.Answer, RemoteScan.Failure>] = [:]
            if !targets.isEmpty {
                let lock = NSLock()
                let group = DispatchGroup()
                for t in targets {
                    group.enter()
                    DispatchQueue.global(qos: .utility).async {
                        let r = RemoteScan.usage(host: t.host, path: t.path, cutoffs: cutoffs,
                                                 wantActivity: Prefs.showActivity,
                                                 projectsWindow: Prefs.showSpendByChat ? 1 : -1)
                        lock.lock(); answers[t.host] = r; lock.unlock()
                        group.leave()
                    }
                }
                group.wait()
            }

            // Складываем в порядке списка, а не в порядке ответов: иначе
            // одни и те же числа приходили бы разными между обходами.
            var machines = 1
            var errs: [String: String] = [:]
            var remoteSessions: [AgentSession] = []
            var remoteMemory: [String: MachineMemory] = [:]
            var codexSnaps: [(label: String, answer: CodexUsageParser.Answer)] = []
            var claudeSnaps: [(label: String, snap: ClaudeSnapshot)] = []
            for t in targets {
                switch answers[t.host] {
                case .success(let r) where r.windows.count == w.count:
                    for i in w.indices { w[i] = w[i] + r.windows[i] }
                    machines += 1
                    // Подписываем ЯРЛЫКОМ, а не адресом: голый IP занимает
                    // тринадцать знаков в каждой строке сессии, и человеку
                    // они ничего не говорят - он и так знает, какой это
                    // сервер. Ярлык берётся из настройки, иначе из
                    // ~/.ssh/config, иначе остаётся сам адрес.
                    let shown = t.label.isEmpty ? SSHConfig.label(for: t.host) : t.label
                    remoteSessions += r.sessions.map { s -> AgentSession in
                        var out = s
                        out.machine = shown
                        return out
                    }
                    if !r.memory.isEmpty { remoteMemory[shown] = r.memory }
                    if let c = r.codex { codexSnaps.append((label: shown, answer: c)) }
                    if let c = r.claude { claudeSnaps.append((label: shown, snap: c)) }
                    // Проекты с той машины кладутся в ту же корзину, что и
                    // свои: один проект, над которым работают с двух машин,
                    // должен дать одну строку с общей суммой, а не две.
                    for (key, w) in r.projects {
                        byChat[key] = (byChat[key] ?? WindowUsage()) + w
                    }
                case .success:
                    errs[t.host] = L("ответ не по форме", "malformed answer")
                case .failure(let e):
                    errs[t.host] = e.text
                case nil:
                    break
                }
            }

            DispatchQueue.main.async {
                guard let self = self else { return }
                self.scanning = false
                self.lastScan = Date()
                self.remoteScanInFlight = false
                let waited = self.claudeWaitsScan
                self.claudeWaitsScan = false
                defer {
                    // Опрос ждал этот обход, а годного снимка нет - свой запрос.
                    if waited, !ClaudeSource.fresh(self.claudeRemote?.usage) {
                        self.fetchClaudeHere(force: false)
                    }
                    // Окна были наугад, а цифры уже есть - пересчитать сразу.
                    if self.windowsGuessed, let u = self.usage {
                        self.rescanTranscripts(for: u, force: true)
                    }
                }
                self.machines = machines
                self.remoteErrors = errs
                self.remoteSessions = remoteSessions
                self.remoteMemory = remoteMemory
                CodexAPI.shared.remoteScanned = true
                // Claude с машин (1.24.0): самый свежий годный снимок. Новее
                // того, что на экране, - сразу на экран; иначе он ждёт
                // следующего опроса и заменит запрос с мака.
                if let best = ClaudeSource.freshest(claudeSnaps),
                   let cu = ClaudeSource.usable(best.snap) {
                    self.claudeRemote = (label: best.label, usage: cu)
                    if self.usage == nil || cu.fetchedAt > (self.usage?.fetchedAt ?? .distantPast)
                        || self.lastError != nil {
                        self.applyClaude(cu, source: best.label)
                    }
                }
                // Codex с машин (1.24.0): самый свежий снимок из всех.
                if Prefs.codexEnabled, let best = CodexUsageParser.freshest(codexSnaps) {
                    CodexAPI.shared.acceptRemote(best.answer, from: best.label)
                    Notifier.check(best.answer.usage)
                }
                self.chats = Transcripts.named(byChat, top: Prefs.maxChats)
                guard w.count == cutoffs.count, w.count >= 2 else { return }
                self.sessionWindow = w[0]
                self.weeklyWindow = w[1]
                if !days.isEmpty, w.count == 2 + days.count + 1 {
                    self.dayCutoffs = days
                    self.dailyWindows = Trend.split(Array(w[2..<(2 + days.count)]))
                    self.lastHour = w[w.count - 1]
                }
                // Без этого макрос {money} в строке меню пуст при запуске
                // и потом всегда отстаёт на одно обновление: цифры пришли,
                // а перерисовать никто не попросил.
                self.updateTitle()
            }
        }
    }

    private func rescanLocalOnly() {
        if scanning { return }
        scanning = true
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let w = Transcripts.usage(since: Date().addingTimeInterval(-5 * 3600))
            DispatchQueue.main.async {
                self?.scanning = false
                self?.localEstimate = w
            }
        }
    }

    // Какое окно расшифровок относится к этому лимиту.
    private func window(for b: Bucket) -> WindowUsage {
        return b.key == sessionKey ? sessionWindow : weeklyWindow
    }

    @objc private func prefsChanged() {
        rearmTimer()
        // Включили «Деньги» - считаем сразу, не дожидаясь таймера. Иначе
        // галочка выглядит так, будто ничего не делает.
        if Prefs.showMoney || Prefs.showTokens, let u = usage {
            rescanTranscripts(for: u, force: true)
        }
        updateTitle()
    }

    // --- строка в трее ------------------------------------------------------
    private func updateTitle() {
        guard let button = statusItem.button else { return }
        BarTitle.codex = Prefs.codexEnabled && Prefs.codexInBar ? CodexAPI.shared.usage : nil
        // Знак сбоя в трее - по своему, более узкому правилу, чем строка
        // в меню (1.23.0): только Claude Code и API. Сбои одного claude.ai
        // держали его днями при рабочем Claude Code.
        let alarm = Prefs.showServiceStatus ? ServiceStatusFetch.claude.barAlarm : nil
        // Нет входа - ключ перед цифрами. Не ⚠: тот уже значит «сбой у
        // Anthropic», а здесь чинить надо у себя.
        let key = needsLogin ? "\u{1F511} " : ""
        // Цвет сбоя - СВОЙ, фиолетовый, вне светофора лимитов. Проверено
        // снимком: красная точка на красном кольце читалась как часть
        // кольца, и сигнал «это у них, а не у тебя» пропадал ровно тогда,
        // когда он нужнее всего - при упёршемся лимите.
        let badge: NSColor? = alarm.map { _ in Palette.serviceAlarm }
        guard let u = usage else {
            button.image = nil
            button.imagePosition = .noImage
            button.attributedTitle = NSAttributedString(
                string: key + (alarm != nil ? "\u{26A0} " : "")
                    + (lastError == nil ? "Claude \u{2026}" : "Claude ?"),
                attributes: [.foregroundColor: badge ?? NSColor.secondaryLabelColor])
            return
        }
        let money = (Prefs.showMoney ? u.session.map { Money.view(for: $0, in: sessionWindow) } : nil)
        let tokens = (Prefs.showTokens ? u.session.map { Money.tokens(for: $0, in: sessionWindow) } : nil)
        let template = Prefs.effectiveTemplate

        // Кольцо занимает место кружка, а не добавляется к нему: макрос
        // {icon} отдаётся пустым, и он схлопывается вместе со своим
        // разделителем. Иначе в строке стояли бы оба - и картинка, и знак.
        let ring = Prefs.barRing && template.contains("{icon}")
        let trailing = template.trimmingCharacters(in: .whitespaces).hasSuffix("{icon}")
        let stale = u.isStale || lastError != nil
        // Строка меню остаётся нейтральной, пока всё спокойно: цветом
        // в строке меню стоит тревожить только по делу.
        let color = u.worst.map { Palette.titleColor(for: $0) } ?? NSColor.labelColor

        // ПО СИСТЕМАМ (1.25.0): Claude над Codex, окно и неделя колонками.
        // Поверх шаблона: его строка возвращается, как только галочку
        // сняли или Codex замолчал.
        // «Codex и в строке меню» снята - в сетке остаётся один Claude.
        let cxNow = Prefs.codexEnabled && Prefs.codexInBar ? CodexAPI.shared.usage : nil
        if Prefs.barBySystem, Prefs.codexEnabled,
           let grid = BarGrid.grid(Prefs.gridSpec, claude: u, codex: cxNow, stale: stale,
                                   codexStale: CodexAPI.shared.lastError != nil) {
            let gridRing = Prefs.gridRing
            var prefix = key
            if alarm != nil && !gridRing { prefix = "\u{26A0} " + prefix }
            button.image = BarImage.grid(grid, icon: gridRing ? .ring(u.worst?.pct ?? 0) : .none,
                                         height: NSStatusBar.system.thickness,
                                         badge: gridRing ? badge : nil,
                                         prefix: prefix, ringColor: color)
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString(string: "")
            let spoken = BarGrid.spoken(Prefs.gridSpec, claude: u, codex: cxNow)
            button.toolTip = spoken
            button.setAccessibilityLabel(spoken)
            return
        }

        // ДВЕ СТРОКИ (1.22.0): окно над неделей, мелким шрифтом, картинкой
        // у кнопки - см. BarImage. Значок встаёт слева от обеих строк, а не
        // в начало первой: так он читается как значок всей строки.
        let lines = BarTitle.lines(template, usage: u,
                                   money: money ?? nil, tokens: tokens ?? nil,
                                   sessions: Sessions.summary(sessions),
                                   iconGlyph: "", stale: stale)
        if lines.count > 1 {
            let pct = u.worst?.pct ?? 0
            let icon: BarImage.Icon = !template.contains("{icon}") ? .none
                : (Prefs.barRing ? .ring(pct) : .glyph(Fmt.icon(for: pct)))
            var shown = lines
            // Без кольца точку сбоя рисовать не на чем - говорит знак в тексте.
            if alarm != nil && !ring { shown[0] = "\u{26A0} " + shown[0] }
            if needsLogin { shown[0] = key + shown[0] }
            button.image = BarImage.image(lines: shown, color: color, icon: icon,
                                          height: NSStatusBar.system.thickness,
                                          badge: ring ? badge : nil, trailing: trailing,
                                          titled: BarTitle.isTitled(template))
            button.imagePosition = .imageOnly
            button.attributedTitle = NSAttributedString(string: "")
            // Заголовка у кнопки нет - читалке экрана цифры отдаются словами,
            // наведению - подсказкой.
            let spoken = lines.joined(separator: " \u{00B7} ")
            button.toolTip = spoken
            button.setAccessibilityLabel(spoken)
            return
        }
        button.toolTip = nil
        button.setAccessibilityLabel(nil)
        // Одна строка - из того же разбора по строкам, что решал, одна она
        // или две: решение и показ по разным спискам давали «◑\n62%» в
        // однострочном заголовке, когда до {br} стоял один значок (ревью
        // 10.10.2026). Здесь значок - знаком в тексте, если он не кольцо.
        //
        // Несвежие - и когда ответ взят из кэша, и когда последний запрос
        // не прошёл: цифры тогда прежние, а сами они об этом не знают. До
        // 1.21.0 после 401 трей показывал их как живые (ревью 09.10.2026).
        var text = BarTitle.lines(template, usage: u,
                                  money: money ?? nil, tokens: tokens ?? nil,
                                  sessions: Sessions.summary(sessions),
                                  iconGlyph: ring ? "" : nil,
                                  stale: stale).joined(separator: " ")
        // Без кольца точку рисовать не на чем - сбой говорит знак в тексте.
        // Два знака места, и только пока сбой идёт.
        if alarm != nil && !ring { text = "\u{26A0} " + text }
        text = key + text
        button.attributedTitle = NSAttributedString(string: text, attributes: [
            .foregroundColor: color,
            .font: Palette.barFont,
        ])

        if ring {
            // С какой стороны строки стоял знак, с той стороны встаёт и
            // кольцо. Шаблон по умолчанию начинается с {icon}, но свой
            // формат может кончаться им - и переносить кольцо молча
            // в начало значит переставить человеку его же строку.
            button.image = RingBar.image(percent: u.worst?.pct ?? 0, color: color,
                                         font: Palette.barFont, trailing: trailing,
                                         badge: badge)
            button.imagePosition = trailing ? .imageTrailing : .imageLeading
        } else {
            // Снимать обязательно: галочку можно выключить на живом
            // приложении, и картинка от прошлой отрисовки осталась бы
            // висеть рядом со знаком.
            button.image = nil
            button.imagePosition = .noImage
        }
    }

    // --- меню ---------------------------------------------------------------
    // Открытие меню - хороший повод освежить данные: человек смотрит именно
    // сейчас. Порог между запросами внутри fetch всё равно не даст частить.
    func menuWillOpen(_ menu: NSMenu) {
        lastMenuOpen = Date()
        refresh(force: false)
        // Смотрит - значит ближайший опрос переносится на самую частую
        // ступень, а не ждёт пятнадцатиминутного срока из простоя.
        if Prefs.adaptiveRefresh { rearmTimer() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        // Сессии читаются ЗДЕСЬ, до сборки меню. Ответ сети может прийти из
        // кэша и до файлов не дойти, а «ждёт меня», устаревшее на пять
        // минут, - ровно та цифра, ради которой меню и открывают.
        //
        // До 1.21.0 чтение стояло в menuWillOpen, а AppKit зовёт его ПОСЛЕ
        // menuNeedsUpdate. Доказано снимком CI: в кадре были подставные
        // сессии, хотя menuWillOpen их перечитывал. То есть свежее чтение
        // доставалось только следующему открытию, а это открытие показывало
        // прошлый опрос - в простое до 15 минут (ревью 09.10.2026).
        refreshLocalSessions()
        menu.removeAllItems()

        // Нет входа - первой строкой, выше даже сбоя: это чинится здесь и
        // сейчас, одной командой, и объясняет замершие цифры ниже.
        if needsLogin {
            let what = usage.map {
                L("Нет входа в Claude - цифры от \(Fmt.hhmm($0.fetchedAt)) не обновляются",
                  "Not logged in to Claude - numbers from \(Fmt.hhmm($0.fetchedAt)) are frozen")
            } ?? L("Нет входа в Claude - лимиты не загружаются",
                   "Not logged in to Claude - limits can't load")
            let head = NSMenuItem(title: what, action: nil, keyEquivalent: "")
            head.isEnabled = true
            head.attributedTitle = NSAttributedString(string: "\u{1F511} " + what, attributes: [
                .foregroundColor: NSColor.systemRed,
                .font: NSFont.systemFont(ofSize: CGFloat(Prefs.menuFontSize)),
            ])
            menu.addItem(head)
            if let e = lastError { menu.addItem(dim(Fmt.clip(e, 60))) }
            menu.addItem(action(L("Войти в терминале\u{2026}", "Log in via Terminal\u{2026}"),
                                #selector(openLoginTerminal), key: ""))
            menu.addItem(action(L("Скопировать команду: \(LoginHelp.command)",
                                  "Copy command: \(LoginHelp.command)"),
                                #selector(copyLoginCommand), key: ""))
            menu.addItem(.separator())
        }

        // Сбой у Anthropic - первой строкой, выше любых цифр: он объясняет
        // всё, что ниже может выглядеть странно. Клик открывает страницу.
        if Prefs.showServiceStatus, let st = ServiceStatusFetch.claude.alarm {
            let color = Palette.serviceAlarm
            // Обрезка обязательна: строка сбоя оказалась самой широкой
            // в меню и раздвигала его целиком (снимок 1.19.0-a). Полное
            // название - на странице статуса, клик ведёт туда.
            let i = action("\u{26A0} Anthropic: " + Fmt.clip(st.line, 40), #selector(openStatus), key: "")
            i.attributedTitle = NSAttributedString(string: i.title, attributes: [
                .foregroundColor: color,
                .font: NSFont.systemFont(ofSize: CGFloat(Prefs.menuFontSize)),
            ])
            menu.addItem(i)
            if !st.components.isEmpty {
                // Слово по состоянию компонента, а не «не работает» на всё:
                // «claude.ai - с перебоями» (1.23.0).
                menu.addItem(dim(Fmt.clip(st.affectedLine, 52)))
            }
            menu.addItem(.separator())
        }

        if let u = usage, Prefs.menuCards {
            // Вид карточками (1.20.0). Несвежесть - подписью в шапке, а не
            // отдельной строкой: шапка для того и стоит, чтобы сказать,
            // насколько цифрам ниже можно верить.
            menu.addItem(cardItem(HeaderCardView(headerCard(u))))
            // Указатель «упрётся первым» - только когда лимитов больше
            // одного: у единственного он ничего не выделяет.
            let first = u.buckets.count > 1 ? u.active?.key : nil
            let weekReset = u.bucket("seven_day")?.resetsAt
            for b in u.buckets {
                menu.addItem(cardItem(LimitCardView(limitCard(b, first: b.key == first,
                                                              weekReset: weekReset))))
            }
            menu.addItem(.separator())
            menu.addItem(cardItem(LimitCardView(extraCard(u.extra))))
            // Оговорки про деньги - сразу под лимитами Claude: они про его
            // расшифровки, и под разделом Codex читались как про Codex.
            moneyNotes(into: menu)
            for item in codexSection(cards: true, cols: nil) { menu.addItem(item) }
            if Prefs.showHistory {
                menu.addItem(.separator())
                for line in historyRows(u) { menu.addItem(plain(line)) }
            }
            for item in chatRows() { menu.addItem(item) }
            for item in sessionRows() { menu.addItem(item) }
        } else if let u = usage {
            // Нет входа - причина уже наверху меню, своим блоком.
            if (u.isStale || lastError != nil) && !needsLogin {
                menu.addItem(dim(staleNote(u)))
                if let next = UsageAPI.shared.nextAttemptAt {
                    menu.addItem(dim(L("пробую снова в \(Fmt.hhmm(next))",
                                       "next attempt at \(Fmt.hhmm(next))")))
                }
                menu.addItem(.separator())
            }
            // «Сверх лимита» участвует в подсчёте колонки наравне со
            // строками лимитов: он стоит в тех же колонках, и если считать
            // ширину без него, его собственное имя налезет на процент.
            // Верхняя граница обязательна: без неё ширина меню зависит от
            // того, как Anthropic назовёт следующую модель. См. Fmt.clip.
            let nameCells = min(MenuBarController.nameLimit,
                                (u.buckets.map { $0.short.count } + [extraName.count]
                                 + codexShortNames.map { $0.count }).max() ?? 4)
            let cols = columns(nameCells: nameCells, font: Palette.menuFont)
            for b in u.buckets {
                menu.addItem(row(for: b, active: u.active?.key == b.key, cols: cols))
            }
            menu.addItem(.separator())
            menu.addItem(extraRow(u.extra, cols: cols))
            moneyNotes(into: menu)
            for item in codexSection(cards: false, cols: cols) { menu.addItem(item) }
            if Prefs.showHistory {
                menu.addItem(.separator())
                for line in historyRows(u) { menu.addItem(plain(line)) }
            }
            for item in chatRows() { menu.addItem(item) }
            for item in sessionRows() { menu.addItem(item) }
        } else if let err = lastError {
            defer { for item in codexSection(cards: Prefs.menuCards, cols: nil) { menu.addItem(item) } }
            if !needsLogin {
                let i = NSMenuItem(title: err, action: nil, keyEquivalent: "")
                i.isEnabled = true
                i.attributedTitle = NSAttributedString(string: err,
                    attributes: [.foregroundColor: NSColor.systemRed])
                menu.addItem(i)
            }
            if let next = UsageAPI.shared.nextAttemptAt {
                menu.addItem(dim(L("пробую снова в \(Fmt.hhmm(next))",
                                   "next attempt at \(Fmt.hhmm(next))")))
            }
            // Ни ответа, ни сохранённых цифр. Показать хоть что-то полезнее,
            // чем показать ничего, - но это расход, а не остаток лимита,
            // и подписано именно так.
            if let est = localEstimate, !est.isEmpty {
                menu.addItem(.separator())
                menu.addItem(dim(L("Оценка по расшифровкам, за последние 5 часов",
                                   "Estimate from transcripts, last 5 hours")))
                let tt = est.totals
                menu.addItem(plain(L("запросов: \(tt.requests)", "requests: \(tt.requests)")))
                menu.addItem(plain(L("токенов: \(Fmt.compact(tt.total))",
                                     "tokens: \(Fmt.compact(tt.total))")))
                if Prefs.showMoney {
                    menu.addItem(plain(L("по прайсу API: \u{2248}\(MoneyView.money(est.cost))",
                                         "at API prices: \u{2248}\(MoneyView.money(est.cost))")))
                }
                menu.addItem(dim(L("только эта машина, лимита это не заменяет",
                                   "this machine only - not a substitute for the limit")))
            }
        } else {
            menu.addItem(dim(L("загружаю\u{2026}", "loading\u{2026}")))
            for item in codexSection(cards: Prefs.menuCards, cols: nil) { menu.addItem(item) }
        }

        menu.addItem(.separator())
        menu.addItem(action(L("Обновить", "Refresh"), #selector(doRefresh), key: "r"))
        menu.addItem(action(L("Настройки\u{2026}", "Settings\u{2026}"), #selector(openSettings), key: ","))
        menu.addItem(action(L("Открыть claude.ai/usage", "Open claude.ai/usage"), #selector(openWeb), key: ""))
        menu.addItem(action(L("Статус Anthropic", "Anthropic status"), #selector(openStatus), key: ""))
        // Переключатель прямо в меню, а не только в настройках: на
        // демонстрации экрана лезть в окно настроек некогда.
        let priv = action(L("Скрыть личное", "Hide personal info"), #selector(togglePrivacy), key: "")
        priv.state = Prefs.privacyMode ? .on : .off
        menu.addItem(priv)
        menu.addItem(.separator())
        if let v = pendingUpdate {
            menu.addItem(dim(L("вышла версия \(v)", "version \(v) is out")))
        }
        // ОДИН пункт. Каким путём проверять - забота приложения, не человека.
        //
        // Сначала их было два, и причина была настоящей: я не мог отличить
        // отказ Sparkle от нормального «версия последняя», а переключаться
        // вслепую значило дёргать второй обновлятор на каждом спокойном
        // ответе. Различие нашлось - Sparkle сообщает эти два случая разными
        // вызовами делегата, - и второй пункт стал лишним выбором, которого
        // человек делать не должен.
        //
        // Выключить Sparkle совсем по-прежнему можно, но галочкой в
        // настройках, а не вторым пунктом в меню: это настройка, а не
        // ежедневное решение.
        menu.addItem(action(L("Проверить обновления\u{2026}", "Check for updates\u{2026}"),
                            #selector(checkUpdates), key: ""))
        // Об отказе Sparkle молчать нельзя даже теперь, когда он не мешает
        // обновиться: иначе «работает» и «молча падает каждый раз, а
        // обновляет запасной» выглядят одинаково, и поломка живёт годами.
        // Подпись обновления не сошлась - красным: это не сбой сети, а повод
        // разобраться, и запасной путь здесь намеренно не открывался.
        if case .refused(let e) = SparkleBridge.shared.state {
            let i = dim(L("обновление остановлено - подпись не сошлась: \(Fmt.clip(e, 24))",
                          "update stopped - signature mismatch: \(Fmt.clip(e, 24))"))
            i.attributedTitle = NSAttributedString(string: i.title, attributes: [
                .font: NSFont.systemFont(ofSize: 11),
                .foregroundColor: NSColor.systemRed,
            ])
            menu.addItem(i)
        }
        if case .failed(let e) = SparkleBridge.shared.state {
            menu.addItem(dim(L("Sparkle не смог, шёл через GitHub: \(Fmt.clip(e, 32))",
                               "Sparkle failed, used GitHub: \(Fmt.clip(e, 32))")))
        }
        menu.addItem(.separator())
        menu.addItem(action(L("Выйти", "Quit"), #selector(quit), key: "q"))
    }

    // Оговорки к деньгам и токенам - общие для обоих видов меню.
    private func moneyNotes(into menu: NSMenu) {
        guard Prefs.showMoney || Prefs.showTokens else { return }
        menu.addItem(dim(estimateNote()))
        for (host, e) in remoteErrors.sorted(by: { $0.key < $1.key }) {
            menu.addItem(dim(L("\(host) не ответил: \(e)",
                               "\(host) did not answer: \(e)")))
        }
        // Флаги, которые до этого собирались и никуда не попадали.
        // Собирать и не показывать - хуже, чем не собирать: в коде
        // выглядит как учтённое, а человек об этом не узнаёт.
        let unknown = sessionWindow.unknownModels.union(weeklyWindow.unknownModels)
        if !unknown.isEmpty {
            let list = unknown.sorted().joined(separator: ", ")
            menu.addItem(dim(L("нет цены для \(list) - считаю по Sonnet",
                               "no price for \(list) - counted as Sonnet")))
        }
        if sessionWindow.truncated || weeklyWindow.truncated {
            menu.addItem(dim(L("история не прочитана целиком - итог занижен",
                               "history not read in full - the total is understated")))
        }
    }

    // --- Codex ---------------------------------------------------------------

    // Короткие имена лимитов Codex - в общий счёт колонки вида строками:
    // «Spark 7д» длиннее любого имени Claude и наезжал бы на процент.
    private var codexShortNames: [String] {
        guard Prefs.codexEnabled, let u = CodexAPI.shared.usage else { return [] }
        return u.buckets.map { $0.short }
    }

    // Раздел второго провайдера. Пуст, пока Codex не включён: у кого его
    // нет, меню не меняется вовсе.
    private func codexSection(cards: Bool, cols: Columns?) -> [NSMenuItem] {
        guard Prefs.codexEnabled else { return [] }
        let api = CodexAPI.shared
        var out: [NSMenuItem] = [.separator()]
        if Prefs.showServiceStatus, let st = CodexAPI.status.alarm {
            let i = action("\u{26A0} OpenAI: " + Fmt.clip(st.line, 40), #selector(openOpenAIStatus), key: "")
            i.attributedTitle = NSAttributedString(string: i.title, attributes: [
                .foregroundColor: Palette.serviceAlarm,
                .font: NSFont.systemFont(ofSize: CGFloat(Prefs.menuFontSize)),
            ])
            out.append(i)
        }
        let plan = api.plan.map { CodexUsageParser.planName($0) } ?? ""
        guard let u = api.usage else {
            let why = api.lastError ?? L("загружаю\u{2026}", "loading\u{2026}")
            out.append(cards ? cardItem(HeaderCardView(HeaderCard(title: "Codex", right: plan, sub: why,
                                                                  subAlarm: api.lastError != nil)))
                             : dim("Codex \u{00B7} " + why))
            return out
        }
        var sub = Date().timeIntervalSince(u.fetchedAt) < 60
            ? L("обновлено только что", "updated just now")
            : L("обновлено \(Fmt.ago(u.fetchedAt)) назад", "updated \(Fmt.ago(u.fetchedAt)) ago")
        // Снимок с машины датирован ходом Codex, а не опросом: подпись
        // говорит, откуда он и когда был ход, - иначе двухчасовые цифры
        // читались бы как живые.
        if let src = api.source {
            sub = Date().timeIntervalSince(u.fetchedAt) < 60
                ? L("\(src) \u{00B7} ход только что", "\(src) \u{00B7} last turn just now")
                : L("\(src) \u{00B7} последний ход \(Fmt.ago(u.fetchedAt)) назад",
                    "\(src) \u{00B7} last turn \(Fmt.ago(u.fetchedAt)) ago")
        }
        if let e = api.lastError {
            sub = L("данные от \(Fmt.hhmm(u.fetchedAt)) \u{00B7} ", "data from \(Fmt.hhmm(u.fetchedAt)) \u{00B7} ") + e
        }
        if cards {
            out.append(cardItem(HeaderCardView(HeaderCard(title: "Codex", right: plan, sub: sub,
                                                          subAlarm: api.lastError != nil))))
            let weekReset = u.bucket("codex_secondary")?.resetsAt
            for b in u.buckets {
                out.append(cardItem(LimitCardView(limitCard(b, first: false, weekReset: weekReset))))
            }
        } else {
            out.append(dim("Codex \u{00B7} " + sub))
            // Колонки приходят от лимитов Claude; нет их (Claude не ответил) -
            // считаем свои по именам Codex.
            let c = cols ?? columns(nameCells: min(MenuBarController.nameLimit,
                                                   u.buckets.map { $0.short.count }.max() ?? 4),
                                    font: Palette.menuFont)
            for b in u.buckets { out.append(row(for: b, active: false, cols: c)) }
        }
        return out
    }

    // --- карточки -----------------------------------------------------------

    private func headerCard(_ u: Usage) -> HeaderCard {
        // Тариф словом с большой буквы: «max» -> «Max», как в самом Claude.
        let plan = UsageAPI.shared.plan.map { $0.prefix(1).uppercased() + $0.dropFirst() } ?? ""
        if u.isStale || lastError != nil {
            var sub = staleNote(u)
            if let next = UsageAPI.shared.nextAttemptAt {
                sub += L(" \u{00B7} снова в \(Fmt.hhmm(next))", " \u{00B7} retry at \(Fmt.hhmm(next))")
            }
            return HeaderCard(title: "Claude", right: plan, sub: sub, subAlarm: true)
        }
        let age = Date().timeIntervalSince(u.fetchedAt)
        var sub = age < 60 ? L("обновлено только что", "updated just now")
                           : L("обновлено \(Fmt.ago(u.fetchedAt)) назад",
                               "updated \(Fmt.ago(u.fetchedAt)) ago")
        // С машины - так и подписано: «mono · обновлено 2 мин назад».
        if let src = claudeSource { sub = src + " \u{00B7} " + sub }
        return HeaderCard(title: "Claude", right: plan, sub: sub, subAlarm: false)
    }

    private func limitCard(_ b: Bucket, first: Bool, weekReset: Date? = nil) -> LimitCard {
        let sp = spentParts(for: b)
        let corner = [sp.money, sp.tokens].filter { !$0.isEmpty }.joined(separator: " \u{00B7} ")
        let pace = Pace.reading(key: b.key, pct: b.pct, resetsAt: b.resetsAt, window: b.window)
        // Темп и метка - у общих лимитов всегда, у модельных только когда
        // модель упрётся раньше сброса. Иначе у Sonnet на 4% стояло бы
        // «с запасом (−46%)» в каждой карточке, и строка темпа стала бы
        // шумом, который пролистывают мимо.
        let showPace = pace.map { !b.isModel || !$0.lastsToReset } ?? false
        if b.isModel {
            // Компактная: «20% · ≈$12.7 · 21,5M» справа от имени. Сброс -
            // только если он НЕ совпадает с недельным: тогда это новость.
            var right = "\(b.pct)%"
            if !corner.isEmpty { right += " \u{00B7} " + corner }
            var note = showPace ? pace.map { Pace.text($0, hhmm: { d in Fmt.moment(d) }) } ?? "" : ""
            if let r = b.resetsAt, let wr = weekReset, abs(r.timeIntervalSince(wr)) > 3600 {
                let reset = L("сброс через ", "resets in ") + Fmt.untilReset(r)
                note = note.isEmpty ? reset : note + " \u{00B7} " + reset
            }
            return LimitCard(title: b.long, first: first, corner: "", pct: b.pct,
                             color: Palette.color(for: b), marker: nil, left: "",
                             right: right, note: note,
                             noteAlarm: pace.map { !$0.lastsToReset } ?? false, compact: true)
        }
        return LimitCard(
            title: b.long,
            first: first,
            corner: corner,
            pct: b.pct,
            color: Palette.color(for: b),
            marker: showPace ? pace?.expected : nil,
            left: "\(b.pct)% " + L("использовано", "used"),
            right: b.resetsAt == nil ? "" : L("сброс через ", "resets in ") + Fmt.untilReset(b.resetsAt),
            note: showPace ? pace.map { Pace.text($0, hhmm: { d in Fmt.moment(d) }) } ?? "" : "",
            noteAlarm: pace.map { !$0.lastsToReset } ?? false)
    }

    // «Сверх лимита» карточкой - те же три случая, что у строки.
    private func extraCard(_ e: Extra) -> LimitCard {
        let title = L("Сверх лимита", "Extra usage")
        if !e.enabled {
            return LimitCard(title: title, first: false, corner: "", pct: nil,
                             color: .secondaryLabelColor, marker: nil,
                             left: L("выключено", "off"), right: "", note: "", noteAlarm: false)
        }
        if let limit = e.limitMinor, limit > 0, let p = e.percent {
            return LimitCard(title: title, first: false, corner: "", pct: p,
                             color: Palette.color(forPercent: p, severity: "normal"), marker: nil,
                             left: "",
                             right: e.usedText + L(" из ", " of ") + e.money(limit) + " \u{00B7} \(p)%",
                             note: "", noteAlarm: false, compact: true)
        }
        return LimitCard(title: title, first: false, corner: "", pct: nil,
                         color: .secondaryLabelColor, marker: nil,
                         left: e.usedText + L(" за месяц", " this month"),
                         right: L("потолок не задан", "no cap set"), note: "", noteAlarm: false)
    }

    // Чем именно посчитаны деньги и токены. Разница между «этой машиной» и
    // «двумя» - это разы, а не проценты, и человек должен видеть, что перед
    // ним.
    private func estimateNote() -> String {
        let what = Prefs.showMoney && Prefs.showTokens
            ? L("Деньги и токены", "Money and tokens")
            : (Prefs.showMoney ? L("Деньги", "Money") : L("Токены", "Tokens"))
        // Дата прайса стоит здесь, а не отдельной строкой: она отвечает на
        // тот же вопрос «насколько этому числу верить», что и перечень
        // машин. Две оговорки об одном числе в разных углах меню читаются
        // как две разные проблемы.
        let price = " \u{00B7} " + Pricing.originText()
        // Сколько каталогов читаем на этой машине сверх домашнего. Молчать
        // об этом нельзя в обе стороны: и когда читаем только один из двух,
        // и когда человек настроил второй и хочет убедиться, что он в счёте.
        let extra = max(0, Transcripts.localRoots().count - 1)
        let roots = extra > 0
            ? L(" и ещё \(extra) катал.", " plus \(extra) more folder(s)")
            : ""
        // Машины перечисляются по именам, а не числом.
        //
        // Стояло «по расшифровкам двух машин: этой и <host>» - и это врало
        // сразу при трёх, а хуже того, молчало о том, КАКАЯ не вошла: если
        // из двух серверов ответил один, подпись всё равно говорила «двух».
        // Считаем только те, что реально сложились: machines растёт на
        // успешный ответ, а не на строку в настройке.
        // Здесь тоже ярлык: подпись читается человеком, и «vps7» в ней
        // на месте ровно так же, как в строках сессий. Ошибки при этом
        // остаются подписаны АДРЕСОМ - там важно, куда именно не достучались.
        let answered = Prefs.remoteTargets()
            .filter { remoteErrors[$0.host] == nil }
            .map { $0.label.isEmpty ? SSHConfig.label(for: $0.host) : $0.label }
        if !answered.isEmpty {
            let names = answered.joined(separator: ", ")
            return L("\(what) - по расшифровкам \(machines) машин: этой\(roots) и \(names)\(price)",
                     "\(what) - from \(machines) machines: this one\(roots) and \(names)\(price)")
        }
        return L("\(what) - по расшифровкам ТОЛЬКО этой машины\(roots)\(price)",
                 "\(what) - from THIS machine only\(roots)\(price)")
    }

    // Три строки про историю и темп. Пустые не показываем: строка «темп: -»
    // занимает место и не отвечает ни на что.
    //
    // Отвечают они на разные вопросы, и в этом смысл всей тройки:
    // столбики - «это много или как обычно», темп - «с какой скоростью
    // трачу», прогноз - «упрусь ли раньше, чем сбросится».
    private func historyRows(_ u: Usage) -> [String] {
        var out: [String] = []

        if !dailyWindows.isEmpty {
            let totals = dailyWindows.map { $0.totals.total }
            var line = "  " + L("7 дней ", "7 days ") + Fmt.spark(totals)
            if let today = dailyWindows.last, !today.isEmpty {
                line += "  \u{00B7} " + L("сегодня ", "today ") + Fmt.compact(today.totals.total)
                if Prefs.showMoney { line += " \u{2248}" + MoneyView.money(today.cost) }
            }
            out.append(line)
        }

        // Темп по расшифровкам: сколько токенов в час прошло за последний час.
        let burnTokens = lastHour.totals.total
        if let perHour = Trend.perHour(tokens: burnTokens, over: 3600) {
            var line = "  " + L("темп ", "burn ") + Fmt.compact(perHour) + L("/ч", "/h")
            // Во что обойдётся окно к сбросу при этом темпе. Это НЕ прогноз
            // лимита: сколько его всего, мы не знаем и не выдумываем.
            if Prefs.showMoney, let b = u.session,
               let end = Trend.projected(spent: Money.spent(for: b, in: sessionWindow),
                                         perHour: lastHour.cost, until: b.resetsAt) {
                line += "  \u{00B7} " + L("к сбросу \u{2248}", "by reset \u{2248}") + MoneyView.money(end)
            }
            out.append(line)
        }

        // Прогноз по процентам. Здесь нет ни одного предположения о размере
        // лимита: проценты делятся на проценты, темп берётся из своих же
        // замеров, а сотня - это сотня.
        let target = u.active ?? u.session
        if let b = target {
            let samples = History.load()
            let rate = History.rate(samples, key: b.key)
            if let hit = History.hitsFull(pct: b.pct, rate: rate) {
                let beats = History.beatsReset(hit: hit, reset: b.resetsAt) ?? false
                if beats {
                    out.append("  " + L("при таком темпе до сброса не упрёшься",
                                        "at this pace you will not hit the wall before reset"))
                } else {
                    // С днём, если не сегодня: у недели это бывают сутки и больше.
                    out.append("  " + L("при таком темпе 100% в \(Fmt.moment(hit))",
                                        "at this pace 100% at \(Fmt.moment(hit))"))
                }
            } else if rate == nil {
                out.append("  " + L("темпа пока не видно - замеров мало",
                                    "no pace yet - too few samples"))
            }
        }
        return out
    }

    private func staleNote(_ u: Usage) -> String {
        let at = Fmt.hhmm(u.fetchedAt)
        if UsageAPI.shared.inCooldown {
            return L("данные от \(at) \u{00B7} API попросил не частить",
                     "data from \(at) \u{00B7} API asked to slow down")
        }
        if let e = lastError {
            return L("данные от \(at) \u{00B7} \(e)", "data from \(at) \u{00B7} \(e)")
        }
        return L("данные от \(at) \u{00B7} обновиться не удалось",
                 "data from \(at) \u{00B7} refresh failed")
    }

    // Строка лимита - ОДНА, и второго ряда нет вовсе: полоска, короткое
    // имя, процент, сколько осталось, деньги и токены. Всё, что было
    // внизу, поместилось в тот же ряд, как только оттуда ушли часы сброса.
    //
    // Было наоборот - два ряда всегда, и верхний уходил целиком под
    // подпись «5-часовое окно». Ряд ради подписи, которую заменяет «5ч»,
    // удваивал высоту меню на ровном месте.
    //
    // Колонки держат ТАБУЛЯТОРЫ, а не пробелы: пробел пропорционального
    // шрифта уже пробела моноширинного, и добивка разъезжается ровно там,
    // где человек сменил шрифт. Табулятор процента - ПРАВЫЙ: у «3%» и
    // «100%» разная ширина, по левому краю числа стояли бы лесенкой.

    // Ширина знака моноширинного шрифта - единица измерения всех колонок.
    // Ноль на всякий случай отбиваем: шрифт из настроек может не найтись,
    // и делить колонки на ноль - значит сложить их все в одну точку.
    // Десять знаков покрывают все нынешние имена («Sonnet», «Fable», «Сверх»,
    // «5ч») с запасом и не дают меню разрастись от чужого длинного имени.
    static let nameLimit = 10

    private func cellWidth(_ font: NSFont) -> CGFloat {
        let w = ("0" as NSString).size(withAttributes: [.font: font]).width
        return w > 0 ? w : max(4, font.pointSize * 0.6)
    }

    // Колонки строки лимита. Считаются один раз на всё меню и раздаются
    // строкам: посчитай их каждая строка сама - у «5ч» и у «Sonnet»
    // проценты встали бы в разных местах, и столбиком числа читаться
    // перестали бы.
    private struct Columns {
        let cell: CGFloat     // ширина знака моноширинного шрифта
        let capW: CGFloat     // длина нарисованной полоски
        let capH: CGFloat     // её толщина
        let para: NSParagraphStyle
    }

    private func columns(nameCells: Int, font mono: NSFont) -> Columns {
        let ch = cellWidth(mono)
        let capW = CapsuleBar.width(cells: Prefs.barWidth, unit: ch)

        // Полоска знаками занимает всю ширину клетки, рисованная - половину.
        // Считать колонку по одной из них нельзя: при выключенной капсуле
        // шкала перескочила бы через свой табулятор, и имя лимита улетело
        // бы на СЛЕДУЮЩИЙ - то есть в правую колонку процента.
        let barW = Prefs.menuCapsule ? capW : ch * CGFloat(Prefs.barWidth)

        // Колонка указателя - от ширины знака, а не числом точек: «▸» на
        // шрифте 20 вдвое шире, чем на 9, и жёсткие 24 точки означали бы
        // то запас в три пробела, то перескок на следующий табулятор.
        let xBar = max(12, (ch * 1.6).rounded())
        let xName = xBar + barW + ch
        // Правый край числа. Колонку имени считаем по САМОМУ длинному имени
        // из тех, что пришли, а не по «Sonnet»: имя модели придумывает
        // Anthropic, и на девятибуквенном зашитая ширина означала бы, что
        // имя налезает на правый табулятор процента - а текст, переросший
        // правый табулятор, уезжает на следующий, то есть в конец строки.
        // Плюс пробел на отбивку и четыре знака под «100%».
        let xPct = xName + ch * CGFloat(max(4, nameCells) + 1 + 4)

        let para = NSMutableParagraphStyle()
        para.tabStops = [
            NSTextTab(textAlignment: .left,  location: xBar),
            NSTextTab(textAlignment: .left,  location: xName),
            NSTextTab(textAlignment: .right, location: xPct),
            NSTextTab(textAlignment: .left,  location: xPct + ch),
            // Деньги и токены - каждое своей колонкой, а не сразу за
            // остатком: у «22м» и «3д 3ч» разная ширина, у «≈$5.20» и
            // «≈$532» тоже, и без колонок оба числа гуляли бы от строки
            // к строке. Восемь клеток под деньги - это «≈$99.99» и запас.
            NSTextTab(textAlignment: .left,  location: xPct + ch * 8),
            NSTextTab(textAlignment: .left,  location: xPct + ch * 16),
        ]
        para.lineSpacing = 2
        return Columns(cell: ch, capW: capW,
                       capH: CapsuleBar.height(fontSize: CGFloat(Prefs.menuFontSize)),
                       para: para)
    }

    private func row(for b: Bucket, active: Bool, cols: Columns) -> NSMenuItem {
        let accent = Palette.color(for: b)
        let item = NSMenuItem()
        item.isEnabled = true

        let mono = Palette.menuFont
        let title = NSMutableAttributedString()
        func put(_ s: String, _ f: NSFont, _ c: NSColor) {
            title.append(NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c]))
        }

        // Указатель стоит ДО первого табулятора, в своей колонке: иначе
        // активная строка сдвигала бы полоску относительно остальных.
        put(active ? "\u{25B8}" : "", mono, accent)
        put("\t", mono, .labelColor)

        if Prefs.menuCapsule {
            title.append(CapsuleBar.attachment(percent: b.pct, color: accent,
                                               width: cols.capW, height: cols.capH, font: mono))
        } else {
            put(Fmt.bar(b.pct), mono, accent)
        }

        put("\t" + Fmt.clip(b.short, MenuBarController.nameLimit), mono, .labelColor)
        // Цвет процента - тот же accent, что у полоски: числом повторяется
        // тот же сигнал, что и цветом, а не идёт особняком нейтральным.
        put("\t\(b.pct)%", mono, accent)
        put("\t" + Fmt.untilReset(b.resetsAt), mono, .secondaryLabelColor)

        // Деньги и токены - в том же ряду, на месте часов сброса.
        //
        // Часов здесь больше нет намеренно (слово Антона 05.09.2026): на
        // вопрос «когда обнулится» уже отвечает отсчёт рядом, а «вс 02:59»
        // повторял тот же ответ другими словами и занимал место, которое
        // стоит дороже - под то, что больше нигде не сказано. Макрос
        // {5h.reset} для строки трея остался, там отсчёта может не быть.
        // Пустая колонка проходится табулятором насквозь: если денег нет,
        // а токены есть, второй табулятор ставит их на своё место, а не
        // подтягивает влево.
        let sp = spentParts(for: b)
        if !sp.money.isEmpty || !sp.tokens.isEmpty {
            put("\t" + sp.money, mono, .secondaryLabelColor)
            if !sp.tokens.isEmpty { put("\t" + sp.tokens, mono, .tertiaryLabelColor) }
        }

        // Стиль абзаца - на всю строку разом, а не по кускам: у картинки
        // куска со стилем нет вовсе, и табуляторы после неё считались бы
        // по умолчанию, то есть каждые 28 точек.
        title.addAttribute(.paragraphStyle, value: cols.para,
                           range: NSRange(location: 0, length: title.length))
        item.attributedTitle = title
        return item
    }

    // Хвост строки: во сколько обошлось окно и сколько токенов. Пусто,
    // пока обе галочки сняты, - и тогда строка кончается остатком.
    //
    // Деньги и токены - измеренный расход по видимым машинам, а не доля
    // лимита: сколько всего выдано, Anthropic не говорит. «≈» здесь про
    // прайс и про неполноту машин, а не про догадку о размере лимита.
    private func spentParts(for b: Bucket) -> (money: String, tokens: String) {
        // Расшифровки - Claude Code. Приписать их деньги лимиту Codex значило
        // бы показать чужой расход под чужим именем.
        if b.key.hasPrefix("codex_") { return ("", "") }
        let w = window(for: b)
        var money = ""
        var tokens = ""
        if Prefs.showMoney {
            let mv = Money.view(for: b, in: w)
            if mv.spent > 0 { money = mv.spentMarked }
        }
        if Prefs.showTokens {
            let tv = Money.tokens(for: b, in: w)
            if !tv.isEmpty { tokens = tv.text }
        }
        return (money, tokens)
    }

    // «Сверх лимита» - такая же строка, как у лимитов: полоска, имя,
    // процент, деньги хвостом. Вопрос у неё тот же самый - сколько от
    // потолка съедено, - и отвечать на него другим языком незачем.
    // Раньше это был абзац текста в моноширинном шрифте: рядом с
    // однострочными лимитами он читался как чужая вставка.
    //
    // Три случая, и они разные по смыслу. Выключено - процента нет и быть
    // не может, полоски тоже. Потолок не задан - деньги есть, доли нет,
    // и это сказано словами, а не нарисовано пустой шкалой. Всё есть -
    // полная строка.
    private var extraName: String { return L("Сверх", "Extra") }

    private func extraRow(_ e: Extra, cols: Columns) -> NSMenuItem {
        let item = NSMenuItem()
        item.isEnabled = true

        let mono = Palette.menuFont
        let small = NSFont.systemFont(ofSize: CGFloat(Prefs.menuFontSize) - 1)
        let title = NSMutableAttributedString()
        func put(_ s: String, _ f: NSFont, _ c: NSColor) {
            title.append(NSAttributedString(string: s, attributes: [.font: f, .foregroundColor: c]))
        }

        if !e.enabled {
            put("\t\t" + L("Сверх лимита: выключено", "Extra usage: off"),
                small, .secondaryLabelColor)
        } else if let limit = e.limitMinor, limit > 0, let p = e.percent {
            let accent = Palette.color(forPercent: p, severity: "normal")
            put("\t", mono, .labelColor)
            if Prefs.menuCapsule {
                title.append(CapsuleBar.attachment(percent: p, color: accent,
                                                   width: cols.capW, height: cols.capH,
                                                   font: mono))
            } else {
                put(Fmt.bar(p), mono, accent)
            }
            put("\t" + extraName, mono, .labelColor)
            put("\t\(p)%", mono, accent)
            put("\t" + e.usedText + L(" из ", " of ") + e.money(limit),
                mono, .secondaryLabelColor)
        } else {
            // Потолок не задан - не выдумываем «из —» и не рисуем шкалу,
            // которой не от чего считаться.
            put("\t\t" + L("Сверх лимита: ", "Extra usage: ") + e.usedText
                + L(" за месяц, персональный лимит не задан",
                    " this month, no personal cap set"),
                small, .secondaryLabelColor)
        }

        title.addAttribute(.paragraphStyle, value: cols.para,
                           range: NSRange(location: 0, length: title.length))
        item.attributedTitle = title
        return item
    }

    // Раздел «сессии»: кто работает, а кто ждёт ответа.
    //
    // Отвечает на другой вопрос, чем лимиты, и поэтому стоит отдельным
    // разделом, а не колонкой в их строках: лимит - это «работать дальше
    // или подождать», а это - «не стоит ли агент». Сессия, упёршаяся в
    // разрешение, лимита не тратит вовсе.
    //
    // Пустой раздел не показываем совсем: заголовок «Сессии» без строк
    // занимает место и не отвечает ни на что.
    // Куда ушли деньги за неделю - по разговорам.
    //
    // Отвечает на «на что», когда сумма уже ответила на «сколько». Без
    // этого недельная цифра ни к какому решению не ведёт: она большая
    // или маленькая, и всё.
    //
    // Доля в процентах стоит рядом с деньгами намеренно. Деньги здесь -
    // счёт по прайсу API, а работа идёт по подписке: сама сумма ничему
    // не равна, и человеку про неё известно только то, что это оценка.
    // А вот ДОЛЯ верна независимо от того, сколько стоит токен: если
    // десятая часть недели ушла в один разговор, это правда и по
    // подписке тоже.
    private func chatRows() -> [NSMenuItem] {
        guard Prefs.showSpendByChat, !chats.isEmpty else { return [] }
        let total = chats.reduce(0.0) { $0 + $1.cost }
        guard total > 0 else { return [] }

        var out: [NSMenuItem] = [.separator(),
                                 dim(L("Куда ушло за неделю", "Where the week went"))]
        let shown = chats.prefix(Prefs.maxChats)
        for (n, c) in shown.enumerated() {
            let share = Int((c.cost / total * 100).rounded())
            // «Тема», а не «чат»: номера здесь и в сессиях считаются
            // независимо, и «чат 1» в обоих местах читался бы как один
            // и тот же разговор (ревью 24.09.2026).
            let name = Prefs.privacyMode ? L("тема \(n + 1)", "topic \(n + 1)") : c.title
            // Имя длиннее остальной строки, поэтому режется ОНО, а не
            // числа: «≈$392 · 10%» без имени бесполезно, имя без хвоста
            // всё ещё узнаётся.
            let tail = " \u{00B7} \u{2248}\(MoneyView.money(c.cost)) \u{00B7} \(share)%"
            out.append(plain(Fmt.clip(name, max(8, Sessions.maxLine - tail.count)) + tail))
        }
        // Хвост не выбрасываем молча: «показано 5 из 135» без остатка
        // читается как «всего пять», и доли в строках выше начинают
        // выглядеть так, будто они не сходятся к сотне.
        if chats.count > shown.count {
            let rest = chats.dropFirst(shown.count).reduce(0.0) { $0 + $1.cost }
            let share = Int((rest / total * 100).rounded())
            out.append(dim(L("и ещё \(chats.count - shown.count) \u{00B7} \(share)%",
                             "\(chats.count - shown.count) more \u{00B7} \(share)%")))
        }
        return out
    }

    private func sessionRows() -> [NSMenuItem] {
        guard Prefs.showSessions else { return [] }
        // nameLimit здесь СВОЙ, а не колонки лимитов: имя сессии человек
        // задаёт сам через `/rename`, и десяти знаков ему мало.
        // Своя машина приезжает в тот же словарь под пустым ключом - тем
        // самым, которым помечена своя сессия. Один признак «это здесь»
        // на оба места: разойдись они, группа своей машины осталась бы
        // без нагрузки, а нагрузка - без группы.
        var load = remoteMemory
        if !localMemory.isEmpty { load[""] = localMemory }
        let list = Prefs.privacyMode ? Sessions.anonymized(sessions) : sessions
        let lines = Sessions.lines(list, remoteScanAt: lastScan,
                                   machines: load, localName: Sessions.localName(),
                                   hidden: Prefs.hiddenMachines())
        guard !lines.rows.isEmpty else { return [] }

        var out: [NSMenuItem] = [.separator(), dim(lines.header)]
        for (i, r) in lines.rows.enumerated() {
            let item = plain(r)
            // Строка сессии кликается: открывает её окно. Удалённая без
            // моста не кликается - открыть на этом маке нечего.
            if i < lines.picks.count, let x = lines.picks[i],
               x.machine.isEmpty || x.bridged {
                item.action = #selector(focusSession(_:))
                item.target = self
                item.representedObject = SessionRef(x)
                item.toolTip = x.machine.isEmpty
                    ? L("Открыть окно этой сессии", "Bring this session's window forward")
                    : L("Открыть Claude Code в браузере", "Open Claude Code in the browser")
            }
            out.append(item)
        }
        for n in lines.notes { out.append(dim(n)) }
        return out
    }

    private func plain(_ s: String) -> NSMenuItem {
        let i = NSMenuItem(title: s, action: nil, keyEquivalent: "")
        i.isEnabled = true
        i.attributedTitle = NSAttributedString(string: "   " + s, attributes: [
            .font: NSFont.systemFont(ofSize: CGFloat(Prefs.menuFontSize)),
        ])
        return i
    }

    private func dim(_ s: String) -> NSMenuItem {
        let i = NSMenuItem(title: s, action: nil, keyEquivalent: "")
        i.isEnabled = true
        i.attributedTitle = NSAttributedString(string: s, attributes: [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
        ])
        return i
    }

    private func action(_ title: String, _ sel: Selector, key: String) -> NSMenuItem {
        let i = NSMenuItem(title: title, action: sel, keyEquivalent: key)
        i.target = self
        i.isEnabled = true
        return i
    }

    @objc private func doRefresh() { refresh(force: true) }

    // Одна кнопка на оба пути.
    //
    // Порядок: сначала Sparkle - он для этого и сделан. Нечем спросить
    // (не собран, выключен галочкой) - сразу свой путь. Спросили и он
    // отказал - свой путь по ответу делегата, без участия человека.
    //
    // «Версия последняя» запасной путь НЕ поднимает: это полученный ответ,
    // просто отрицательный. Иначе каждый спокойный ответ Sparkle стоил бы
    // второго обхода GitHub и второго диалога.
    @objc private func checkUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        let ok = SparkleBridge.shared.checkForUpdates(onFailure: { [weak self] in
            self?.checkViaGitHub()
        })
        if !ok { checkViaGitHub() }
    }

    // Свой путь: GitHub-релизы со сверкой sha256 из текста релиза.
    private func checkViaGitHub() {
        Updater.shared.check(silent: false) { [weak self] found in
            self?.pendingUpdate = found
        }
    }

    // Тихая проверка раз в сутки: приложение должно само замечать, что вышло
    // новое, а не ждать, пока о нём вспомнят. Показывает строку в меню и
    // ничего не качает без нажатия.
    private func checkUpdatesQuietly() {
        // Найденное не стираем: тихая проверка теперь идёт каждые сутки,
        // и сбой сети на следующий день убирал бы строку «вышла версия»
        // до следующей попытки (ревью правки 09.10.2026). Пропадает она с
        // перезапуском после обновления.
        Updater.shared.check(silent: true) { [weak self] found in
            if let f = found { self?.pendingUpdate = f }
        }
    }
    @objc private func quit() { NSApp.terminate(nil) }
    @objc private func openOpenAIStatus() {
        if let u = URL(string: CodexAPI.status.page) { NSWorkspace.shared.open(u) }
    }
    // Вход в Claude Code (1.23.0). Скрипт - .command в Application Support:
    // Finder отдаёт такой файл Терминалу без разрешений на управление им.
    // Не вышло открыть - команда всё равно уходит в буфер обмена.
    @objc private func openLoginTerminal() {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)
            .first!.appendingPathComponent("climits", isDirectory: true)
        let file = dir.appendingPathComponent("login.command")
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try? FileManager.default.removeItem(at: file)
            try LoginHelp.script().write(to: file, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: file.path)
            if !NSWorkspace.shared.open(file) { copyLoginCommand() }
        } catch {
            copyLoginCommand()
        }
        startLoginWatch()
    }
    @objc private func copyLoginCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(LoginHelp.command, forType: .string)
        startLoginWatch()
    }
    // Раз в минуту до 10 минут - и стоп, как только ответ пришёл. Чаще
    // нельзя: эндпоинт отвечает 429 на запросы чаще раза в минуту, а 429
    // включает паузу от 5 минут - вход тогда подхватился бы позже, а не раньше.
    private func startLoginWatch() {
        loginWatchUntil = Date().addingTimeInterval(600)
        if loginWatch != nil { return }
        let t = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            if !self.needsLogin || (self.loginWatchUntil ?? Date()) < Date() {
                self.stopLoginWatch(); return
            }
            self.refresh(force: true)
        }
        RunLoop.main.add(t, forMode: .common)
        loginWatch = t
    }
    private func stopLoginWatch() {
        loginWatch?.invalidate()
        loginWatch = nil
        loginWatchUntil = nil
    }
    @objc private func openStatus() {
        if let u = URL(string: ServiceStatusFetch.claude.page) { NSWorkspace.shared.open(u) }
    }
    @objc private func togglePrivacy() {
        Prefs.privacyMode.toggle()
        // Через общее извещение, а не одной перерисовкой: открытое окно
        // настроек должно узнать о смене так же, как о своей галочке.
        NotificationCenter.default.post(name: .climitsPrefsChanged, object: nil)
    }
    @objc private func focusSession(_ sender: NSMenuItem) {
        guard let ref = sender.representedObject as? SessionRef else { return }
        // Не нашли окно - звук, а не молчание: иначе клик выглядит как
        // промах мышью, и человек кликает ещё раз.
        if !SessionFocus.focus(ref.session) { NSSound.beep() }
    }
    @objc private func openWeb() {
        if let u = URL(string: "https://claude.ai/settings/usage") { NSWorkspace.shared.open(u) }
    }
    // Открыть настройки не по клику, а по требованию снаружи.
    //
    // Нужно ровно для одного: снимок окна на настоящем macOS в CI. Вёрстка
    // окна не покрывается ни одним тестом - ни «-parse», ни разбором логики,
    // - и до сих пор единственным способом узнать, что получилось, был
    // человек со скриншотом. Это дорого и медленно: три версии подряд
    // правились вслепую.
    func showSettingsForShot(width: CGFloat?, tab: Int = 0) {
        // Состав для кадра (1.22.0): две строки в предпросмотре, три машины
        // во вкладке «Машины» и у двух из них скрытая память - ровно то, что
        // Антон настроит у себя, - два правила уведомлений. Окно строится
        // по настройкам, поэтому они ставятся ДО того, как его открыть.
        Prefs.showSession = true
        Prefs.showWeekly = true
        // Через запятую, как вписывают в окне: поле однострочное, и список
        // по строкам показал бы в нём только первую машину.
        Prefs.remoteHosts = "vps7, mono"
        Prefs.localLabel = L("мак", "mac")
        Prefs.hideLoadFor = "@this, mono"
        Prefs.notifyRules = [NotifyRule(scope: .any, at: 80, on: true),
                             NotifyRule(scope: .week, at: 90, on: true),
                             NotifyRule(scope: .fiveHour, at: 95, on: false)]
        openSettings()
        settingsWindow?.selectTab(tab)
        if ProcessInfo.processInfo.environment["CLIMITS_UI_SHOT_OPEN"] == "1" {
            settingsWindow?.expandAllForShot()
        }
        // Растянутое окно - отдельный случай, и именно в нём ломалась
        // вёрстка трижды подряд: ряды полей и таблицы раздают лишнюю
        // ширину между своими элементами, и на узком окне этого не видно
        // вовсе. Снимок только узкого окна такую поломку не ловит.
        if let w = width, let win = settingsWindow?.window {
            var f = win.frame
            f.size.width = w
            win.setFrame(f, display: true)
        }
    }

    // Снимок выпадающего меню - тем же способом, что и окно настроек.
    //
    // Вёрстку строки лимита не видит ни -parse, ни тесты: колонки, отступы,
    // высота ряда и то, рисуется ли картинка внутри пункта меню вообще, -
    // всё это существует только на настоящем macOS. До этого снимка
    // единственным способом узнать было поставить сборку Антону.
    //
    // Цифры выдуманы намеренно: в CI нет ни ключа, ни сети, и настоящее
    // меню показало бы «загружаю…». Проценты подобраны так, чтобы в кадр
    // попали все три уровня тревоги разом - спокойный, внимание, тревога:
    // снимок с одним цветом подтверждает только одну треть.
    func showMenuForShot() {
        shotMode = true
        let iso = ISO8601DateFormatter()
        let soon = iso.string(from: Date().addingTimeInterval(2 * 3600 + 14 * 60))
        let later = iso.string(from: Date().addingTimeInterval(3 * 86400 + 4 * 3600))
        let body = """
        {
          "five_hour":        {"utilization": 57.0, "resets_at": "\(soon)"},
          "seven_day":        {"utilization": 13.0, "resets_at": "\(later)"},
          "seven_day_opus":   {"utilization": 92.0, "resets_at": "\(later)"},
          "seven_day_sonnet": {"utilization": 4.0,  "resets_at": "\(later)"},
          "nimbus_quill":     {"utilization": 20.0, "resets_at": "\(later)"},
          "extra_usage": {"is_enabled": true, "monthly_limit": 20000,
                          "used_credits": 13963.0, "decimal_places": 2}
        }
        """
        usage = UsageParser.parse(body: body, fetchedAt: Date(), isStale: false)
        lastError = nil
        // Настоящий опрос при запуске в CI успевает упасть на связке ключей
        // и зажечь «нет входа» - в кадры без входа он протекал (светлый и
        // тёмный, ревью 06.12.2026). Вход в кадр ставит только свой кадр.
        needsLogin = false
        stopLoginWatch()
        // Claude с машины (1.24.0) - подпись в шапке, как у Антона.
        claudeSource = "mono"
        // Сбой у Anthropic - тоже в кадр: строка наверху меню и точка на
        // кольце существуют только на настоящем macOS. Имя длинное
        // нарочно - проверяется обрезка, а не короткий случай.
        // Codex - в кадр: второй провайдер впервые, и его раздел существует
        // только на настоящем macOS. Форма ответа - как в тестах CodexBar.
        Prefs.codexEnabled = true
        let cx = """
        {"plan_type":"plus","rate_limit":{
          "primary_window":{"used_percent":34,"reset_at":\(Int(Date().timeIntervalSince1970) + 3 * 3600),"limit_window_seconds":18000},
          "secondary_window":{"used_percent":61,"reset_at":\(Int(Date().timeIntervalSince1970) + 2 * 86400),"limit_window_seconds":604800}},
         "additional_rate_limits":[{"limit_name":"GPT-5.3-Codex-Spark","rate_limit":{
          "primary_window":{"used_percent":12,"reset_at":\(Int(Date().timeIntervalSince1970) + 3 * 3600),"limit_window_seconds":18000}}}]}
        """
        // Тариф с одной неделей (1.25.2) - своим кадром: так пришло у
        // Антона 07.12.2026, неделя в primary, secondary пуст.
        let cxWeek = """
        {"plan_type":"self_serve_business_prolite","rate_limit":{
          "primary_window":{"used_percent":69,"reset_at":\(Int(Date().timeIntervalSince1970) + 4 * 86400),"limit_window_seconds":604800}}}
        """
        let cxOnlyWeek = ProcessInfo.processInfo.environment["CLIMITS_UI_SHOT_CXWEEK"] == "1"
        if let a = CodexUsageParser.parse(Data((cxOnlyWeek ? cxWeek : cx).utf8)) {
            // Источник - машина (1.24.0): так Codex живёт у Антона, и в
            // кадре видна подпись «mono · ход только что».
            CodexAPI.shared.injectForShot(a.usage, plan: a.plan, source: "mono")
        }
        ServiceStatusFetch.claude.injectForShot(ServiceStatus(
            level: 2, indicator: "major", description: "Partial System Outage",
            incidents: ["Elevated errors on Claude Code and claude.ai for some users"],
            components: ["Claude Code"], fetchedAt: Date()))
        // Кадр «нет входа» (1.23.0): ключ в трее, красный блок с кнопками
        // наверху меню, и сбой одного claude.ai - строкой в меню, БЕЗ ⚠ в
        // трее. Состав - как на странице статуса 17.11.2026.
        if ProcessInfo.processInfo.environment["CLIMITS_UI_SHOT_LOGIN"] == "1" {
            if let u = usage {
                usage = UsageParser.parse(body: body, fetchedAt: u.fetchedAt.addingTimeInterval(-3 * 3600),
                                          isStale: true)
            }
            lastError = UsageError.auth(401).errorDescription
            needsLogin = true
            claudeSource = nil
            ServiceStatusFetch.claude.injectForShot(ServiceStatus(
                level: 1, indicator: "minor", description: "Partially Degraded Service",
                incidents: ["Claude unable to join meetings"], components: ["claude.ai"],
                scopes: [["claude.ai"]], impacts: [2],
                componentStates: ["degraded_performance"], fetchedAt: Date()))
        }
        updateTitle()

        // Деньги и токены в CI взять неоткуда: расшифровок на машине нет.
        // А теперь именно они стоят в конце ряда - снимок без них проверял
        // бы ровно ту часть строки, которая и так не менялась. Поэтому окна
        // заполняются руками, а галочки включаются на время снимка.
        Prefs.showMoney = true
        Prefs.showTokens = true
        var sw = WindowUsage()
        sw.byFamily["opus"] = TokenTally(input: 120_000, output: 45_000,
                                         cacheWrite: 900_000, cacheRead: 74_000_000,
                                         requests: 310, cacheWrite1h: 0)
        sessionWindow = sw
        var ww = WindowUsage()
        ww.byFamily["opus"] = TokenTally(input: 1_500_000, output: 420_000,
                                         cacheWrite: 9_000_000, cacheRead: 890_000_000,
                                         requests: 3_800, cacheWrite1h: 0)
        ww.byFamily["fable"] = TokenTally(input: 90_000, output: 30_000,
                                          cacheWrite: 400_000, cacheRead: 21_000_000,
                                          requests: 240, cacheWrite1h: 0)
        weeklyWindow = ww

        // Сессии в CI взять тоже неоткуда: ~/.claude/sessions там нет,
        // и раздел не попал бы в кадр вовсе. Состав подобран так, чтобы
        // в снимок разом попали все четыре состояния и обе машины: по
        // одному цвету и одному состоянию проверяется одна четверть.
        Prefs.showSessions = true
        // Занятие в снимке ВКЛЮЧАЕМ, хотя по умолчанию оно выключено:
        // выключенное не попало бы в кадр, а рост ширины меню от него
        // как раз и есть то, что снимок обязан поймать. Ровно так в
        // 1.7.0 нашлась строка шире строк лимитов - тесты её не видели,
        // потому что предел ширины они проверяют, а ФАКТИЧЕСКУЮ ширину
        // отрисованного текста задаёт шрифт, и она бывает больше.
        Prefs.showActivity = true
        // Имена взяты настоящей длины: с 1.13.0 в строку попадает
        // название чата, а оно редко короткое - «Определение конверсии
        // привязки карт» вместо «work-bd». Ровно на этом и проверяется
        // вёрстка: короткие имена ничего не доказывают.
        localSessions = [
            AgentSession(pid: 901, name: "budget-app", folder: "budget-app",
                         surface: "Terminal", state: .waiting,
                         waitingFor: L("разрешение на запись", "write permission"),
                         since: Date().addingTimeInterval(-260),
                         title: L("Определение конверсии привязки карт",
                                  "Card binding conversion rate"),
                         machine: ""),
            // Крутящаяся - первой по порядку и с указателем. В кадре
            // проверяется и то, и другое: что она вытеснила ждущую
            // наверх и что подпись «крутится: Bash ×4» не разъехалась.
            AgentSession(pid: 902, name: "climits", folder: "climits",
                         surface: "VS Code", state: .busy, waitingFor: nil,
                         since: Date().addingTimeInterval(-70),
                         loop: LoopAlert(tool: "Bash", count: 4, what: "swift build"),
                         machine: ""),
            // А у этой хвост занят занятием - тем самым, которого раньше
            // в строке не было вовсе.
            AgentSession(pid: 903, name: "sintra", folder: "sintra",
                         surface: "Terminal", state: .idle, waitingFor: nil,
                         since: Date().addingTimeInterval(-4200),
                         activity: L("посчитай отказы за сентябрь",
                                     "count declines for September"),
                         machine: ""),
            // Память у своих сессий ВЕРНУЛАСЬ (1.15.0): её снова мерят,
            // и в группе своей машины строки без чисел не сравнить ни
            // между собой, ни с «прочим».
            //
            // Заодно в кадре видно цену этого решения: заметка в строке
            // одна, и память вытесняет занятие - у sintra вместо «посчитай
            // отказы за сентябрь» теперь число. Так и будет у человека.
        ]
        localSessions[0].rssMB = 512
        localSessions[1].rssMB = 340
        localSessions[2].rssMB = 186
        // Удалённых машин в кадре ДВЕ, и обе с меткой «Remote».
        //
        // Так теперь и живёт: на сервере и на моноблоке каждый разговор
        // идёт через Remote Control, метки «SDK» не осталось ни на одной
        // живой сессии (замер 17.09.2026). Снимок должен показывать это,
        // а не прежнюю картину с одной машиной.
        remoteSessions = [
            AgentSession(pid: 904, name: "work-71", folder: "harness",
                         surface: "Remote", state: .unknown, waitingFor: nil,
                         since: nil,
                         title: L("Описания ошибок для мерчантов",
                                  "Merchant-facing error texts"),
                         bridged: true,
                         machine: "vps7",
                         rssMB: 270, swapMB: 184),
            AgentSession(pid: 905, name: "mono-1c", folder: "mono",
                         surface: "Remote", state: .unknown, waitingFor: nil,
                         since: nil,
                         title: L("Настройки Home Assistant",
                                  "Home Assistant settings"),
                         bridged: true,
                         machine: "mono",
                         rssMB: 251, swapMB: 26),
        ]
        // Разбивка по разговорам - тоже в кадр, по той же причине: это
        // новый раздел, и его строки длиннее строк сессий. Имена взяты
        // нарочно разной длины и в обоих видах, какие бывают: своё имя
        // (`/rename`) и первый запрос - второй длиннее и режется.
        Prefs.showSpendByChat = true
        func cu(_ title: String, _ out: Int) -> Transcripts.ChatUsage {
            var w = WindowUsage()
            w.byFamily["opus"] = TokenTally(input: out / 3, output: out,
                                            cacheWrite: out * 2, cacheRead: out * 40,
                                            requests: out / 100, cacheWrite1h: 0)
            return Transcripts.ChatUsage(key: title, title: title, usage: w)
        }
        chats = [
            cu(L("Организационный чат", "Org chat"), 380_000),
            cu(L("проверь мою настройку MCP, насколько она рабочая",
                 "check my MCP setup, is it actually working"), 120_000),
            cu(L("Тариф Альфы", "Alpha pricing"), 42_000),
            cu(L("посчитай отказы за сентябрь", "count declines for September"), 18_000),
            cu(L("починить сборку climits", "fix the climits build"), 9_000),
            cu(L("мелочь", "small one"), 900),
        ]
        lastScan = Date().addingTimeInterval(-95)
        // Счётчик машин в подписи под деньгами. В фикстуре он оставался
        // единицей, и кадр 1.14.0 показал «из 1 машин: этой и vps7, mono» -
        // подпись, невозможную в жизни. Живой код считает верно (единица
        // плюс ответившие), врал именно снимок; а снимок для того и снят,
        // чтобы показывать то, что увидит человек.
        machines = 1 + Set(remoteSessions.map { $0.machine }).count
        // Загрузка в фикстуре ВЫШЕ числа ядер намеренно: так в кадр
        // попадает и сам показ, и самый длинный его вид. Строка машины
        // и без него самая широкая в меню - если меню раздвинется,
        // видно будет здесь, а не у человека.
        remoteMemory = ["vps7": MachineMemory(totalMB: 3915, availableMB: 1224,
                                              swapTotalMB: 7030, swapUsedMB: 1743,
                                              load1: 2.4, cores: 2),
                        // Моноблок взят с натуры: 3,4 ГБ памяти и своп
                        // вдвое больше неё - именно та машина, ради
                        // которой строку про память и заводили.
                        "mono": MachineMemory(totalMB: 3457, availableMB: 1994,
                                              swapTotalMB: 8191, swapUsedMB: 686,
                                              load1: 0.02, cores: 4)]
        // Адрес хоста в снимке тоже подставляем: без него строка про
        // память СЕРВЕРА в кадр не попадает, и её вёрстка остаётся
        // непроверенной. Так и вышло на снимке 1.10.0.
        Prefs.remoteHosts = "vps7\nmono"
        // Своя машина в кадре - с натуры мака: 16 ГБ, занято 9,8.
        // Ярлык «мак» вместо имени хоста: в списке из трёх машин человеку
        // нужно слово, которым он их зовёт сам.
        Prefs.localLabel = L("мак", "mac")
        localMemory = MachineMemory(totalMB: 16384, availableMB: 6349,
                                    swapTotalMB: 6144, swapUsedMB: 1126,
                                    load1: 1.2, cores: 8)

        // Sparkle в снимке ВКЛЮЧАЕМ, хотя по умолчанию он выключен.
        //
        // Это единственная возможная проверка того, что чужой фреймворк
        // вообще поднимается: собрался - видно по сборке, а загрузился ли
        // dylib по нашему rpath и не ругается ли апдейтер на настройку,
        // видно только на живом macOS. В меню состояние подписано словами,
        // значит на снимке будет либо два пункта обновления, либо строка
        // «Sparkle не смог» с причиной.
        Prefs.sparkleEnabled = true
        SparkleBridge.shared.startIfEnabled()

        // Тёмная тема задаётся САМОМУ МЕНЮ, а не системе и не приложению.
        // Проверено двумя прогонами: `defaults write -g AppleInterfaceStyle`
        // в CI не сработал вовсе, `NSApp.appearance` - тоже: меню
        // статус-элемента своё оформление у приложения не наследует.
        // Оба раза снимок «тёмной» выходил светлым, то есть подложка
        // полоски на тёмном фоне так и оставалась непроверенной.
        // Третий кадр - «скрыть личное»: имена чатов, запросы и команды
        // обязаны уйти из ВСЕГО меню, а не из одного раздела. Проверяется
        // только глазами на полном меню.
        Prefs.privacyMode = ProcessInfo.processInfo.environment["CLIMITS_UI_SHOT_PRIVATE"] == "1"
        // Вид Антона (1.22.0): трей в две строки и память только у сервера.
        // Своим кадром, а остальные кадры - в одну строку и со всей
        // памятью: сломать можно и то и другое, и видно должно быть оба.
        let stacked = ProcessInfo.processInfo.environment["CLIMITS_UI_SHOT_STACKED"] == "1"
        Prefs.showWeekly = stacked
        Prefs.hideLoadFor = stacked ? "@this, mono" : ""
        // В этом кадре без Codex и разбивки по чатам: иначе меню выше экрана,
        // и раздел сессий - ради которого память по машинам и заводилась -
        // уходит за нижний край кадра.
        if stacked {
            Prefs.codexEnabled = false
            Prefs.showSpendByChat = false
        }
        // Строка трея собрана выше, до этих настроек, - перерисовать.
        updateTitle()
        // Прежний вид строками - своим кадром: он остаётся галочкой, и
        // сломать его, перестраивая меню под карточки, проще всего.
        Prefs.menuCards = ProcessInfo.processInfo.environment["CLIMITS_UI_SHOT_ROWS"] != "1"
        if ProcessInfo.processInfo.environment["CLIMITS_UI_SHOT_DARK"] == "1" {
            statusItem.menu?.appearance = NSAppearance(named: .darkAqua)
        }
        NSApp.activate(ignoringOtherApps: true)
        // Кликом по своей же кнопке: программного «покажи меню статус-
        // элемента» у AppKit нет, а popUpMenu рисует его не там - в углу
        // экрана вместо строки меню, то есть снимает не то, что видит
        // человек. Вызов не возвращается, пока меню открыто: это и нужно -
        // снимок делает соседний процесс.
        statusItem.button?.performClick(nil)
    }

    @objc private func openSettings() {
        if settingsWindow == nil { settingsWindow = SettingsWindowController() }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.showWindow(nil)
        settingsWindow?.window?.makeKeyAndOrderFront(nil)
    }
}

extension Notification.Name {
    static let climitsPrefsChanged = Notification.Name("climitsPrefsChanged")
}

// Обёртка: representedObject у пункта меню - объект, а сессия - структура.
final class SessionRef: NSObject {
    let session: AgentSession
    init(_ s: AgentSession) { session = s }
}
