## 3.5.1 — Reliability, diagnostics and UI unification

- Final verification: validate Doctor history ownership, permissions, links and allowed metrics; report incomplete Remnanode restore in Doctor and Watchdog; fail explicitly on APT index download errors in compatibility CI.

- Final verification: explicit unknown UFW state for NetBird SSH checks; all configured ports checked; incomplete Remnanode restore blocks VPSMenu start/restart/update and watchdog until a successful restore.

- Final verification: report partial swap creation when fstab backup/write or swappiness fails; validate numeric memory data before diagnosis.

- Final verification: detect terminal width from the output TTY even when stdin is redirected; guard empty breadcrumb context. PTY tests detect rendering errors.

- A8.5–A8.6: remaining storage/network rows, navigation hints and PTY layout regression coverage; fix profile fixture and ANSI interpolation lint.

- A8.4b: adaptive Dashboard, Service Manager, interactive Audit, Storage overview/explorer and Doctor result layouts.

- A8.3b/A8.4a: profile/wizard/updater presentation, adaptive user lists and log group/context views, numeric content row helper and layout fixtures.

- A8.3a: shared systemd status rows and legacy administration screen formatting; fix isolated IPv6 test UI dependency.

- UI unification A8.1–A8.2: bounded text wrapping, compact key/value and meter layout, aligned status panel, IPv6 and network rows, width regression tests.

- VPS Doctor A7.8: result summary/details, session-specific comparison, SSH listener evidence, snapshot write/validation hardening, explicit budget status, local benchmarks and acceptance checklist.

- VPS Doctor A7.6–A7.7: guided recovery via existing menus, rescan and same-mode snapshot comparison, bounded local history, explicit private TXT/JSON export.

- VPS Doctor A7.5: evidence-based correlation and ranked investigation hypotheses, explicit confidence/limitations, dependency and manual-stop handling, scenario fixtures.

- VPS Doctor A7.3–A7.4: passive route/TCP checks, targeted external resolver/HTTPS probes, systemd, SSH, Docker, Remnanode, Watchdog, firewall and time diagnostics.

- VPS Doctor A7.1–A7.2 initial core and read-only system diagnostics, CLI, quick/extended scans and deterministic fixtures.

- VPS Toolkit: five on-demand upstream diagnostics, interactive output, optional iPerf3 client dependencies, download/exit handling and isolated regression tests.

- Platform regression tests: SSH service/socket sequence, nftables cancellation, Compose dependency, Remnanode manual state; disposable VPS acceptance matrix.

- Minimal-image compatibility: command preflight, sudo bootstrap, Fail2ban journal dependency, conservative Debian reboot diagnostics and wizard dependency checks.

- Compatibility groundwork: Debian 12/13 and Ubuntu 26.04 detection, APT diagnostics, Fail2ban journal startup and cross-distribution test matrix.

- Performance: batched SSH logs, shared log collection deadline, improved cold benchmark and diagnostic timeouts.

- Performance: batch log parsing and grouping, reuse storage snapshots, avoid repeated pagination counts and add synthetic grouping benchmark.

- Performance pass: per-render SSH/UFW snapshots, single-pass memory/session collection, warm CPU sampling, bounded diagnostic calls and reproducible benchmark.

- Persistence and operation coordination: locked config/state replacement, staged Remnanode restore, shared watchdog lock and CLI error propagation.

- Service reliability: nftables preflight, Fail2ban rollback, IPv6 state preservation, bounded watchdog actions, accurate service and audit errors.

- Network reliability: reject unknown SSH ports before changes, preserve existing SSH activation mode, validate UFW inputs, require SSH backups and report NetBird rule failures.

- Reliability pass: stop swap removal on failed deactivation, preserve stopped containers during safe Docker cleanup, require a pre-restore backup, report partial profiles and unavailable dashboard data.

- Initial cosmetic work preserved menu keys and behavior; subsequent reliability, compatibility and diagnostic changes are listed above.
- Improved layout resilience on narrow terminals by lowering the UI width floor from 40 to 24 columns.
- Unified pause prompt wording for interactive and non-interactive use.
- Preserve the locale-independent ASCII `delete` confirmation for account removal; test cancellation and confirmed deletion.
- Run CI on Ubuntu 22.04 and 24.04 without rewriting branches; verify the committed generated script before testing.
- Avoid a premature pipe close in the Storage Analyzer snap regression test.

## 3.5.0

- **Log Analyzer** (клавиша `l` в главном меню): единый центр диагностики system journal, kernel, SSH, systemd, Docker и Remnanode.
- Выбор периода анализа: 1 час, 6 часов, 24 часа, 3 дня или 7 дней; фильтр ошибок либо ошибок вместе с предупреждениями.
- Группировка повторяющихся событий по источнику, systemd unit и нормализованному сообщению; IP-адреса, PID, пользователи и порты нормализуются, числовые коды ошибок сохраняются.
- Для каждой группы показываются количество событий, первое и последнее время, до трёх исходных примеров; список поддерживает постраничный просмотр и открытие контекста (2 минуты до и 1 минута после первого события).
- SSH-аудит отдельно считает успешные и неудачные входы; успешные авторизации и методы входа показываются как информационные события.
- Отображаются упавшие systemd-службы и их журналы; Docker и Remnanode анализируются отдельно, с ограничениями объёма, числа контейнеров и времени выполнения.
- Статусы источников различают пустые журналы, недоступность, нехватку прав, тайм-ауты и ошибки запросов.
- Экспорт TXT-отчёта в `/var/backups/vpsmenu/` с правами доступа `600`; модуль работает только на чтение и не выполняет автоматических исправлений.
- Добавлены отдельные автотесты Log Analyzer; проверены группировка, нормализация, разделение источников, временные границы и ограничение примеров.

## 3.4.1

- Storage Analyzer: в обзор добавлены сведения о типах файловых систем и использовании inode с предупреждением при заполнении от 85%.
- Storage Analyzer: добавлено сохранение диагностического отчёта (место, inode, крупнейшие каталоги, Docker) с правами доступа 600.
- IPv6: исправлены буквальные `\\n` в выводе статуса — строки корректно переносятся; добавлена регрессионная проверка форматирования.

## 3.4.0

- Storage Analyzer (клавиша `m`): анализ дисков и крупнейших каталогов, проводник по размерам, журнал systemd, архивы и большие логи, Docker, кэш apt, старые ядра, Snap и дампы падений.
- Безопасная очистка с предпросмотром и подтверждением: кэш apt, журнал, старые архивы логов, старые ревизии Snap, дампы, неиспользуемые образы Docker и кэш сборки.
- Очистка по категориям: просмотр и обнуление выбранных логов, настройка ротации Docker, управление кэшем apt, списком всех пакетов apt autoremove, Snap и дампами. Тома Docker и произвольные файлы автоматически не удаляются.
- Dashboard предупреждает о заполнении диска от 85%; Security Audit ведёт в Storage Analyzer.
- Добавлены автотесты Storage Analyzer; защита обнуления проверяет обычные файлы и канонический путь, отклоняя символические ссылки и выход за разрешённые каталоги.

## 3.3.0 — обновление

- IPv6: статус различает состояние ядра, публичный адрес и маршрут по умолчанию; внешняя IPv6-связь проверяется отдельно по запросу с коротким таймаутом.
- Пользователи: добавлены список обычных аккаунтов, отображение текущего входа и прав sudo, безопасное удаление с защитой текущей сессии и последнего sudo-администратора.
- Менеджер пользователей: выбор аккаунта по номеру, статус пароля (`passwd -S`), смена пароля, выдача и отзыв sudo, блокировка пароля и добавление публичного SSH-ключа.
- Удаление пользователя подтверждается ASCII-командой `delete`, поэтому не зависит от русской локали и преобразования регистра.
- Мастер быстрой настройки запускает создание sudo-пользователя напрямую; пункт главного меню переименован в «Пользователи».

- IPv6: безопасное включение/отключение через sysctl, отображение состояния, глобальных адресов и настройки IPv6 в UFW.
- IPv6: при ошибке отключения восстанавливаются исходные значения sysctl и удаляется незавершённый конфиг.
- IPv6: включение блокируется, если UFW активен, но поддержка IPv6 в нём не включена (`IPV6=yes`).
- Добавлены отдельные автотесты переключения IPv6.

- NetBird (клавиша `n` в главном меню): установка официальным скриптом с проверкой «уже установлен?», подключение по setup-ключу (ввод скрыт, ключ передаётся клиенту через переменную окружения и не попадает ни в журнал, ни в список процессов; поддерживается свой сервер по Management URL), статус, отключение и повторное подключение, обновление, журнал, удаление.
- «SSH только через NetBird»: безопасная схема в два шага. Шаг 1 добавляет правило UFW для интерфейса NetBird (публичный доступ пока остаётся), после проверки входа шаг 2 закрывает публичный SSH, есть откат. Удаление NetBird блокируется, пока SSH закрыт для интернета, чтобы не отрезать тебя от сервера.
- NetBird в Dashboard (статус, IP, число пиров), в аудите (подсказка «SSH открыт всему интернету, хотя NetBird подключён» или подтверждение «SSH только через NetBird») и в профилях (ключ `NETBIRD`, установка).
- Исправлено: `ufw_is_active` и ещё несколько проверок читали вывод через `grep -q` при `pipefail` — при длинном выводе возможен ложный отказ (SIGPIPE), UFW мог считаться выключенным. Теперь вывод сначала сохраняется, есть регрессионный тест.
- Вывод `systemctl` в проверках служб теперь полностью подавляется.
- Автотесты NetBird (`tests/netbird.sh`) на заглушках `netbird` и `ufw`, общий запуск: `bash tests/run.sh`.

## 3.2.0
- Security Audit (клавиша `a` в главном меню или `vpsmenu --audit [quick|full]`). Quick Scan за пару секунд и Full Scan: SSH, файрвол и fail2ban, пользователи (UID 0, пустые пароли, sudo без пароля), открытые порты с учётом правил UFW, Docker (порты в обход UFW, privileged, docker.sock, открытый API), обновления и перезагрузка, упавшие службы, автообновления, время, параметры ядра, диск, права на ключевые файлы и секреты.
- Оценка по понятным правилам: старт со 100, штраф за каждую находку (критичная -20, высокая -10, средняя -5, низкая -2), лимиты для блоков портов, у каждой строки виден штраф. Экран «Как считается оценка» в самом меню.
- Исправление прямо из отчёта: у находки есть ссылка на нужный пункт меню (или автоматическое выставление прав). «Принять риск» и список «ожидаемых» портов, чтобы намеренно открытые порты ноды не портили оценку.
- Сохранение отчёта в файл (`/var/backups/vpsmenu/audit-*.txt`, права 600), последняя оценка показывается в Dashboard.
- Для автоматизации: `vpsmenu --audit full` печатает отчёт без цветов, код выхода 0 (порядок), 1 (есть высокие), 2 (есть критичные).
- Автотесты аудита: правила оценки, лимиты, разбор `ss`, UFW и Docker, права файлов.

## 3.1.0
- Service Manager (клавиша `s` в главном меню): все службы systemd, работающие, упавшие; запуск, остановка, перезапуск, автозапуск, журнал, карточка службы. Служба выбирается из интерактивного списка (по 9 на странице, фильтры «все / работают / упавшие / не работают / в автозапуске», поиск по названию и описанию), вводить имя вручную не нужно.
- Карточка службы: состояние, автозапуск, PID, память, время запуска, число перезапусков, файл юнита, последние записи журнала; действия, `mask`/`unmask`, полный `systemctl status`.
- Журнал службы: последние 100 записей, только ошибки, с момента загрузки, в реальном времени.
- Защита критичных служб (SSH, сеть, Docker, UFW, системные): остановка, отключение и маскировка требуют ввести «да», перезапуск — подтверждение. После запуска или перезапуска проверяется результат, при сбое показывается журнал.
- `reset-failed` и `daemon-reload` из меню; в Dashboard при упавших службах появилась подсказка.
- Автотесты Service Manager на заглушках `systemctl` и `journalctl` (`tests/stubs/`).

## 3.0.0
- Исходники разбиты на модули: `src/*.sh`, а `vpsmenu.sh` теперь собирается командой `./build.sh`. Для серверов ничего не меняется: ставится и обновляется тот же один файл.
- Новое ядро интерфейса: рамка-заголовок с «хлебными крошками» (`vpsmenu › Remnanode › Watchdog`), выбор пунктов одной клавишей без Enter (двузначные — двумя цифрами подряд), Esc или q — назад, горячие клавиши-буквы, подтверждения одной клавишей (y/n или д/н), «любая клавиша» вместо Enter, шкалы, разделители, спиннер, поддержка `NO_COLOR`, ровное выравнивание кириллицы, компактный режим для узких терминалов (телефон).
- Dashboard (клавиша `d` в главном меню или `vpsmenu --dashboard`): CPU, RAM, swap и диски со шкалами, сеть и трафик, упавшие службы, контейнеры Docker и состояние Remnanode, безопасность (сессии, неудачные входы по SSH за сутки и главные источники, баны fail2ban, обновления безопасности, перезагрузка). Обновление по клавише `r`, автообновление каждые 5 с по клавише `a`.
- Автотесты (`tests/unit.sh`) и проверка в CI, что собранный `vpsmenu.sh` соответствует `src/`.

## 2.1.0
- Watchdog для Remnanode: если нода упала, в главном меню появляется красная пометка со временем падения. Автоперезапуск настраивается отдельно и по умолчанию выключен (интервал проверки и число попыток тоже настраиваются). Остановка ноды вручную из меню не считается падением.
- Профили серверов: готовые наборы (полный стек для ноды, минимальная защита, усиленная защита), ручная настройка с вопросами, сохранение своих профилей, загрузка профилей из репозитория (`profiles/<имя>.conf`).
- Диагностика сети: тест скорости (speedtest-cli с проверкой «уже установлен?»), задержка, доступность GitHub/Docker Hub/apt, внешний IP, слушающие порты.
- Внутри: шаги настройки вынесены в функции без вопросов (их используют и меню, и профили); репозиторий обновлений запоминается в `/etc/vpsmenu.conf`.

## 2.0.0
- Самообновление из GitHub: меню «Сам скрипт» → «Обновить», либо `vpsmenu --update`. Перед заменой сохраняется копия текущей версии, есть откат. Раз в сутки скрипт тихо проверяет, не вышла ли новая версия.
- Мастер быстрой настройки: все шаги подряд, каждый можно пропустить.
- SSH: добавление публичного ключа, вход только по ключам (и возврат пароля), безопасная смена порта в два шага (сначала добавить новый, потом закрыть старый).
- Оптимизация: обновление системы, часовой пояс и NTP, BBR, swap, автообновления безопасности.
- Docker: ротация логов контейнеров, очистка места, список контейнеров и ресурсов.
- Remnanode: логи xray (`xlogs`, `xerrors`), консоль контейнера, бэкап и восстановление конфигов.
- Бэкап конфигов сервера одним пунктом (последние 10 копий, доступ только root).
- Панель статусов: порт SSH, вход по паролю, BBR, swap, автообновления.

## 1.0.0
- Первая версия: sudo-пользователь, запрет root по SSH, UFW, nftables, Fail2ban, Docker, Remnanode, WARP Native. Установка скрипта в систему командой `vpsmenu`.
