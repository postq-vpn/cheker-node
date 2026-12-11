#!/bin/bash
# ============================================================ #
# ==      SKYNET: ОТЧЁТ "БЛОКИРОВКА ТСПУ" В TELEGRAM         == #
# ============================================================ #
#
# По расписанию (несколько раз в день) проверяет доступность IP каждого
# сервера флота из сетей российских операторов через реальные зонды
# RIPE Atlas (тот же метод измерения, что в публичном censorcheck.tlab.pw,
# но со своим API-ключом - см. tspu_probe.py). Проверка бьёт напрямую по IP
# из базы флота, без захода на сам сервер по SSH. Присылает сводный отчёт
# в Telegram. Работает и из TUI (настройка/ручной запуск), и headless из
# cron (см. reshala.sh -> censorcheck-report).
#
# Зонды набираются ПО ГОРОДАМ, а не по операторам: ТСПУ ставят у оператора
# в конкретном регионе, поэтому в отчёте есть раздел "География блокировок"
# с городами, где сервер недоступен, и операторами, чьи сети его режут.
#
# @menu.manifest
# @item( skynet | t | ${C_RED}📡 Отчёт "Блокировка ТСПУ" в Telegram${C_RESET} | _skynet_censorcheck_menu | 50 | 2 | Проверка блокировок ТСПУ по городам России через RIPE Atlas по расписанию с отчётом в Telegram. )
#

[[ "${BASH_SOURCE[0]}" == "${0}" ]] && exit 1 # Защита от прямого запуска

# Нужен для _skynet_norm_category (категория "infra" меняет формат вердикта
# в отчёте ТСПУ). Модуль запускается и напрямую из cron через run_module,
# где menu.sh не sourced - зависимость объявляется здесь явно.
source "${SCRIPT_DIR}/modules/skynet/db.sh"

_CENSORCHECK_CRON_FILE="/etc/cron.d/reshala-censorcheck"
_TSPU_PROBE_SCRIPT="${SCRIPT_DIR}/modules/skynet/tspu_probe.py"

# Вердикт последней проверки ТСПУ по инфра-серверам - отдельно от Telegram
# отчёта. Читает plugins/dashboard_widgets/05_infra_tspu.sh: виджет
# пересобирается каждую минуту, а зонды RIPE Atlas бьют по расписанию
# несколько раз в день, так что показывать на дашборде можно только то, что
# уже здесь сохранено, без нового замера.
_TSPU_INFRA_STATE_FILE="/etc/reshala/tspu_infra.state"

# Результаты проверок в JSON для `reshala api` (графический интерфейс в
# панели): <dir>/last.json, <dir>/runs/<id>.json - история прогонов,
# <dir>/checks/<id>.json - разовые проверки адреса. Telegram-отчёт этого не
# заменяет и от этого не зависит.
_TSPU_STORE_DIR="/etc/reshala/tspu"
_TSPU_STORE_SCRIPT="${SCRIPT_DIR}/modules/skynet/tspu_store.py"

# Один прогон флота за раз: cron, меню и `reshala api tspu run` берут один и
# тот же замок. Два прогона подряд - это двойная цена в кредитах RIPE Atlas
# и два одинаковых отчёта. В running.json - кто и когда держит замок.
_TSPU_LOCK_FILE="/run/reshala-tspu.lock"
_TSPU_RUNNING_FILE="${_TSPU_STORE_DIR}/running.json"

# Сколько проверок в день считаем нормой. Дальше добавлять можно, но со
# спросом: каждый прогон создаёт измерение RIPE Atlas на КАЖДЫЙ сервер флота
# (кредиты не бесконечные, см. _skynet_censorcheck_probe_set_menu) и
# присылает ещё одно сообщение в Telegram.
_CENSORCHECK_SOFT_LIMIT=4

# sslcert-измерение стоит 10 кредитов RIPE Atlas за каждый ответивший зонд.
# Нужно, чтобы показать цену прогона до того, как её увидят по факту
# списания.
_CENSORCHECK_CREDITS_PER_PROBE=10

# Время запуска и отметка в отчёте — московские (RESHALA_TZ и
# RESHALA_TZ_OFFSET_MIN из config/reshala.conf), а не по часовому поясу
# сервера: у VPS это почти всегда UTC, и отчёт приходил на 3 часа позже.

# ASN -> имя оператора по-русски для отчёта. Покрывает все сети из
# CONSUMER_ASNS в tspu_probe.py (то есть всю выборку по умолчанию) и
# мобильные. Чего здесь нет - в отчёт идёт имя держателя ASN из RIPEstat
# (латиницей), так что новую сеть из TSPU_EXTRA_ASNS стоит дописать сюда.
# У крупных операторов по нескольку ASN - имя одно, и в строке города
# повторы схлопываются.
declare -gA _TSPU_ASN_NAMES=(
    # Ростелеком
    [12389]="Ростелеком" [42610]="Ростелеком" [25515]="Ростелеком"
    [35125]="Ростелеком" [8997]="Ростелеком" [21479]="Ростелеком"
    [25490]="Ростелеком"
    [21127]="ЗСТТК"
    # Билайн
    [3216]="Билайн" [8402]="Билайн" [42842]="Билайн" [16345]="Билайн"
    # МТС и МГТС
    [8359]="МТС" [13055]="МТС" [8580]="МТС" [197023]="МТС"
    [28884]="МТС" [13174]="МТС"
    [25513]="МГТС"
    # Мегафон
    [12714]="Мегафон" [20632]="Мегафон" [31133]="Мегафон" [31163]="Мегафон"
    [31213]="Мегафон" [31224]="Мегафон" [25159]="Мегафон"
    # T2
    [15378]="T2" [12958]="T2" [41330]="T2"
    # ТТК
    [20485]="ТТК" [15774]="ТТК"
    # Дом.ру (ЭР-Телеком) - по ASN на регион
    [12768]="Дом.ру" [51604]="Дом.ру" [41733]="Дом.ру" [57378]="Дом.ру"
    [50543]="Дом.ру" [5563]="Дом.ру" [34533]="Дом.ру" [51645]="Дом.ру"
    [50544]="Дом.ру" [39435]="Дом.ру" [51035]="Дом.ру" [52207]="Дом.ру"
    [201825]="Дом.ру" [39927]="Дом.ру" [48642]="Дом.ру" [60139]="Дом.ру"
    # Региональные операторы
    [24955]="Уфанет"
    [8369]="Интерсвязь"
    [31200]="Новотелеком"
    [21087]="Электронный город"
    [34757]="Сибирские сети"
    [29124]="Искрателеком"
    [35807]="SkyNet"
    [15582]="Акадо"
    [8492]="Обит"
    [28840]="Таттелеком"
    [58002]="Связьинформ"
    [15974]="ТрансТел" [8427]="ТрансТел"
    [43727]="Квант-Телеком" [44604]="Квант-Телеком"
    [5547]="Ориент-Телеком"
    [13178]="Реал-нет"
    [15930]="Wipline"
    [12668]="КомТехЦентр"
    [28890]="Инсис"
    [49469]="Мелт-Интернет"
    [47165]="Омские кабельные сети"
    [15870]="БС-Телеком"
    [57494]="Адман"
    [51724]="Флайнет"
    [57781]="Яртелесервис"
    [44507]="Костромская ГТС"
    [44552]="Альтура"
    [60246]="ПГ-19"
    [42893]="Домашний интернет"
    [42668]="Невалинк"
    [24739]="Северен-Телеком"
    [47236]="Ситилинк"
    [48969]="Парус-Телеком"
    # Мобильные зонды вне списка
    [47379]="СИТС (LTE Мегафон)"
)

# ============================================================ #
#                        TELEGRAM                              #
# ============================================================ #

# Экранирует спецсимволы HTML в тексте, который подставляется внутрь
# <b>/<blockquote> и т.п. (имена серверов из базы флота вводит сам
# пользователь и не должны ломать разметку сообщения).
# Русское склонение при числе: 1 зонд, 2 зонда, 5 зондов, 11 зондов.
_skynet_censorcheck_plural() {
    local n="$1" one="$2" few="$3" many="$4"
    local n100=$(( n % 100 )) n10=$(( n % 10 ))

    if [[ "$n100" -ge 11 && "$n100" -le 14 ]]; then
        printf '%s' "$many"
    elif [[ "$n10" -eq 1 ]]; then
        printf '%s' "$one"
    elif [[ "$n10" -ge 2 && "$n10" -le 4 ]]; then
        printf '%s' "$few"
    else
        printf '%s' "$many"
    fi
}

_skynet_censorcheck_html_escape() {
    local s="$1"
    s="${s//&/&amp;}"
    s="${s//</&lt;}"
    s="${s//>/&gt;}"
    printf '%s' "$s"
}

# Разбор CSV-списка TSPU_EXCLUDED_SERVERS в массив имён. У серверов флота
# имена часто вида "Город – IP" с самыми настоящими пробелами внутри (это
# не мусор, так их назвал пользователь) - поэтому обрезаем пробелы только
# по КРАЯМ каждого элемента (последствия старого мусора вида "a, b"), а не
# вычищаем их из строки целиком, как это можно делать с именами файлов
# (см. ENABLED_WIDGETS в config/reshala.conf, где пробелов в
# именах не бывает в принципе).
_skynet_tspu_csv_items() {
    local csv="$1" item
    local -a raw=()
    IFS=',' read -ra raw <<< "$csv"
    for item in "${raw[@]}"; do
        item="${item#"${item%%[![:space:]]*}"}"
        item="${item%"${item##*[![:space:]]}"}"
        [[ -n "$item" ]] && printf '%s\n' "$item"
    done
}

# Есть ли имя в CSV-списке (точное совпадение после обрезки пробелов по краям).
_skynet_tspu_csv_contains() {
    local needle="$1" csv="$2" item
    while IFS= read -r item; do
        [[ "$item" == "$needle" ]] && return 0
    done < <(_skynet_tspu_csv_items "$csv")
    return 1
}

# Убирает имя из CSV-списка, попутно схлопывая накопившийся мусор пробелов
# вокруг запятых (наследие бага с tr -d ' ').
_skynet_tspu_csv_remove() {
    local needle="$1" csv="$2" item out=""
    while IFS= read -r item; do
        [[ "$item" == "$needle" ]] && continue
        out+="${out:+,}${item}"
    done < <(_skynet_tspu_csv_items "$csv")
    printf '%s' "$out"
}

# Сколько серверов сейчас исключено из проверки ТСПУ (TSPU_EXCLUDED_SERVERS,
# меню [s]). Используется и в отчёте, и в прикидке цены прогона, и в статусе
# главного меню — чтобы список не разъезжался с реальным подсчётом.
_skynet_tspu_excluded_count() {
    local excluded; excluded=$(get_config_var "TSPU_EXCLUDED_SERVERS")
    _skynet_tspu_csv_items "$excluded" | grep -c .
}

_skynet_tspu_target_count() {
    local excluded name category sni count=0
    excluded=$(get_config_var "TSPU_EXCLUDED_SERVERS")
    if [[ -s "$FLEET_DATABASE_FILE" ]]; then
        while IFS='|' read -r name _ _ _ _ _ category sni; do
            [[ -n "$name" ]] || continue
            [[ "$category" == infra && -z "$sni" ]] && continue
            _skynet_tspu_csv_contains "${name%$'\r'}" "$excluded" && continue
            count=$((count + 1))
        done < "$FLEET_DATABASE_FILE"
    fi
    echo "$count"
}

# Отправляет ОДИН кусок текста (<=4096 символов) в Telegram.
# Печатает HTTP-код ответа в stdout.
_skynet_censorcheck_tg_send_chunk() {
    local text="$1"
    local token="${TG_BOT_TOKEN:-}"
    local chat_id="${TG_CHAT_ID:-}"
    local topic_id="${TG_TOPIC_ID:-}"

    # message_thread_id нужен только для групп с включёнными «Темами» (топиками):
    # без него сообщение уходит в General. Пустой TG_TOPIC_ID — старое поведение.
    local -a topic_args=()
    [[ -n "$topic_id" ]] && topic_args=(--data-urlencode "message_thread_id=${topic_id}")

    # Тело ответа держим отдельно от кода: при ошибке Telegram присылает
    # причину текстом ("can't parse entities: ..." и т.п.) - без неё
    # ОШИБКА в логе означает только "не удалось", без единой зацепки, что
    # чинить.
    local body_file; body_file=$(mktemp)
    local http_code
    http_code=$(curl -s -m 20 -X POST "https://api.telegram.org/bot${token}/sendMessage" \
        --data-urlencode "chat_id=${chat_id}" \
        ${topic_args[@]+"${topic_args[@]}"} \
        --data-urlencode "text=${text}" \
        --data-urlencode "parse_mode=HTML" \
        -o "$body_file" -w '%{http_code}')

    if [[ "$http_code" != "200" ]]; then
        log "CensorCheck: Telegram ответил ${http_code}: $(tr -d '\n' < "$body_file" | cut -c1-500)"
    fi
    rm -f "$body_file"

    printf '%s' "$http_code"
}

# Отправляет произвольно длинный текст, разбивая его на несколько
# сообщений по границам строк, если он не влезает в лимит Telegram.
# Возвращает 0, если ВСЕ куски доставлены успешно.
#
# Резать разрешено только СНАРУЖИ <blockquote>: разрез посреди открытого
# тега отправляет Telegram половину пары ("Can't find end tag..." /
# "Unexpected end tag...") и валит ВЕСЬ кусок, а не только форматирование.
# Поэтому пока открыт хотя бы один blockquote, чанк копится дальше,
# даже за счёт max_len - overshoot на один блок безопаснее гарантированно
# битого HTML.
_skynet_censorcheck_tg_send() {
    local full_text="$1"
    local token="${TG_BOT_TOKEN:-}"
    local chat_id="${TG_CHAT_ID:-}"

    if [[ -z "$token" || -z "$chat_id" ]]; then
        return 1
    fi

    local max_len=3500
    local chunk="" all_ok=0 http_code
    local depth=0 line

    # "< <(printf ...)", а не "<<< "$full_text"": here-string дописывает свой
    # собственный "\n" в конец, а $full_text и так уже кончается на "\n" -
    # на выходе лишняя пустая "строка", которая при многочастевой отправке
    # улетает Telegram отдельным пустым сообщением ("text must be non-empty").
    while IFS= read -r line; do
        if (( depth == 0 )) && (( ${#chunk} + ${#line} + 1 > max_len )) && [[ -n "$chunk" ]]; then
            http_code=$(_skynet_censorcheck_tg_send_chunk "$chunk")
            [[ "$http_code" != "200" ]] && all_ok=1
            chunk=""
        fi
        chunk+="${line}"$'\n'

        case "$line" in *'</blockquote>'*) depth=$((depth - 1)) ;; esac
        case "$line" in *'<blockquote'*) depth=$((depth + 1)) ;; esac
        (( depth < 0 )) && depth=0
    done < <(printf '%s' "$full_text")

    if [[ -n "$chunk" ]]; then
        http_code=$(_skynet_censorcheck_tg_send_chunk "$chunk")
        [[ "$http_code" != "200" ]] && all_ok=1
    fi

    return "$all_ok"
}

_skynet_censorcheck_configure_telegram() {
    clear
    menu_header "📡 Настройка Telegram"
    echo ""
    printf_description "1. Напишите @BotFather в Telegram и создайте бота — получите TG_BOT_TOKEN."
    printf_description "2. Отправьте созданному боту любое сообщение (например /start)."
    printf_description "3. Откройте в браузере (замените <TOKEN> на свой):"
    printf_description "   https://api.telegram.org/bot<TOKEN>/getUpdates"
    printf_description "4. Найдите там \"chat\":{\"id\":ЧИСЛО — это ваш TG_CHAT_ID."
    printf_description "5. Для группы с топиками: TG_TOPIC_ID — это message_thread_id из getUpdates"
    printf_description "   (или число из ссылки на сообщение: t.me/c/<чат>/<ТОПИК>/<сообщение>)."
    echo ""
    printf_description "Хранится в ${C_CYAN}${RESHALA_ENV_FILE}${C_RESET} (права 600), не в общем конфиге."
    echo ""

    # Токен вводится скрыто (как sudo-пароли в этом проекте) и никогда не
    # показывается на экране как значение по умолчанию — даже если он уже
    # сохранён. Пустой ввод при повторной настройке оставляет прежний токен.
    local token
    if [[ -n "${TG_BOT_TOKEN:-}" ]]; then
        token=$(ask_password "TG_BOT_TOKEN (уже сохранён, Enter — оставить как есть): ") || return
        [[ -z "$token" ]] && token="$TG_BOT_TOKEN"
    else
        token=$(ask_password "TG_BOT_TOKEN: ") || return
        if [[ -z "$token" ]]; then
            printf_error "Токен не может быть пустым."
            wait_for_enter
            return
        fi
    fi

    local chat_id; chat_id=$(ask_non_empty "TG_CHAT_ID" "${TG_CHAT_ID:-}") || return

    # Топик необязателен. Пустой ввод оставляет прежнее значение, «-» сбрасывает
    # его (отчёты пойдут в основной чат/General).
    local topic_id
    topic_id=$(safe_read "TG_TOPIC_ID (необязательно, «-» — сбросить)" "${TG_TOPIC_ID:-}") || return
    if [[ "$topic_id" == "-" ]]; then
        topic_id=""
    elif [[ -n "$topic_id" && ! "$topic_id" =~ ^[0-9]+$ ]]; then
        printf_error "TG_TOPIC_ID должен быть числом."
        wait_for_enter
        return
    fi

    # Храним в /etc/reshala/.env (см. common.sh), а не в config/reshala.conf:
    # это секрет, и он должен пережить переустановку/обновление Решалы.
    set_env_var "TG_BOT_TOKEN" "$token"
    set_env_var "TG_CHAT_ID" "$chat_id"
    set_env_var "TG_TOPIC_ID" "$topic_id"
    TG_BOT_TOKEN="$token"
    TG_CHAT_ID="$chat_id"
    TG_TOPIC_ID="$topic_id"

    printf_info "Отправляю тестовое сообщение..."
    if _skynet_censorcheck_tg_send "✅ Решала: Telegram настроен. Сюда будут приходить отчёты «Блокировка ТСПУ»."; then
        printf_ok "Готово. Проверьте Telegram."
    else
        printf_error "Не удалось отправить тестовое сообщение. Проверьте токен и chat_id."
    fi
    wait_for_enter
}

_skynet_censorcheck_configure_ripe() {
    clear
    menu_header "🛰 Настройка RIPE Atlas (радар ТСПУ)"
    echo ""
    printf_description "Отчёт проверяет доступность IP серверов из сетей российских"
    printf_description "операторов через реальные зонды RIPE Atlas (тот же метод, что"
    printf_description "и в censorcheck.tlab.pw, но со СВОИМ ключом - автор скрипта"
    printf_description "прямо просит не использовать его ключ в сторонних проектах)."
    echo ""
    printf_description "Как получить свой ключ (бесплатно, пару минут):"
    printf_description "1. Зарегистрируйся на ${C_CYAN}https://atlas.ripe.net${C_RESET}"
    printf_description "2. Профиль -> ${C_CYAN}My API Keys${C_RESET} -> Create -> дай права"
    printf_description "   на создание измерений (Measurement creation)."
    printf_description "3. Скопируй ключ сюда."
    echo ""
    printf_description "Хранится в ${C_CYAN}${RESHALA_ENV_FILE}${C_RESET} (права 600), не в общем конфиге."
    echo ""

    local key
    if [[ -n "${RIPE_API_KEY:-}" ]]; then
        key=$(ask_password "RIPE_API_KEY (уже сохранён, Enter — оставить как есть): ") || return
        [[ -z "$key" ]] && key="$RIPE_API_KEY"
    else
        key=$(ask_password "RIPE_API_KEY: ") || return
        if [[ -z "$key" ]]; then
            printf_error "Ключ не может быть пустым."
            wait_for_enter
            return
        fi
    fi

    echo ""
    printf_description "Базовый SNI для ручной проверки IP и серверов флота,"
    printf_description "у которых в карточке не указан свой SNI."
    local sni; sni=$(ask_non_empty "SNI для пробы" "${TSPU_REALITY_SNI:-max.ru}") || return

    set_env_var "RIPE_API_KEY" "$key"
    RIPE_API_KEY="$key"
    set_config_var "TSPU_REALITY_SNI" "$sni"
    TSPU_REALITY_SNI="$sni"

    printf_ok "Сохранено."
    wait_for_enter
}

# ============================================================ #
#                РАДАР ТСПУ (RIPE ATLAS, БЕЗ SSH)               #
# ============================================================ #
#
# В отличие от полного censorcheck.tlab.pw (который гоняется ПО SSH НА
# каждом сервере флота и проверяет заодно ~30 внешних доменов), проверка
# ТСПУ бьёт зондами RIPE Atlas напрямую в IP сервера - для этого не нужно
# заходить на сам сервер, IP уже есть в базе флота. Поэтому эта часть
# выполняется локально с контрольного хоста, параллельно по всем серверам.

# Запуск tspu_probe.py. Настройки выборки лежат в config/reshala.conf
# обычными переменными оболочки (без export), а питон читает их из
# окружения - поэтому пробрасываем здесь, а не засоряем конфиг экспортами.
_skynet_tspu_py() {
    TSPU_CHECK_MODE="${TSPU_CHECK_MODE:-geo}" \
    TSPU_CITY_PROBES="${TSPU_CITY_PROBES:-5}" \
    TSPU_CITY_MIN_PROBES="${TSPU_CITY_MIN_PROBES:-5}" \
    TSPU_PROBE_STRICT_GEO="${TSPU_PROBE_STRICT_GEO:-0}" \
    TSPU_CONSUMER_ONLY="${TSPU_CONSUMER_ONLY:-1}" \
    TSPU_EXTRA_ASNS="${TSPU_EXTRA_ASNS:-}" \
    TSPU_EXCLUDE_PROBES="${TSPU_EXCLUDE_PROBES:-}" \
    TSPU_MOBILE_PROBES="${TSPU_MOBILE_PROBES:-1}" \
    TSPU_CONTROL_IP="${TSPU_CONTROL_IP:-}" \
    TSPU_CONTROL_SNI="${TSPU_CONTROL_SNI:-}" \
    TSPU_PARALLEL="${TSPU_PARALLEL:-10}" \
    python3 "$_TSPU_PROBE_SCRIPT" "$@"
}

# Сырой ответ tspu_probe.py fleet по одному серверу, <tmp_dir>/<idx>.out:
#   OK <percent> <success> <total> <fault> <dead> <noise>
#   ASN <asn> <сколько зондов подтверждённо не дошло>   (0..N строк)
#   CITY <успешно> <всего> <asn,asn|-> <город>          (0..N строк)
#   MOBILE <успешно> <всего> <asn,asn|->                (0..1 строка)
#   PROBE<TAB>id<TAB>asn<TAB>город<TAB>ответ<TAB>ответ на повторе
#                                                       (0..N, только для лога)
# либо одну строку:
#   NOPORT                                              - 443 не отвечает
#   ERROR <причина>                                     - сервер не проверен:
#     NO_DATA:msm=<номер>                 результатов нет за время ожидания
#     API_POLL:<ошибка>:msm=<номер>       не удалось получить результаты у API
#     MSM_DEAD:<статус>:msm=<номер>       RIPE объявил замер несостоявшимся
#     RIPE_SYNC:msm=<номер>               RIPE не выдал данные замера (сбой у них)
#     CONTROL_FAILED:<промахов>/<всего>:<причина>  контроль не удался
#     RETRY_FAILED:<промахов>/<всего>:<причина>    перепроверка не удалась
#
# Весь флот меряется ОДНИМ процессом питона (см. check_fleet): там же
# предел параллельности, общий контрольный замер и перепроверка промахов.
# Здесь только раскладываем ответ по серверам.

# Сохраняет вердикт последней проверки ТСПУ по инфра-серверам в файл
# состояния - читает его виджет дашборда (05_infra_tspu.sh), сам он новых
# замеров не делает. Вызывается только когда в флоте вообще есть инфра-
# серверы (пустой $lines означает "нечего сохранять", а не "все пропали").
_skynet_tspu_infra_save_state() {
    local lines="$1" ok="$2" blocked="$3" skip="$4"
    [[ -n "$lines" ]] || return 0

    mkdir -p "$(dirname "$_TSPU_INFRA_STATE_FILE")" 2>/dev/null || true
    {
        printf 'TS=%s\n' "$(msk_date '+%d.%m %H:%M')"
        printf 'OK=%s\n' "$ok"
        printf 'BLOCKED=%s\n' "$blocked"
        printf 'SKIP=%s\n' "$skip"
        printf '%s' "$lines"
    } > "$_TSPU_INFRA_STATE_FILE" 2>/dev/null

    # Виджет 05_infra_tspu.sh на дашборде кэширует свой рендер по TTL
    # (modules/ui/dashboard.sh, WIDGET_CACHE_DIR), а не по mtime этого файла
    # состояния. Без явного сброса дашборд после свежей проверки ещё до
    # DASHBOARD_WIDGET_CACHE_TTL_ADJ (60с, x2/x4 на light/ultra_light) будет
    # показывать старый результат — рвём кэш сразу, чтобы "Решала" подхватил
    # новые данные при следующем же открытии, а не только после ручной
    # очистки кэша виджетов.
    rm -f "/tmp/reshala_widgets_cache/05_infra_tspu.sh.cache" 2>/dev/null || true
}

# Итог по одному серверу. Читает <tmp_dir>/<idx>.out, оставленный
# tspu_probe.py fleet, и печатает:
#   AVAILABLE|BLOCKED|SKIP <детали>              - ровно одна первая строка
#   STAT <успешно> <всего>                        - для сводки по флоту
#   CITY <промахов> <процент> <asn,asn|-> <город> - 0..N, только проблемные
#   MOBILE <промахов> <процент> <asn,asn|->       - 0..1, мобильные зонды
#
# Подтверждение промаха живёт в tspu_probe.py: сюда приходят уже только те
# зонды, которые не достучались ДВАЖДЫ и при этом доказали, что живы. Поэтому
# здесь никакого усреднения по раундам нет - одного подтверждённого промаха
# достаточно, чтобы назвать сервер заблокированным.
_skynet_tspu_summarize_server() {
    local tmp_dir="$1" idx="$2" category="${3:-fleet}"
    local file="${tmp_dir}/${idx}.out"

    [[ -s "$file" ]] || { echo "SKIP замер не выполнялся"; return; }

    local head_line; head_line=$(head -1 "$file")
    case "$head_line" in
        OK\ *) ;;
        NOSNI) echo "SKIP не указан SNI"; return ;;
        NOPORT)
            # Без реально слушающего 443 RIPE Atlas показал бы "заблокировано"
            # для всех зондов - но это не ТСПУ, а отсутствие VPN на сервере.
            echo "SKIP порт 443 не отвечает (нет VPN/Reality на сервере или сервер недоступен)"
            return
            ;;
        ERROR*)
            # Номер замера и точная причина уходят в лог (см. probe_log в
            # _skynet_censorcheck_run_and_report), в отчёте - понятная фраза.
            local reason="${head_line#ERROR }" counts
            case "$reason" in
                NO_DATA*)  echo "SKIP RIPE Atlas: нет результатов за время ожидания" ;;
                API_POLL*) echo "SKIP RIPE Atlas: не удалось получить результаты (ошибка API)" ;;
                MSM_DEAD*) echo "SKIP RIPE Atlas: замер не состоялся" ;;
                RIPE_SYNC*) echo "SKIP RIPE Atlas не отдаёт данные замеров (сбой на стороне RIPE)" ;;
                CONTROL_FAILED*)
                    counts="${reason#*:}"; counts="${counts%%:*}"
                    echo "SKIP не удалось проверить: контрольный замер не прошёл, промахнулись ${counts%/*} из ${counts#*/} зондов"
                    ;;
                RETRY_FAILED*)
                    counts="${reason#*:}"; counts="${counts%%:*}"
                    echo "SKIP не удалось проверить: перепроверка не прошла, промахнулись ${counts%/*} из ${counts#*/} зондов"
                    ;;
                *) echo "SKIP RIPE Atlas не ответил (${head_line})" ;;
            esac
            return
            ;;
        *)
            echo "SKIP не удалось разобрать ответ RIPE Atlas"
            return
            ;;
    esac

    local _tag percent success total fault dead noise
    read -r _tag percent success total fault dead noise <<< "$head_line"

    # Инфра-серверы (control-plane, панели и т.п., не VPN-ноды) не нужно
    # показывать с точностью до процента и городов - только грубый вердикт
    # по порогу: доступен, если пробилось хотя бы TSPU_INFRA_OK_THRESHOLD%
    # зондов (по умолчанию 60), иначе нет.
    if [[ "$category" == "infra" ]]; then
        if [[ "$percent" -ge "${TSPU_INFRA_OK_THRESHOLD:-60}" ]]; then
            echo "AVAILABLE"
        else
            echo "BLOCKED недоступен"
        fi
        echo "STAT ${success} ${total}"
        return
    fi

    local blocked=$(( total - success ))

    # Что осталось за кадром процента: зонды со своей сетевой аварией и
    # отвалившиеся между замерами. Говорим об этом, только когда выборка
    # просела заметно - иначе это одинаковый хвост у каждой строки отчёта.
    local aside=$(( fault + dead ))
    local note=""
    if [[ "$aside" -gt 0 && $(( aside * 100 / (total + aside) )) -ge 20 ]]; then
        note=" · в расчёт пошло ${total} $(_skynet_censorcheck_plural "$total" зонд зонда зондов) из $(( total + aside ))"
    fi

    # Операторы в строке сервера не называются: кто именно режет - вопрос
    # места, и ответ на него даётся в разделе по городам, где ASN привязан
    # к конкретному городу и потому что-то значит.
    if [[ "$blocked" -eq 0 ]]; then
        echo "AVAILABLE${note:+ ${note# · }}"
    else
        echo "BLOCKED доступно ${percent}% (${success}/${total})${note}"
    fi

    # Машиночитаемая строка для сводки по флоту: складывать проценты серверов
    # напрямую нельзя, у них разные знаменатели.
    echo "STAT ${success} ${total}"

    # Города python отдаёт уже отфильтрованными - только те, где есть
    # подтверждённые промахи. Пересчитываем в проценты и сортируем по
    # тяжести, худшие сверху.
    local _c c_ok c_tot c_asns c_name c_pct
    while read -r _c c_ok c_tot c_asns c_name; do
        [[ -n "$c_name" ]] || continue
        c_pct=0
        [[ "$c_tot" -gt 0 ]] && c_pct=$(( c_ok * 100 / c_tot ))
        echo "CITY $(( c_tot - c_ok )) ${c_pct} ${c_asns} ${c_name}"
    done < <(grep '^CITY ' "$file") | sort -t' ' -k3,3n

    # Мобильные зонды - отдельной строкой, в города не смешиваются:
    #   MOBILE <промахов> <процент> <asn,asn|->
    local _m m_ok m_tot m_asns
    read -r _m m_ok m_tot m_asns < <(grep '^MOBILE ' "$file")
    if [[ -n "${m_tot:-}" && "$m_tot" -gt 0 ]]; then
        echo "MOBILE $(( m_tot - m_ok )) $(( m_ok * 100 / m_tot )) ${m_asns}"
    fi
}

_skynet_tspu_fetch_vpn_status() {
    [[ "${TSPU_POSTQ_CHECKER:-0}" == 1 ]] || return 0
    # Пустой файл означает, что запрос выполнялся, но источник недоступен.
    curl -fsS --max-time 8 https://status.postq.space/api/status > "$1/.vpn-status" 2>/dev/null || :
}

# Прогоняет весь флот (без SSH, напрямую по IP из базы флота). Результаты -
# в файлах внутри временной директории, путь к которой печатает в stdout:
#   <tmp_dir>/N.name    - "Имя (IP)"
#   <tmp_dir>/N.out     - сырой выхлоп замера сервера N
#   <tmp_dir>/N.result  - вердикт + строки CITY (см. _skynet_tspu_summarize_server)
#   <tmp_dir>/.count    - количество проверенных серверов N
#   <tmp_dir>/.targets  - "N<TAB>IP<TAB>SNI" для tspu_probe.py fleet
#   <tmp_dir>/.excluded - имена серверов, пропущенных по TSPU_EXCLUDED_SERVERS
#                         (по одному в строке), файла нет, если таких нет
#
# Весь флот - один процесс питона: не больше TSPU_PARALLEL замеров сразу,
# один контрольный замер на прогон, перепроверка только промахнувшихся
# зондов. Раньше здесь был питон на каждый сервер одновременно - ~25 МБ
# памяти на сервер и контроль, повторённый N раз.
_skynet_tspu_check_fleet_parallel() {
    local api_key="$1"
    local tmp_dir; tmp_dir=$(mktemp -d)

    local excluded; excluded=$(get_config_var "TSPU_EXCLUDED_SERVERS")

    local -a lines=()
    local line
    while IFS= read -r line; do
        [[ -n "$line" ]] && lines+=("$line")
    done < "$FLEET_DATABASE_FILE"

    local i=0 name user ip port key_path sudo_pass category sni
    for line in "${lines[@]}"; do
        IFS='|' read -r name user ip port key_path sudo_pass category sni <<< "$line"
        [[ -z "$name" ]] && continue
        category=$(_skynet_norm_category "$category")
        # Хвостовой \r (частый гость при вставке в SSH-терминал из Windows)
        # иначе никогда не совпадёт со списком исключений.
        name="${name%$'\r'}"

        # Исключённый сервер не бьётся зондами вообще - имя откладывается для
        # отчёта, а сам сервер даже не входит в счётчик .count.
        if _skynet_tspu_csv_contains "$name" "$excluded"; then
            echo "$name" >> "${tmp_dir}/.excluded"
            continue
        fi

        i=$((i + 1))
        echo "${name} (${ip})" > "${tmp_dir}/${i}.name"
        echo "$category" > "${tmp_dir}/${i}.category"
        if [[ "$category" == fleet ]]; then
            sni="${sni:-${TSPU_REALITY_SNI:-max.ru}}"
        elif [[ -z "$sni" ]]; then
            echo NOSNI > "${tmp_dir}/${i}.out"
            continue
        fi
        printf '%s\n' "$sni" > "${tmp_dir}/${i}.sni"
        printf '%s\t%s\t%s\n' "$i" "$ip" "$sni" >> "${tmp_dir}/.targets"
    done

    if [[ -s "${tmp_dir}/.targets" ]]; then
        _skynet_tspu_py fleet "$api_key" "" "${tmp_dir}/.targets" "$tmp_dir" >/dev/null 2>&1
    fi

    _skynet_tspu_fetch_vpn_status "$tmp_dir"
    echo "$i" > "${tmp_dir}/.count"

    local idx idx_category
    for ((idx = 1; idx <= i; idx++)); do
        idx_category=$(cat "${tmp_dir}/${idx}.category" 2>/dev/null || echo fleet)
        _skynet_tspu_summarize_server "$tmp_dir" "$idx" "$idx_category" > "${tmp_dir}/${idx}.result"
    done

    echo "$tmp_dir"
}

# ============================================================ #
#                     ЗАПУСК ПРОВЕРКИ И ОТЧЁТ                  #
# ============================================================ #

# Имена операторов для JSON: держатели ASN из кэша RIPEstat, поверх них -
# свои русские названия Решалы (_TSPU_ASN_NAMES), как в отчёте.
_skynet_tspu_asn_names_file() {
    local out="$1" asn
    _skynet_tspu_py asnnames > "$out" 2>/dev/null || : > "$out"
    for asn in "${!_TSPU_ASN_NAMES[@]}"; do
        printf '%s\t%s\n' "$asn" "${_TSPU_ASN_NAMES[$asn]}" >> "$out"
    done
}

# Сохраняет прогон флота в JSON (см. tspu_store.py). Сбой здесь не должен
# мешать отчёту в Telegram - только пишется в лог.
_skynet_tspu_store_run() {
    local tmp_dir="$1" probes_out="$2" started="$3" source="$4"
    [[ -f "$_TSPU_STORE_SCRIPT" ]] || return 0
    mkdir -p "$_TSPU_STORE_DIR" 2>/dev/null || return 0
    printf '%s\n' "$probes_out" > "${tmp_dir}/.probes"
    _skynet_tspu_asn_names_file "${tmp_dir}/.asnnames"
    local run_id
    if run_id=$(python3 "$_TSPU_STORE_SCRIPT" run "$tmp_dir" "$_TSPU_STORE_DIR" \
            "${tmp_dir}/.probes" "${tmp_dir}/.asnnames" "$started" "$source" 2>&1); then
        log "CensorCheck: результат сохранён (${run_id})."
    else
        log "CensorCheck: не удалось сохранить результат в JSON: ${run_id}"
    fi
}

# Прогон под замком (см. _TSPU_LOCK_FILE): cron, меню и панель. Занято -
# код 75 (EX_TEMPFAIL), второй прогон не стартует.
_skynet_censorcheck_run_locked() {
    local mode="${1:-}" lock_fd rc
    mkdir -p "$_TSPU_STORE_DIR" 2>/dev/null || true
    exec {lock_fd}>"$_TSPU_LOCK_FILE" || return 1
    if ! flock -n "$lock_fd"; then
        exec {lock_fd}>&-
        [[ -z "$mode" ]] && printf_warning "Проверка уже идёт — дождись её окончания."
        log "CensorCheck: проверка уже идёт, повторный запуск (${mode:-menu}) пропущен."
        return 75
    fi
    local source="menu"
    [[ "$mode" == "--cron" ]] && source="cron"
    [[ "$mode" == "--api" ]] && source="panel"
    printf '{"startedAt":"%s","source":"%s","pid":%d}\n' \
        "$(date -u '+%Y-%m-%dT%H:%M:%S+00:00')" "$source" "$$" > "$_TSPU_RUNNING_FILE" 2>/dev/null || true
    _skynet_censorcheck_run_and_report "$mode"
    rc=$?
    rm -f "$_TSPU_RUNNING_FILE" 2>/dev/null || true
    # Почему прогон не дошёл до конца - для панели: сам прогон пишет причину
    # только в лог, а результат при этом не сохраняется вовсе.
    if [[ "$rc" -ne 0 ]]; then
        local reason; reason=$(grep 'CensorCheck:' "$LOGFILE" 2>/dev/null | tail -n1 | sed 's/^\[[^]]*\] - CensorCheck: //')
        python3 -c 'import json,sys; print(json.dumps({"at":sys.argv[1],"source":sys.argv[2],"code":int(sys.argv[3]),"message":sys.argv[4]},ensure_ascii=False))' \
            "$(date -u '+%Y-%m-%dT%H:%M:%S+00:00')" "$source" "$rc" "$reason" > "${_TSPU_STORE_DIR}/last_error.json" 2>/dev/null || true
    else
        rm -f "${_TSPU_STORE_DIR}/last_error.json" 2>/dev/null || true
    fi
    exec {lock_fd}>&-
    return "$rc"
}

# _skynet_censorcheck_run_and_report [--cron|--api]
# --cron подавляет интерактивный вывод (для запуска без TTY).
# --api - то же, плюс Telegram необязателен (запуск из панели).
# Снаружи вызывать через _skynet_censorcheck_run_locked.
_skynet_censorcheck_run_and_report() {
    local mode="${1:-}"
    local verbose=1
    [[ "$mode" == "--cron" || "$mode" == "--api" ]] && verbose=0
    local started_at; started_at=$(date -u '+%Y-%m-%dT%H:%M:%S+00:00')

    _skynet_censorcheck_refresh_cron

    ensure_package "curl" >/dev/null 2>&1 || true
    ensure_package "python3" >/dev/null 2>&1 || true

    # Из панели (--api) проверка нужна и без Telegram: результат смотрят в
    # интерфейсе. Отчёт тогда просто не отправляется.
    local send_tg=1
    if [[ -z "${TG_BOT_TOKEN:-}" || -z "${TG_CHAT_ID:-}" ]]; then
        if [[ "$mode" == "--api" ]]; then
            send_tg=0
        else
            [[ "$verbose" -eq 1 ]] && printf_error "TG_BOT_TOKEN/TG_CHAT_ID не настроены (пункт [n])."
            log "CensorCheck: TG_BOT_TOKEN/TG_CHAT_ID не настроены, отчёт не отправлен."
            return 1
        fi
    fi

    if [[ -z "${RIPE_API_KEY:-}" ]]; then
        [[ "$verbose" -eq 1 ]] && printf_error "RIPE_API_KEY не настроен (пункт [k])."
        log "CensorCheck: RIPE_API_KEY не настроен, отчёт не отправлен."
        return 1
    fi

    if [[ ! -s "$FLEET_DATABASE_FILE" ]]; then
        [[ "$verbose" -eq 1 ]] && printf_warning "Флот пуст, нечего проверять."
        log "CensorCheck: флот пуст, проверка пропущена."
        return 1
    fi

    if [[ ! -f "$_TSPU_PROBE_SCRIPT" ]]; then
        [[ "$verbose" -eq 1 ]] && printf_error "Скрипт проверки не найден: $_TSPU_PROBE_SCRIPT"
        log "CensorCheck: tspu_probe.py не найден."
        return 1
    fi


    # Состав выборки берём ДО прогона: заодно кэш зондов соберётся один раз,
    # а не в каждом из параллельных замеров сразу.
    local probes_out="OK 0 0"
    if [[ $(_skynet_tspu_target_count) -gt 0 ]]; then
        probes_out=$(_skynet_tspu_py probes "$RIPE_API_KEY" 2>/dev/null)
    fi
    if [[ "$probes_out" != OK\ * ]]; then
        [[ "$verbose" -eq 1 ]] && printf_error "Не удалось собрать выборку зондов RIPE Atlas (${probes_out:-нет ответа})."
        log "CensorCheck: не удалось собрать выборку зондов (${probes_out:-нет ответа})."
        return 1
    fi

    local _p probe_n city_n
    read -r _p probe_n city_n <<< "$(echo "$probes_out" | head -1)"

    local -a all_cities=()
    mapfile -t all_cities < <(echo "$probes_out" | sed -n 's/^CITY [0-9]* //p')

    # Мобильные зонды выборки: "<asn> <место|->" по строке на зонд.
    local -a mobile_probes=()
    mapfile -t mobile_probes < <(echo "$probes_out" | sed -n 's/^MOBILE //p')
    local mobile_n=${#mobile_probes[@]}

    # В режиме common городов нет: и строка о выборке, и раздел с географией
    # в отчёте отличаются только этим.
    local sample_line="${probe_n} $(_skynet_censorcheck_plural "$probe_n" зонд зонда зондов)"
    if [[ "$city_n" -gt 0 ]]; then
        sample_line+=" в ${city_n} $(_skynet_censorcheck_plural "$city_n" городе городах городах)"
    else
        sample_line+=" в сетях крупных операторов"
    fi
    if [[ "$mobile_n" -gt 0 ]]; then
        sample_line+=", из них ${mobile_n} $(_skynet_censorcheck_plural "$mobile_n" мобильный мобильных мобильных)"
    fi

    if [[ "$verbose" -eq 1 ]]; then
        printf_info "Проверяю доступность серверов флота из сетей РФ (RIPE Atlas, параллельно)."
        printf_info "Выборка: ${sample_line}, по одному замеру на сервер."
        printf_info "Промахи перепроверяются отдельно — это займёт пару минут."

        local excluded_pre_n; excluded_pre_n=$(_skynet_tspu_excluded_count)
        if [[ "$excluded_pre_n" -gt 0 ]]; then
            printf_info "Исключено из проверки: ${excluded_pre_n} $(_skynet_censorcheck_plural "$excluded_pre_n" сервер сервера серверов) (меню [s])."
        fi
    fi

    local tmp_dir; tmp_dir=$(_skynet_tspu_check_fleet_parallel "$RIPE_API_KEY")
    local count; count=$(cat "${tmp_dir}/.count" 2>/dev/null || echo 0)

    # Все три группы - одинаковый вид: сворачиваемая (expandable) цитата
    # с заголовком-счётчиком, внутри - КАЖДЫЙ сервер отдельной строкой.
    local ok_list="" fail_list="" skip_list=""
    local total=0 ok_n=0 blocked_n=0 skip_n=0 idx name result kind detail esc_name category

    # Инфра (категория "infra") идёт отдельным блоком от основного флота -
    # не в ok_list/fail_list/skip_list, и без веса в fleet_ok/fleet_total:
    # это служебные серверы, а не VPN-ноды, и общий процент доступности
    # флота не должен зависеть от них.
    local infra_list="" infra_ok_n=0 infra_blocked_n=0 infra_skip_n=0
    # "имя|ВЕРДИКТ" по одному на строку - сырьё для _skynet_tspu_infra_save_state,
    # без HTML-экранирования и без IP (виджету он не нужен).
    local infra_state_lines=""

    # Серверы, которые не удалось проверить из-за RIPE Atlas (не считая тех, где
    # просто не слушает 443): при них нельзя писать в заголовке "всё чисто".
    # Флот и инфра считаются раздельно: у каждой группы свой вердикт.
    local unverified_n=0 infra_unverified_n=0 raw_head

    # Серверы, не прошедшие проверку, и что ответили их зонды - для лога.
    # Строки SERVER/PROBE через таб; пишутся после загрузки имён операторов.
    local probe_log=""

    # Город -> кто в нём недоступен и чьи это сети. Ключ с пробелом внутри
    # ("Нижний Новгород") ассоциативному массиву не мешает.
    local -A city_servers=() city_asns=()

    # Мобильная сеть - по каждому серверу основного флота, который мобильные
    # зонды вообще померили: и доступные, и заблокированные.
    local mobile_list="" mobile_ok_n=0 mobile_blocked_n=0

    # Сервер попадает "под замену", когда режется не в одном городе, а
    # системно: заблокирован минимум в TSPU_REPLACE_CITY_SHARE% городов
    # выборки, и средняя доступность по этим городам ниже TSPU_REPLACE_AVG_THRESHOLD%.
    # Один заблокированный город (даже 0%) сам по себе повода не даёт - это
    # может быть локальная особенность конкретной сети, а не сервер целиком.
    local replace_list="" replace_n=0

    # Зонды всего флота в одной куче: доступность по флоту это доля дошедших
    # зондов, а не среднее из процентов серверов - у тех разные знаменатели.
    local fleet_ok=0 fleet_total=0

    for ((idx = 1; idx <= count; idx++)); do
        name=$(cat "${tmp_dir}/${idx}.name" 2>/dev/null)
        result=$(head -1 "${tmp_dir}/${idx}.result" 2>/dev/null)
        category=$(cat "${tmp_dir}/${idx}.category" 2>/dev/null || echo fleet)
        esc_name=$(_skynet_censorcheck_html_escape "$name")

        kind="${result%% *}"
        detail="${result#* }"
        [[ "$detail" == "$result" ]] && detail=""
        detail=$(_skynet_censorcheck_html_escape "$detail")

        raw_head=$(head -1 "${tmp_dir}/${idx}.out" 2>/dev/null)
        if [[ "$raw_head" == ERROR* ]]; then
            if [[ "$category" == "infra" ]]; then
                infra_unverified_n=$((infra_unverified_n + 1))
            else
                unverified_n=$((unverified_n + 1))
            fi
            probe_log+="SERVER"$'\t'"${name}"$'\t'"${raw_head}"$'\n'
        fi

        # У инфры "total"/skip_n/ok_n/blocked_n не считаются вовсе - это
        # счётчики для секции основного флота, инфра ведёт свои (infra_*).
        if [[ "$category" == "infra" ]]; then
            # Без IP: в имени сервера он приписан как "Имя (IP)" - для
            # виджета на дашборде это лишний шум, там только "Имя".
            local infra_bare_name="${name%% (*}"
            case "$kind" in
                AVAILABLE)
                    infra_ok_n=$((infra_ok_n + 1))
                    infra_list+="• ${esc_name} — <tg-emoji emoji-id=\"5258053251873400722\">✅</tg-emoji> доступен"$'\n'
                    infra_state_lines+="${infra_bare_name}|AVAILABLE"$'\n'
                    ;;
                BLOCKED)
                    infra_blocked_n=$((infra_blocked_n + 1))
                    infra_list+="• ${esc_name} — <tg-emoji emoji-id=\"5258190433128834075\">👎</tg-emoji> не доступен"$'\n'
                    infra_state_lines+="${infra_bare_name}|BLOCKED"$'\n'
                    local _st st_ok st_tot
                    read -r _st st_ok st_tot < <(grep '^STAT ' "${tmp_dir}/${idx}.result" 2>/dev/null)
                    probe_log+="SERVER"$'\t'"${name}"$'\t'"инфра недоступна (${st_ok:-?}/${st_tot:-?} зондов)"$'\n'
                    probe_log+="$(grep $'^PROBE\t' "${tmp_dir}/${idx}.out" 2>/dev/null)"$'\n'
                    ;;
                *)
                    infra_skip_n=$((infra_skip_n + 1))
                    infra_list+="• ${esc_name}${detail:+ — ${detail}}"$'\n'
                    infra_state_lines+="${infra_bare_name}|SKIP"$'\n'
                    ;;
            esac
            continue
        fi

        total=$((total + 1))
        case "$kind" in
            AVAILABLE)
                # Деталь у доступного сервера появляется только когда есть что
                # сказать: одиночный промах или неполный набор замеров.
                ok_n=$((ok_n + 1))
                ok_list+="• ${esc_name}${detail:+ — ${detail}}"$'\n'
                ;;
            BLOCKED)
                blocked_n=$((blocked_n + 1))
                fail_list+="• ${esc_name} — ${detail}"$'\n'
                probe_log+="SERVER"$'\t'"${name}"$'\t'"${result#* }"$'\n'
                probe_log+="$(grep $'^PROBE\t' "${tmp_dir}/${idx}.out" 2>/dev/null)"$'\n'
                ;;
            *)
                skip_n=$((skip_n + 1))
                skip_list+="• ${esc_name}${detail:+ — ${detail}}"$'\n'
                ;;
        esac

        local _s s_ok s_tot
        read -r _s s_ok s_tot < <(grep '^STAT ' "${tmp_dir}/${idx}.result" 2>/dev/null)
        if [[ -n "${s_tot:-}" ]]; then
            fleet_ok=$(( fleet_ok + s_ok ))
            fleet_total=$(( fleet_total + s_tot ))
        fi

        # В географию идут только те серверы, у которых есть что показать.
        # Имя сервера без IP: в списке городов важно КТО, а адрес уже назван
        # выше в своей секции.
        local short_name; short_name=$(_skynet_censorcheck_html_escape "${name%% (*}")
        local _c miss pct asns city
        local server_city_hits=0 server_pct_sum=0
        while read -r _c miss pct asns city; do
            [[ -n "$city" ]] || continue
            # Каждый сервер - отдельной строкой (не через запятую): в городах
            # с несколькими заблокированными серверами список иначе сливался
            # в нечитаемый абзац.
            city_servers["$city"]+="${short_name} (${pct}%)"$'\n'
            [[ "$asns" != "-" ]] && city_asns["$city"]+="${asns},"
            server_city_hits=$((server_city_hits + 1))
            server_pct_sum=$((server_pct_sum + pct))
        done < <(grep '^CITY ' "${tmp_dir}/${idx}.result" 2>/dev/null)

        local _m m_miss m_pct m_asns
        read -r _m m_miss m_pct m_asns < <(grep '^MOBILE ' "${tmp_dir}/${idx}.result" 2>/dev/null)
        if [[ -n "${m_miss:-}" ]]; then
            if [[ "$m_miss" -eq 0 ]]; then
                mobile_ok_n=$((mobile_ok_n + 1))
                mobile_list+="• ${short_name} — <tg-emoji emoji-id=\"5258053251873400722\">✅</tg-emoji> доступен"$'\n'
            else
                # Операторов подставим ниже, когда будут загружены их имена:
                # "@@MOB:<asn,asn>@@" заменяется на " — Билайн".
                mobile_blocked_n=$((mobile_blocked_n + 1))
                mobile_list+="• ${short_name} — <tg-emoji emoji-id=\"5258190433128834075\">👎</tg-emoji> доступно ${m_pct}%@@MOB:${m_asns}@@"$'\n'
            fi
        fi

        # "Под замену": режется системно, не в одном случайном городе -
        # доля городов с подтверждённым промахом и средняя доступность по
        # ним обе должны перевалить за порог.
        if [[ "$city_n" -gt 0 && "$server_city_hits" -gt 0 ]] \
            && (( server_city_hits * 100 >= city_n * ${TSPU_REPLACE_CITY_SHARE:-50} )); then
            local server_avg_pct=$(( server_pct_sum / server_city_hits ))
            if (( server_avg_pct < ${TSPU_REPLACE_AVG_THRESHOLD:-55} )); then
                replace_list+="• ${short_name} — сред. доступность <b>${server_avg_pct}%</b>, блокировка в ${server_city_hits} из ${city_n} городов"$'\n'
                replace_n=$((replace_n + 1))
            fi
        fi
    done

    _skynet_tspu_infra_save_state "$infra_state_lines" "$infra_ok_n" "$infra_blocked_n" "$infra_skip_n"

    # Серверы, исключённые через TSPU_EXCLUDED_SERVERS ([s] в меню) - в
    # проверке не участвовали вовсе, но отчёт должен явно называть, кто
    # пропущен и почему, а не просто молчать о них.
    local excluded_list="" excluded_n=0 ex_name esc_ex_name
    if [[ -f "${tmp_dir}/.excluded" ]]; then
        while IFS= read -r ex_name; do
            [[ -n "$ex_name" ]] || continue
            excluded_n=$((excluded_n + 1))
            esc_ex_name=$(_skynet_censorcheck_html_escape "$ex_name")
            excluded_list+="• ${esc_ex_name}"$'\n'
        done < "${tmp_dir}/.excluded"
    fi

    local checker_report=""
    if [[ -f "$tmp_dir/.vpn-status" ]]; then
        checker_report=$(python3 "$_TSPU_STORE_SCRIPT" checker-report "$tmp_dir")
    fi

    local run_source="cron"
    [[ "$mode" == "--api" ]] && run_source="panel"
    [[ "$verbose" -eq 1 ]] && run_source="menu"
    _skynet_tspu_store_run "$tmp_dir" "$probes_out" "$started_at" "$run_source"

    rm -rf "$tmp_dir"

    # Номера ASN в имена операторов: свои переводы для крупных операторов,
    # для остального - имя держателя ASN из кэша (RIPEstat).
    local -A asn_titles=()
    local a_num a_name
    while IFS=$'\t' read -r a_num a_name; do
        [[ -n "$a_num" ]] || continue
        asn_titles[$a_num]="$a_name"
    done < <(_skynet_tspu_py asnnames 2>/dev/null)

    # Почему серверы не прошли проверку - в лог, по зонду на строку: чей он
    # (оператор, город) и что ответил в основном замере и на повторе.
    local p_tag p_id p_asn p_city p_first p_again p_where
    while IFS=$'\t' read -r p_tag p_id p_asn p_city p_first p_again; do
        case "$p_tag" in
            SERVER) log "CensorCheck: ${p_id} — ${p_asn}" ;;
            PROBE)
                p_where="${_TSPU_ASN_NAMES[$p_asn]:-${asn_titles[$p_asn]:-AS$p_asn}}"
                [[ "$p_city" != "-" ]] && p_where+=", ${p_city}"
                log "CensorCheck:   зонд ${p_id} (${p_where}): ${p_first}; повтор: ${p_again}"
                ;;
        esac
    done <<< "$probe_log"

    # Подпись мобильной выборки: "СИТС, Москва ×2; Билайн, Новосибирск" -
    # одинаковые зонды схлопываются, порядок - как в выборке.
    local mobile_where="" m_line m_asn m_place op
    local -a m_order=()
    local -A m_count=()
    for m_line in "${mobile_probes[@]}"; do
        read -r m_asn m_place <<< "$m_line"
        op="${_TSPU_ASN_NAMES[$m_asn]:-${asn_titles[$m_asn]:-AS$m_asn}}"
        [[ "$m_place" != "-" ]] && op+=", ${m_place}"
        [[ -z "${m_count[$op]:-}" ]] && m_order+=("$op")
        m_count[$op]=$(( ${m_count[$op]:-0} + 1 ))
    done
    for op in "${m_order[@]}"; do
        mobile_where+="$(_skynet_censorcheck_html_escape "$op")"
        [[ "${m_count[$op]}" -gt 1 ]] && mobile_where+=" ×${m_count[$op]}"
        mobile_where+="; "
    done
    mobile_where="${mobile_where%; }"

    # Кто режет в мобильной сети - имена операторов вместо меток @@MOB:...@@.
    local m_tag m_ops
    while [[ "$mobile_list" =~ @@MOB:([0-9,-]*)@@ ]]; do
        m_tag="${BASH_REMATCH[0]}" m_ops=""
        for m_asn in $(printf '%s' "${BASH_REMATCH[1]}" | tr ',' '\n' | sort -un); do
            [[ "$m_asn" =~ ^[0-9]+$ ]] || continue
            op="${_TSPU_ASN_NAMES[$m_asn]:-${asn_titles[$m_asn]:-AS$m_asn}}"
            op="$(_skynet_censorcheck_html_escape "$op")"
            [[ ", ${m_ops}" == *", ${op}, "* ]] && continue
            m_ops+="${op}, "
        done
        m_ops="${m_ops%, }"
        mobile_list="${mobile_list/"$m_tag"/${m_ops:+ — ${m_ops}}}"
    done

    local geo_list="" clean_list="" city ops op
    for city in "${all_cities[@]}"; do
        [[ -n "$city" ]] || continue
        local esc_city; esc_city=$(_skynet_censorcheck_html_escape "$city")

        if [[ -z "${city_servers[$city]:-}" ]]; then
            clean_list+="${esc_city}, "
            continue
        fi

        ops=""
        local -A seen_ops=()
        for a_num in $(printf '%s' "${city_asns[$city]%,}" | tr ',' '\n' | sort -un); do
            [[ -n "$a_num" ]] || continue
            op="${_TSPU_ASN_NAMES[$a_num]:-${asn_titles[$a_num]:-AS$a_num}}"
            # У Билайна, Ростелекома, Дом.ру по нескольку ASN - имя одно.
            [[ -n "${seen_ops[$op]:-}" ]] && continue
            seen_ops[$op]=1
            ops+="$(_skynet_censorcheck_html_escape "$op"), "
        done
        unset seen_ops
        ops="${ops%, }"

        # Город + операторы одной строкой-шапкой, каждый сервер - своей
        # строкой с отступом и "↳" (не через запятую при городе, как раньше -
        # это разваливалось на экране при 4-5 серверах).
        geo_list+="• <b>${esc_city}</b>${ops:+ — ${ops}}"$'\n'
        local city_server_line
        while IFS= read -r city_server_line; do
            [[ -n "$city_server_line" ]] || continue
            geo_list+="  ↳ ${city_server_line}"$'\n'
        done <<< "${city_servers[$city]}"
        geo_list+=$'\n'
    done
    # Последний город не должен тащить за собой лишнюю пустую строку перед
    # закрывающим тегом blockquote.
    geo_list="${geo_list%$'\n'}"
    clean_list="${clean_list%, }"
    local hit_cities=${#city_servers[@]}

    # Сводка в процентах. Доступность по флоту считается по зондам, а не как
    # среднее из процентов серверов: у сервера, который не удалось померить,
    # процента нет вовсе, и он не должен тянуть среднее ни вверх, ни вниз.
    local measured=$(( ok_n + blocked_n ))
    local infra_measured=$(( infra_ok_n + infra_blocked_n ))

    # Флот и инфра оцениваются раздельно, каждый своей строкой под заголовком:
    # блокировка панели не должна выдавать себя за блокировку VPN-нод, и
    # наоборот. Уровни: 0 🟢, 1 ⚪ нет данных, 2 🟡, 3 🔴. Пустая группа
    # (нет ни одного сервера этой категории) строки не получает вовсе.
    local fleet_level="" fleet_line="" infra_level="" infra_line=""
    local infra_n=$(( infra_ok_n + infra_blocked_n + infra_skip_n ))

    if [[ "$total" -gt 0 ]]; then
        if [[ "$measured" -eq 0 ]]; then
            fleet_level=1; fleet_line="⚪ нет данных"
        elif [[ "$blocked_n" -eq 0 && "$unverified_n" -gt 0 ]]; then
            fleet_level=2; fleet_line="🟡 блокировок не найдено, не проверено: ${unverified_n}"
        elif [[ "$blocked_n" -eq 0 ]]; then
            fleet_level=0; fleet_line="🟢 всё чисто"
        elif (( blocked_n * 100 >= measured * ${TSPU_RED_BLOCKED_SHARE:-50} )); then
            fleet_level=3; fleet_line="🔴 серьёзные блокировки (${blocked_n} из ${measured})"
        else
            fleet_level=2; fleet_line="🟡 есть блокировки (${blocked_n} из ${measured})"
        fi
    fi

    # Красный порог инфры свой (TSPU_INFRA_RED_BLOCKED_SHARE), по умолчанию 1% —
    # то есть любой недоступный сервер: у панели или control-plane молчание
    # значит, что она недоступна, а не просто урезанный канал.
    if [[ "$infra_n" -gt 0 ]]; then
        if [[ "$infra_measured" -eq 0 ]]; then
            infra_level=1; infra_line="⚪ нет данных"
        elif [[ "$infra_blocked_n" -gt 0 ]] \
            && (( infra_blocked_n * 100 >= infra_measured * ${TSPU_INFRA_RED_BLOCKED_SHARE:-1} )); then
            infra_level=3; infra_line="🔴 недоступно ${infra_blocked_n} из ${infra_measured}"
        elif [[ "$infra_blocked_n" -gt 0 ]]; then
            infra_level=2; infra_line="🟡 недоступно ${infra_blocked_n} из ${infra_measured}"
        elif [[ "$infra_unverified_n" -gt 0 ]]; then
            infra_level=2; infra_line="🟡 доступна, не проверено: ${infra_unverified_n}"
        else
            infra_level=0; infra_line="🟢 доступна"
        fi
    fi

    # Вердикт-эмодзи идёт первым символом заголовка — виден даже в превью
    # пуша, без открытия Telegram, — поэтому берётся по худшей из групп.
    # «Нет данных» в заголовке только когда данных нет ни по одной группе;
    # если другая группа померилась, это «не всё проверено» (🟡).
    local verdict_emoji verdict_text worst=-1 lvl
    local has_data=0 has_blocked=0
    for lvl in $fleet_level $infra_level; do
        (( lvl > worst )) && worst=$lvl
        [[ "$lvl" -ne 1 ]] && has_data=1
    done
    (( blocked_n + infra_blocked_n > 0 )) && has_blocked=1

    if [[ "$worst" -lt 0 || "$has_data" -eq 0 ]]; then
        verdict_emoji="⚪"; verdict_text="нет данных"
    elif [[ "$worst" -eq 0 ]]; then
        verdict_emoji="🟢"; verdict_text="всё чисто"
    elif [[ "$worst" -eq 3 ]]; then
        verdict_emoji="🔴"; verdict_text="серьёзные блокировки"
    elif [[ "$has_blocked" -eq 1 ]]; then
        verdict_emoji="🟡"; verdict_text="есть блокировки"
    else
        verdict_emoji="🟡"; verdict_text="блокировок не найдено, не всё проверено"
    fi

    local report=""
    [[ -n "$checker_report" ]] && report="${checker_report}"$'\n\n'
    report+="${verdict_emoji} <b>Блокировка ТСПУ — ${verdict_text}</b>"$'\n\n'
    [[ -n "$fleet_line" ]] && report+="🖥 Флот: ${fleet_line}"$'\n'
    [[ -n "$infra_line" ]] && report+="🧩 Инфра: ${infra_line}"$'\n'
    [[ -n "$fleet_line$infra_line" ]] && report+=$'\n'
    report+="<tg-emoji emoji-id=\"5296588050640420683\">🕘</tg-emoji> $(msk_date '+%Y-%m-%d %H:%M') МСК"$'\n'"<i>Выборка: ${sample_line}, промахи перепроверены</i>"$'\n'

    # Сводка поднята сразу под заголовок и в НЕразворачиваемой цитате -
    # главное видно без единого клика, детали (кто именно и где) остаются
    # ниже по тем же сворачиваемым блокам, что и раньше.
    local summary_block="📊 <b>Сводка</b>"$'\n'
    if [[ "$fleet_total" -gt 0 ]]; then
        # "Без учёта инфры" явно проговариваем: зонды инфра-серверов сюда не
        # входят (у инфры отдельный вердикт по порогу TSPU_INFRA_OK_THRESHOLD).
        summary_block+="• Доступность по флоту: <b>$(( fleet_ok * 100 / fleet_total ))%</b> (${fleet_ok} из ${fleet_total} зондов)${infra_list:+ — без учёта инфры}"$'\n'
        summary_block+="• Серверов с блокировками: <b>${blocked_n} из ${measured}</b> ($(( blocked_n * 100 / measured ))%)"$'\n'
        if [[ "$city_n" -gt 0 ]]; then
            summary_block+="• Городов с блокировками: <b>${hit_cities} из ${city_n}</b> ($(( hit_cities * 100 / city_n ))%)"$'\n'
        fi
    else
        # Ни одного удавшегося замера: показывать 100% доступности здесь было
        # бы прямой ложью.
        summary_block+="• Доступность по флоту: <b>нет данных</b>"$'\n'
    fi
    local mobile_measured=$(( mobile_ok_n + mobile_blocked_n ))
    if [[ "$mobile_measured" -gt 0 ]]; then
        summary_block+="• Мобильная сеть: <b>${mobile_ok_n} из ${mobile_measured}</b> серверов доступно"$'\n'
    fi
    [[ "$skip_n" -gt 0 ]] && summary_block+="• Не удалось померить: <b>${skip_n} из ${total}</b>"$'\n'
    [[ "$excluded_n" -gt 0 ]] && summary_block+="• Исключено из проверки: <b>${excluded_n}</b>"$'\n'
    if [[ -n "$infra_list" ]]; then
        if [[ "$infra_measured" -gt 0 ]]; then
            summary_block+="• Инфра: <b>${infra_ok_n} из ${infra_measured}</b> доступно"
            [[ "$infra_skip_n" -gt 0 ]] && summary_block+=" (${infra_skip_n} требует проверки)"
            summary_block+=$'\n'
        else
            summary_block+="• Инфра: <b>нет данных</b> (${infra_skip_n} требует проверки)"$'\n'
        fi
    fi
    summary_block="${summary_block%$'\n'}"

    report+=$'\n'"<blockquote>${summary_block}</blockquote>"$'\n'

    if [[ -n "$replace_list" ]]; then
        report+=$'\n'"<blockquote expandable>🔴 <b>Под замену (${replace_n}):</b>"$'\n'"${replace_list}</blockquote>"$'\n'
    fi

    if [[ -n "$ok_list" ]]; then
        report+="<blockquote expandable><tg-emoji emoji-id=\"5258053251873400722\">✅</tg-emoji> <b>Доступно (${ok_n}):</b>"$'\n'"${ok_list}</blockquote>"$'\n'
    fi

    # Инфра - отдельным блоком от основного флота: свой список, свой счётчик,
    # без процентов и городов (см. _skynet_tspu_summarize_server).
    if [[ -n "$infra_list" ]]; then
        local infra_total_n=$(( infra_ok_n + infra_blocked_n + infra_skip_n ))
        report+=$'\n'"<blockquote expandable>🧩 <b>Инфра (${infra_total_n}):</b>"$'\n'"${infra_list}</blockquote>"$'\n'
    fi

    # Отдельного списка заблокированных серверов нет: где именно режут -
    # видно в разделе по городам, а он же называет и оператора. Список
    # остаётся только в режиме common, где городов не бывает вовсе и иначе
    # заблокированные серверы просто не попали бы в отчёт.
    if [[ -n "$fail_list" && -z "$geo_list" ]]; then
        report+=$'\n'"<blockquote expandable><tg-emoji emoji-id=\"5258190433128834075\">👎</tg-emoji> <b>Заблокировано (${blocked_n}):</b>"$'\n'"${fail_list}</blockquote>"$'\n'
    fi

    if [[ -n "$skip_list" ]]; then
        report+=$'\n'"<blockquote expandable><tg-emoji emoji-id=\"5242222002420346059\">⬇️</tg-emoji> <b>Требуют проверки (${skip_n}):</b>"$'\n'"${skip_list}</blockquote>"$'\n'
    fi

    if [[ -n "$geo_list" ]]; then
        report+=$'\n'"<blockquote expandable><tg-emoji emoji-id=\"5240241223632954241\">🌍</tg-emoji> <b>Блокировки по городам (${hit_cities}):</b>"$'\n'"${geo_list}"
        [[ -n "$clean_list" ]] && report+=$'\n'"<i>Чисто: ${clean_list}</i>"$'\n'
        report+="</blockquote>"$'\n'
    fi

    # Мобильная сеть - свой сворачиваемый блок по каждому серверу. Зондов в
    # мобильных сетях единицы, поэтому в шапке прямо сказано, чьи и где:
    # это сигнал с конкретной сети, а не статистика по стране.
    if [[ -n "$mobile_list" ]]; then
        mobile_list="${mobile_list%$'\n'}"
        report+=$'\n'"<blockquote expandable>📱 <b>Мобильная сеть (${mobile_ok_n} из ${mobile_measured} доступно):</b>"$'\n'"<i>${mobile_where}</i>"$'\n'"${mobile_list}</blockquote>"$'\n'
    fi

    if [[ -n "$excluded_list" ]]; then
        report+=$'\n'"<blockquote expandable>🚫 <b>Исключены из проверки (${excluded_n}):</b>"$'\n'"${excluded_list}</blockquote>"$'\n'
    fi

    if [[ "$send_tg" -eq 0 ]]; then
        log "CensorCheck: проверка из панели (${total} серверов, ${blocked_n} заблокировано, ${skip_n} пропущено, ${excluded_n} исключено), Telegram не настроен - отчёт не отправлен."
        return 0
    fi

    if _skynet_censorcheck_tg_send "$report"; then
        [[ "$verbose" -eq 1 ]] && printf_ok "Отчёт отправлен в Telegram (${total} серверов, ${blocked_n} заблокировано, ${skip_n} пропущено, ${excluded_n} исключено)."
        log "CensorCheck: отчёт отправлен (${total} серверов, ${blocked_n} заблокировано, ${skip_n} пропущено, ${excluded_n} исключено)."
        return 0
    else
        [[ "$verbose" -eq 1 ]] && printf_error "Не удалось отправить отчёт в Telegram."
        log "CensorCheck: ОШИБКА отправки отчёта в Telegram."
        return 1
    fi
}

# ============================================================ #
#                 РАЗОВАЯ ПРОВЕРКА АДРЕСА НЕ ИЗ ФЛОТА           #
# ============================================================ #

# Тот же замер, что у сервера флота (зонды, перепроверка промахов,
# контроль), но по адресу, которого в базе нет: чужой сервер перед покупкой,
# сайт, новый VPS до добавления во флот. Результат - только на экран и в
# лог, в Telegram ничего не уходит и состояние виджета инфры не трогается.
#
# Домен резолвится в IPv4 здесь, на контрольном хосте: зонды бьют по IP
# (af=4), а резолв на стороне зонда ловил бы подмену DNS у оператора вместо
# блокировки IP. SNI по умолчанию - сам домен: сайт проверяется под своим
# именем, а не под маской из Reality-конфига.
_skynet_censorcheck_check_address() {
    clear
    menu_header "🔎 Проверка IP"
    printf_description "Разовый замер зондами RIPE Atlas по IP-адресу или домену,"
    printf_description "которого нет в базе флота. Результат — только на экран,"
    printf_description "без отчёта в Telegram."
    echo ""

    if [[ -z "${RIPE_API_KEY:-}" ]]; then
        printf_error "Сначала настрой RIPE Atlas ключ [k]."
        wait_for_enter
        return
    fi

    ensure_package "python3" >/dev/null 2>&1 || true

    local target; target=$(ask_non_empty "IP-адрес или домен") || return
    target="${target// /}"
    # Вставленная ссылка целиком: схема, путь и порт отрезаются.
    target="${target#*://}"
    target="${target%%/*}"
    target="${target%%:*}"

    local ip="" sni_default="${TSPU_REALITY_SNI:-max.ru}"
    if [[ "$target" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]]; then
        local octet
        for octet in "${BASH_REMATCH[@]:1}"; do
            if (( 10#$octet > 255 )); then
                printf_error "Некорректный IP-адрес: ${target}"
                wait_for_enter
                return
            fi
        done
        ip="$target"
    elif [[ "$target" =~ ^[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?(\.[A-Za-z0-9]([A-Za-z0-9-]*[A-Za-z0-9])?)+$ ]]; then
        ip=$(python3 -c 'import socket, sys; print(socket.gethostbyname(sys.argv[1]))' "$target" 2>/dev/null)
        if [[ -z "$ip" ]]; then
            printf_error "Не удалось получить IPv4-адрес домена ${target}."
            wait_for_enter
            return
        fi
        printf_info "${target} → ${ip}"
        sni_default="$target"
    else
        printf_error "Это не IPv4-адрес и не домен: ${target}"
        wait_for_enter
        return
    fi

    local sni; sni=$(ask_non_empty "SNI для пробы" "$sni_default") || return

    local probes_out; probes_out=$(_skynet_tspu_py probes "$RIPE_API_KEY" 2>/dev/null)
    if [[ "$probes_out" != OK\ * ]]; then
        printf_error "Не удалось собрать выборку зондов RIPE Atlas (${probes_out:-нет ответа})."
        wait_for_enter
        return
    fi
    local _p probe_n city_n
    read -r _p probe_n city_n <<< "$(echo "$probes_out" | head -1)"

    echo ""
    printf_description "Цель: ${C_GREEN}${ip}${C_RESET}, SNI ${C_GREEN}${sni}${C_RESET}"
    printf_description "Зондов: ${probe_n}, цена замера: ${C_YELLOW}$(( probe_n * _CENSORCHECK_CREDITS_PER_PROBE ))${C_RESET} кредитов RIPE Atlas"
    printf_description "  (плюс перепроверка, если будут промахи)"
    echo ""
    ask_yes_no "Запустить замер?" "y" || return

    printf_info "Меряю, промахи перепроверяются отдельно — это займёт пару минут."

    local tmp_dir; tmp_dir=$(mktemp -d)
    printf '1\t%s\n' "$ip" > "${tmp_dir}/.targets"
    _skynet_tspu_py fleet "$RIPE_API_KEY" "$sni" "${tmp_dir}/.targets" "$tmp_dir" >/dev/null 2>&1
    _skynet_tspu_summarize_server "$tmp_dir" 1 > "${tmp_dir}/1.result"

    local -A asn_titles=()
    local a_num a_name
    while IFS=$'\t' read -r a_num a_name; do
        [[ -n "$a_num" ]] || continue
        asn_titles[$a_num]="$a_name"
    done < <(_skynet_tspu_py asnnames 2>/dev/null)

    local result; result=$(head -1 "${tmp_dir}/1.result")
    local kind="${result%% *}" detail="${result#* }"
    [[ "$detail" == "$result" ]] && detail=""

    echo ""
    case "$kind" in
        AVAILABLE) printf_ok "${target}: доступен из сетей РФ${detail:+ (${detail})}" ;;
        BLOCKED)   printf_warning "${target}: блокировка — ${detail}" ;;
        *)         printf_warning "${target}: не удалось померить — ${detail}" ;;
    esac
    if [[ "${TSPU_POSTQ_CHECKER:-0}" == 1 ]]; then
        _skynet_tspu_fetch_vpn_status "$tmp_dir"
        printf '%s (%s)\n' "$target" "$ip" > "$tmp_dir/1.name"
        python3 "$_TSPU_STORE_SCRIPT" checker-one "$tmp_dir"
    fi
    log "CensorCheck: ручная проверка ${target} (${ip}, SNI ${sni}) — ${result} [$(head -1 "${tmp_dir}/1.out" 2>/dev/null)]"

    # Города и мобильная сеть - в том же виде, что раздел географии отчёта,
    # но операторы прямо в строке: сервер здесь один.
    local _c miss pct asns city ops op
    while read -r _c miss pct asns city; do
        [[ -n "$city" ]] || continue
        ops=""
        for a_num in $(printf '%s' "$asns" | tr ',' '\n' | sort -un); do
            [[ "$a_num" =~ ^[0-9]+$ ]] || continue
            op="${_TSPU_ASN_NAMES[$a_num]:-${asn_titles[$a_num]:-AS$a_num}}"
            [[ ", ${ops}" == *", ${op}, "* ]] && continue
            ops+="${op}, "
        done
        ops="${ops%, }"
        printf_description "  • ${city} — доступно ${pct}%${ops:+, режет: ${ops}}"
    done < <(grep '^CITY ' "${tmp_dir}/1.result")

    local _m m_miss m_pct m_asns
    read -r _m m_miss m_pct m_asns < <(grep '^MOBILE ' "${tmp_dir}/1.result")
    if [[ -n "${m_miss:-}" ]]; then
        if [[ "$m_miss" -eq 0 ]]; then
            printf_description "  • 📱 Мобильная сеть — доступен"
        else
            printf_description "  • 📱 Мобильная сеть — доступно ${m_pct}%"
        fi
    fi

    # Что ответили зонды с подтверждённым промахом - на экран и в лог.
    local p_tag p_id p_asn p_city p_first p_again p_where
    while IFS=$'\t' read -r p_tag p_id p_asn p_city p_first p_again; do
        [[ "$p_tag" == PROBE ]] || continue
        p_where="${_TSPU_ASN_NAMES[$p_asn]:-${asn_titles[$p_asn]:-AS$p_asn}}"
        [[ "$p_city" != "-" ]] && p_where+=", ${p_city}"
        printf_description "    зонд ${p_id} (${p_where}): ${p_first}; повтор: ${p_again}"
        log "CensorCheck:   зонд ${p_id} (${p_where}): ${p_first}; повтор: ${p_again}"
    done < "${tmp_dir}/1.out"

    rm -rf "$tmp_dir"
    echo ""
    wait_for_enter
}

# ============================================================ #
#                       ПЛАНИРОВЩИК (CRON)                     #
# ============================================================ #

_skynet_censorcheck_cron_exec_path() {
    if [[ -x "${INSTALL_PATH:-}" ]]; then
        echo "$INSTALL_PATH"
    else
        echo "${SCRIPT_DIR}/reshala.sh"
    fi
}

# Понимает ли установленный cron переменную CRON_TZ (Vixie-cron в Debian/Ubuntu
# и cronie — да, busybox crond — нет). Ищем литерал прямо в бинарнике: man-страниц
# на голом сервере может не быть, а в cron с поддержкой строка есть всегда.
_skynet_censorcheck_cron_has_tz() {
    local bin
    for bin in /usr/sbin/cron /usr/sbin/crond /usr/bin/crond /sbin/cron; do
        [[ -x "$bin" ]] || continue
        grep -qa "CRON_TZ" "$bin" 2>/dev/null && return 0
    done
    return 1
}

# Переводит московское время в локальное время сервера — для cron без CRON_TZ.
# Считаем арифметикой по текущему смещению сервера (date +%z), а не через
# `date -d "TZ=..."`: последнее есть только в GNU date. Печатает "часы минуты".
# Смещение действует только сейчас: в зоне с переходом на летнее время часы
# отсюда через полгода устареют, поэтому в cron без CRON_TZ идёт только минута
# (см. _skynet_censorcheck_write_cron).
_skynet_censorcheck_msk_to_local() {
    local hour="$1" minute="$2"
    local z; z=$(date +%z)   # вида +0300 / -0500
    local offset=$(( 10#${z:1:2} * 60 + 10#${z:3:2} ))
    [[ "${z:0:1}" == "-" ]] && offset=$(( -offset ))

    local total=$(( 10#$hour * 60 + 10#$minute - RESHALA_TZ_OFFSET_MIN + offset ))
    total=$(( (total % 1440 + 1440) % 1440 ))
    echo "$(( total / 60 )) $(( total % 60 ))"
}

# Времена запусков (МСК, "HH:MM") — по одному на строку, по возрастанию.
# Источник правды — строки "# reshala-msk-time": по полям cron время
# пользователя уже не восстановить (мы могли перевести его в зону сервера).
# Формат тот же, что был у версии с одним запуском в день, — расписание,
# заданное до этой правки, читается как обычное расписание из одного пункта.
_skynet_censorcheck_times() {
    [[ -f "$_CENSORCHECK_CRON_FILE" ]] || return 0
    sed -n 's/^# reshala-msk-time //p' "$_CENSORCHECK_CRON_FILE" 2>/dev/null | sort -u
}

# Перезаписывает cron-файл под переданный список времён "HH:MM" (МСК).
# Пустой список = расписание выключено, файл удаляется.
_skynet_censorcheck_write_cron() {
    if [[ $# -eq 0 ]]; then
        rm -f "$_CENSORCHECK_CRON_FILE"
        return 0
    fi

    local exec_path; exec_path=$(_skynet_censorcheck_cron_exec_path)

    # Поля cron считаются в часовом поясе сервера. Либо просим считать по Москве
    # сам cron (CRON_TZ), либо, если он этого не умеет, переводим время сами.
    local has_tz=0
    _skynet_censorcheck_cron_has_tz && has_tz=1

    local tz_line
    if [[ "$has_tz" -eq 1 ]]; then
        tz_line="CRON_TZ=${RESHALA_TZ}"
    else
        tz_line="# Этот cron не понимает CRON_TZ, поэтому задания запускаются каждый час и"$'\n'"# сами проверяют час по Москве: пояс сервера и перевод часов на них не влияют."$'\n'"# reshala-msk-guard-v2"
    fi

    local body="" t hour minute cron_hour cron_minute
    local offset_s=$(( RESHALA_TZ_OFFSET_MIN * 60 ))
    while IFS= read -r t; do
        [[ -n "$t" ]] || continue
        hour="${t%%:*}"; minute="${t##*:}"
        # 10# — иначе "09" уедет в арифметику как восьмеричное и сломает запись.
        body+="# reshala-msk-time ${t}"$'\n'
        if [[ "$has_tz" -eq 1 ]]; then
            body+="$((10#$minute)) $((10#$hour)) * * * root ${exec_path} censorcheck-report >> ${LOGFILE} 2>&1"$'\n'
        else
            # Час считаем от времени Unix: это не зависит от пояса сервера и
            # tzdata. Каждый знак процента в cron пишется как "\%", включая
            # остаток от деления: голый % cron считает концом команды и
            # отрезает остальное, и задание молча падает (так было в v3.180).
            read -r cron_hour cron_minute <<< "$(_skynet_censorcheck_msk_to_local "$hour" "$minute")"
            body+="$((10#$cron_minute)) * * * * root [ \$(( (\$(date +\\%s) + ${offset_s}) / 3600 \\% 24 )) -eq $((10#$hour)) ] && ${exec_path} censorcheck-report >> ${LOGFILE} 2>&1"$'\n'
        fi
    done < <(printf '%s\n' "$@" | sort -u)
    body="${body%$'\n'}"   # завершающий перевод строки добавит сам heredoc

    cat > "$_CENSORCHECK_CRON_FILE" << EOF
# Reshala: отчёт "Блокировка ТСПУ" по флоту Skynet.
# Управляется через: reshala -> 🌐 Skynet -> [t] -> [e].
# Один пункт расписания = пара строк: "# reshala-msk-time HH:MM" (что задал
# пользователь, по Москве) и само задание cron.
${tz_line}
${body}
EOF
    chmod 644 "$_CENSORCHECK_CRON_FILE"
}

# Переписывает расписание старых форматов. Времена берёт из меток в самом файле:
# - часы cron записаны по поясу сервера и сдвигаются при переводе часов;
# - "reshala-msk-guard" из v3.180-v3.181: неэкранированный % в проверке часа,
#   cron обрезал по нему команду, и отчёт не запускался вовсе.
_skynet_censorcheck_refresh_cron() {
    [[ -f "$_CENSORCHECK_CRON_FILE" ]] || return 0
    grep -qE '^CRON_TZ=|reshala-msk-guard-v2' "$_CENSORCHECK_CRON_FILE" && return 0
    local -a times=(); mapfile -t times < <(_skynet_censorcheck_times)
    [[ ${#times[@]} -gt 0 ]] || return 0
    _skynet_censorcheck_write_cron "${times[@]}"
    log "CensorCheck: расписание переписано, запуск теперь не зависит от пояса сервера."
}

_skynet_censorcheck_add_time() {
    local -a times=(); mapfile -t times < <(_skynet_censorcheck_times)

    local hour minute new
    hour=$(ask_number_in_range "Час запуска по Москве (0-23)" 0 23 "9") || return
    minute=$(ask_number_in_range "Минута запуска (0-59)" 0 59 "0") || return
    new=$(printf '%02d:%02d' "$((10#$hour))" "$((10#$minute))")

    local t
    for t in ${times[@]+"${times[@]}"}; do
        if [[ "$t" == "$new" ]]; then
            printf_warning "Запуск в ${new} МСК уже есть в расписании."
            sleep 1
            return
        fi
    done

    if (( ${#times[@]} >= _CENSORCHECK_SOFT_LIMIT )); then
        echo ""
        printf_warning "Сейчас проверок в день: ${#times[@]}."
        printf_description "Каждый прогон — измерение RIPE Atlas на каждый сервер флота"
        printf_description "и ещё одно сообщение в Telegram. Норма — 3-4 раза в день."
        echo ""
        ask_yes_no "Всё равно добавить ${new} МСК?" "n" || return
    fi

    times+=("$new")
    _skynet_censorcheck_write_cron "${times[@]}"
    printf_ok "Добавлен запуск в ${new} МСК. Всего в расписании: ${#times[@]}."
    sleep 1
}

_skynet_censorcheck_remove_time() {
    local -a times=(); mapfile -t times < <(_skynet_censorcheck_times)

    if [[ ${#times[@]} -eq 0 ]]; then
        printf_info "Расписание и так пустое."
        sleep 1
        return
    fi

    local idx
    idx=$(ask_number_in_range "Номер запуска для удаления (1-${#times[@]}, 0 — отмена)" 0 "${#times[@]}" "0") || return
    [[ "$((10#$idx))" -eq 0 ]] && return

    local -a rest=()
    local i
    for i in "${!times[@]}"; do
        [[ "$i" -eq $((10#$idx - 1)) ]] && continue
        rest+=("${times[$i]}")
    done

    _skynet_censorcheck_write_cron ${rest[@]+"${rest[@]}"}
    if [[ ${#rest[@]} -eq 0 ]]; then
        printf_ok "Удалён последний пункт — автоматические проверки выключены."
    else
        printf_ok "Удалён запуск в ${times[$((10#$idx - 1))]} МСК. Осталось: ${#rest[@]}."
    fi
    sleep 1
}

_skynet_censorcheck_clear_cron() {
    if [[ -f "$_CENSORCHECK_CRON_FILE" ]]; then
        rm -f "$_CENSORCHECK_CRON_FILE"
        printf_ok "Расписание очищено, автоматические проверки выключены."
    else
        printf_info "Расписание и так было пустым."
    fi
    sleep 1
}

# ============================================================ #
#                          МЕНЮ                                #
# ============================================================ #

# Печатает список пунктов расписания в человекочитаемом виде для строки статуса:
# "09:00, 15:00, 21:00 МСК".
_skynet_censorcheck_times_inline() {
    local -a times=(); mapfile -t times < <(_skynet_censorcheck_times)
    [[ ${#times[@]} -eq 0 ]] && return
    local joined; joined=$(printf '%s, ' "${times[@]}")
    printf '%s МСК' "${joined%, }"
}

# Режим проверки и состав выборки: что проверяется, сколько это стоит за
# прогон и кнопка пересобрать набор зондов, не дожидаясь суточного
# протухания кэша.
_skynet_censorcheck_probe_set_menu() {
    while true; do
        clear
        menu_header "🛰 Режим проверки и выборка зондов"

        local mode="${TSPU_CHECK_MODE:-geo}"
        if [[ "$mode" == "common" ]]; then
            printf_description "Режим: ${C_GREEN}общая проверка${C_RESET}"
            printf_description "Зонды берутся в сетях крупных операторов, как в исходном"
            printf_description "censorcheck.tlab.pw. В отчёте — один процент на сервер и"
            printf_description "список операторов, без разбивки по городам. Дешевле."
        else
            printf_description "Режим: ${C_GREEN}проверка по географии${C_RESET}"
            printf_description "Зонды берутся по городам: ТСПУ ставят у оператора в"
            printf_description "конкретном регионе, и блокировка в Новосибирске ничего не"
            printf_description "говорит про Краснодар. В отчёте — раздел «География"
            printf_description "блокировок» с городами и операторами. Зондов больше."
        fi
        printf_description "Набор фиксируется на сутки — иначе проценты разных"
        printf_description "серверов несравнимы между собой."
        echo ""

        if [[ -z "${RIPE_API_KEY:-}" ]]; then
            printf_error "Сначала настрой RIPE Atlas ключ [k]."
            wait_for_enter
            return
        fi

        local out; out=$(_skynet_tspu_py probes "$RIPE_API_KEY" 2>/dev/null)
        if [[ "$out" != OK\ * ]]; then
            printf_error "Не удалось собрать выборку (${out:-нет ответа})."
            wait_for_enter
            return
        fi

        local _p probe_n city_n
        read -r _p probe_n city_n <<< "$(echo "$out" | head -1)"

        if [[ "$city_n" -gt 0 ]]; then
            printf_description "Зондов: ${C_GREEN}${probe_n}${C_RESET} в ${C_GREEN}${city_n}${C_RESET} городах"
            printf_description "  (по ${TSPU_CITY_PROBES:-5} на город, город берётся от ${TSPU_CITY_MIN_PROBES:-5} доступных зондов)"
            echo ""

            local cnt city
            while read -r _p cnt city; do
                [[ -n "$city" ]] || continue
                printf_description "  • ${city} — ${cnt}"
            done < <(echo "$out" | grep '^CITY ')
        else
            printf_description "Зондов: ${C_GREEN}${probe_n}${C_RESET} в сетях крупных операторов"
        fi

        # Мобильные зонды - сверх городских, без квоты: все, какие есть.
        local m_asn m_place
        while read -r _p m_asn m_place; do
            [[ -n "$m_asn" ]] || continue
            local m_op="${_TSPU_ASN_NAMES[$m_asn]:-AS$m_asn}"
            [[ "$m_place" != "-" ]] && m_op+=", ${m_place}"
            printf_description "  • 📱 Мобильная сеть — ${m_op}"
        done < <(echo "$out" | grep '^MOBILE ')
        echo ""

        # Прикидка по кредитам считается по чистому прогону, без блокировок:
        # перепроверка тратится только на промахнувшиеся зонды, и на спокойном
        # флоте её просто нет. При реальной блокировке добавится повтор по
        # промахнувшимся зондам каждого сервера и один общий контроль.
        local fleet_n; fleet_n=$(_skynet_tspu_target_count)
        local excluded_n; excluded_n=$(_skynet_tspu_excluded_count)
        local per_msm=$(( probe_n * _CENSORCHECK_CREDITS_PER_PROBE ))
        local per_run=$(( per_msm * fleet_n ))
        local runs; runs=$(_skynet_censorcheck_times | grep -c .)

        printf_description "Цена прогона: ${C_YELLOW}${per_run}${C_RESET} кредитов RIPE Atlas"
        printf_description "  (${probe_n} зондов × 10 × ${fleet_n} серверов, без блокировок$([[ "$excluded_n" -gt 0 ]] && echo ", ${excluded_n} исключено"))"
        if [[ "$runs" -gt 0 ]]; then
            printf_description "В сутки при ${runs} прогонах: ${C_YELLOW}$(( per_run * runs ))${C_RESET} кредитов"
            printf_description "  (свой зонд RIPE Atlas приносит 21600 кредитов в сутки)"
        fi
        echo ""

        if [[ "$mode" == "common" ]]; then
            printf_menu_option "m" "Переключить на проверку по географии"
        else
            printf_menu_option "m" "Переключить на общую проверку"
        fi
        printf_menu_option "u" "Пересобрать набор зондов сейчас"
        printf_menu_option "b" "Назад"
        echo ""

        local choice; choice=$(safe_read "Выбор: " "") || { _LAST_CTRLC_SIGNALED=0; continue; }
        case "$choice" in
            [mM])
                # Набор зондов у режимов разный, поэтому кэш пересобирается
                # сразу же — иначе до конца суток проверка шла бы старым
                # набором, а отчёт обещал бы новый режим.
                local new_mode="common"
                [[ "$mode" == "common" ]] && new_mode="geo"
                set_config_var "TSPU_CHECK_MODE" "$new_mode"
                TSPU_CHECK_MODE="$new_mode"
                printf_info "Пересобираю набор под новый режим..."
                _skynet_tspu_py probes "$RIPE_API_KEY" --refresh >/dev/null 2>&1 \
                    && printf_ok "Готово." || printf_error "Не удалось пересобрать набор."
                sleep 1
                ;;
            [uU])
                printf_info "Пересобираю набор (опрос RIPE Atlas и имён операторов)..."
                if _skynet_tspu_py probes "$RIPE_API_KEY" --refresh >/dev/null 2>&1; then
                    printf_ok "Готово."
                else
                    printf_error "Не удалось пересобрать набор."
                fi
                sleep 1
                ;;
            [bB]) break ;;
            *) printf_error "Неверный выбор."; sleep 1 ;;
        esac
    done
}

# Какие серверы флота участвуют в проверке ТСПУ. Исключённые хранятся в
# TSPU_EXCLUDED_SERVERS (настройки, см. set_config_var) как список имён через запятую -
# тот же приём, что ENABLED_WIDGETS в config/reshala.conf. Привязка
# идёт по имени сервера (уникальный ключ в базе флота).
_skynet_censorcheck_servers_menu() {
    while true; do
        clear
        menu_header "🖥 Серверы в проверке ТСПУ"
        printf_description "Исключённый сервер не бьётся зондами RIPE Atlas и не тратит"
        printf_description "кредиты. В отчёте о нём отдельная строка «исключён из проверки»."
        echo ""

        if [[ ! -s "$FLEET_DATABASE_FILE" ]]; then
            printf_warning "Флот пуст, выбирать нечего."
            wait_for_enter
            return
        fi

        local excluded; excluded=$(get_config_var "TSPU_EXCLUDED_SERVERS")

        local -a names=()
        local i=1 name user ip port key_path sudo_pass category sni
        while IFS='|' read -r name user ip port key_path sudo_pass category sni; do
            [[ -z "$name" ]] && continue
            name="${name%$'\r'}"
            names[$i]="$name"

            local status status_color
            if _skynet_tspu_csv_contains "$name" "$excluded"; then
                status="ИСКЛЮЧЁН"; status_color="${C_RED}"
            elif [[ "$category" == infra && -z "$sni" ]]; then
                status="БЕЗ SNI"; status_color="${C_YELLOW}"
            else
                status="ПРОВЕРЯЕТСЯ"; status_color="${C_GREEN}"
            fi

            local menu_text; menu_text=$(printf "%b%-12s%b - %s (%s) [%s]" "$status_color" "[$status]" "${C_RESET}" "$name" "$ip" "$(_skynet_category_label "$category")")
            printf_menu_option "$i" "$menu_text"
            ((i++))
        done < "$FLEET_DATABASE_FILE"

        echo ""
        printf_menu_option "b" "Назад"
        echo ""

        local choice; choice=$(safe_read "Номер сервера для переключения или буква: " "") || { _LAST_CTRLC_SIGNALED=0; continue; }
        case "$choice" in
            [bB]) break ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && [[ -n "${names[$choice]:-}" ]]; then
                    local selected="${names[$choice]}"
                    if _skynet_tspu_csv_contains "$selected" "$excluded"; then
                        excluded=$(_skynet_tspu_csv_remove "$selected" "$excluded")
                        printf_ok "Сервер '${selected}' снова участвует в проверке."
                    else
                        if [[ -z "$excluded" ]]; then
                            excluded="$selected"
                        else
                            excluded="$excluded,$selected"
                        fi
                        printf_ok "Сервер '${selected}' исключён из проверки."
                    fi
                    set_config_var "TSPU_EXCLUDED_SERVERS" "$excluded"
                    sleep 1
                else
                    printf_error "Неверный выбор."
                    sleep 1
                fi
                ;;
        esac
    done
}

# Пороги оценки блокировок. Меняют только то, как готовые результаты зондов
# раскладываются по вердиктам - выборку зондов и цену прогона не трогают.
# Значения пишутся в настройки (set_config_var) и сразу же в переменную
# текущей сессии, чтобы [r] «Запустить сейчас» шёл уже по новым порогам.
_skynet_censorcheck_set_threshold() {
    local key="$1" label="$2" default="$3"
    local current="${!key:-$default}" value
    echo ""
    printf_description "${label}"
    printf_description "Сейчас: ${C_GREEN}${current}%${C_RESET}, по умолчанию ${default}%. Целое число 1-100, «-» — сбросить."
    value=$(safe_read "Новое значение" "$current") || { _LAST_CTRLC_SIGNALED=0; return; }
    value="${value//[[:space:]%]/}"
    [[ "$value" == "-" ]] && value="$default"
    if [[ ! "$value" =~ ^[0-9]+$ ]] || (( 10#$value < 1 || 10#$value > 100 )); then
        printf_error "Нужно целое число от 1 до 100."
        sleep 1
        return
    fi
    value=$((10#$value))
    set_config_var "$key" "$value" || { printf_error "Не удалось сохранить настройку."; sleep 1; return; }
    printf -v "$key" '%s' "$value"
    printf_ok "Сохранено: ${value}%."
    sleep 1
}

# Сброс группы порогов: аргументы вида КЛЮЧ=значение.
_skynet_censorcheck_reset_thresholds() {
    local k v
    for k in "$@"; do
        v="${k#*=}"; k="${k%%=*}"
        set_config_var "$k" "$v" && printf -v "$k" '%s' "$v"
    done
    printf_ok "Пороги сброшены к умолчаниям."
    sleep 1
}

_skynet_censorcheck_fleet_thresholds_menu() {
    while true; do
        clear
        menu_header "🖥 Пороги оценки: флот"
        printf_description "VPN-ноды флота. Сервер заблокирован уже при одном подтверждённом"
        printf_description "промахе зонда (промахнулся дважды и дотянулся до контроля) — это"
        printf_description "правило, а не порог. Ниже — то, что настраивается."
        echo ""

        local red="${TSPU_RED_BLOCKED_SHARE:-50}"
        local share="${TSPU_REPLACE_CITY_SHARE:-50}" avg="${TSPU_REPLACE_AVG_THRESHOLD:-55}"

        printf_menu_option "1" "🔴 «Серьёзные блокировки» от ${C_GREEN}${red}%${C_RESET} заблокированных серверов"
        printf_menu_option "2" "«Под замену»: блокировка минимум в ${C_GREEN}${share}%${C_RESET} городов"
        printf_menu_option "3" "«Под замену»: средняя доступность по ним ниже ${C_GREEN}${avg}%${C_RESET}"
        echo ""
        printf_description "Строка «Флот» в отчёте: ⚪ нет данных · 🟢 всё чисто ·"
        printf_description "🟡 есть блокировки (меньше порога [1]) · 🔴 порог [1] достигнут."
        printf_description "В «Под замену» сервер попадает, только если выполнены [2] и [3] сразу."
        echo ""
        printf_menu_option "d" "Сбросить пороги флота к умолчаниям (50 / 50 / 55)"
        printf_menu_option "b" "Назад"
        echo ""

        local choice; choice=$(safe_read "Выбор: " "") || { _LAST_CTRLC_SIGNALED=0; continue; }
        case "$choice" in
            1) _skynet_censorcheck_set_threshold TSPU_RED_BLOCKED_SHARE \
                   "Флот красный, если заблокировано не меньше N% измеренных серверов." 50 ;;
            2) _skynet_censorcheck_set_threshold TSPU_REPLACE_CITY_SHARE \
                   "«Под замену»: сервер заблокирован минимум в N% городов выборки." 50 ;;
            3) _skynet_censorcheck_set_threshold TSPU_REPLACE_AVG_THRESHOLD \
                   "«Под замену»: средняя доступность по заблокированным городам ниже N%." 55 ;;
            [dD]) _skynet_censorcheck_reset_thresholds TSPU_RED_BLOCKED_SHARE=50 \
                      TSPU_REPLACE_CITY_SHARE=50 TSPU_REPLACE_AVG_THRESHOLD=55 ;;
            [bB]) break ;;
            *) printf_error "Неверный выбор."; sleep 1 ;;
        esac
    done
}

_skynet_censorcheck_infra_thresholds_menu() {
    while true; do
        clear
        menu_header "🧩 Пороги оценки: инфра"
        printf_description "Панели и control-plane (категория «инфра»). Оцениваются грубо:"
        printf_description "доступен или нет, без процентов и городов, и в доступность"
        printf_description "флота не входят."
        echo ""

        local ok="${TSPU_INFRA_OK_THRESHOLD:-60}" red="${TSPU_INFRA_RED_BLOCKED_SHARE:-1}"
        local red_hint="от ${C_GREEN}${red}%${C_RESET} недоступных серверов"
        [[ "$red" -eq 1 ]] && red_hint="при ${C_GREEN}любом${C_RESET} недоступном сервере (1%)"

        printf_menu_option "1" "Сервер доступен от ${C_GREEN}${ok}%${C_RESET} дошедших зондов"
        printf_menu_option "2" "🔴 Инфра красная ${red_hint}"
        echo ""
        printf_description "Строка «Инфра» в отчёте: ⚪ нет данных · 🟢 доступна ·"
        printf_description "🟡 недоступна часть (меньше порога [2]) или не всё проверено ·"
        printf_description "🔴 порог [2] достигнут."
        echo ""
        printf_menu_option "d" "Сбросить пороги инфры к умолчаниям (60 / 1)"
        printf_menu_option "b" "Назад"
        echo ""

        local choice; choice=$(safe_read "Выбор: " "") || { _LAST_CTRLC_SIGNALED=0; continue; }
        case "$choice" in
            1) _skynet_censorcheck_set_threshold TSPU_INFRA_OK_THRESHOLD \
                   "Инфра-сервер считается доступным, если до него дошло не меньше N% зондов." 60 ;;
            2) _skynet_censorcheck_set_threshold TSPU_INFRA_RED_BLOCKED_SHARE \
                   "Инфра красная, если недоступно не меньше N% измеренных серверов (1 — любой)." 1 ;;
            [dD]) _skynet_censorcheck_reset_thresholds TSPU_INFRA_OK_THRESHOLD=60 \
                      TSPU_INFRA_RED_BLOCKED_SHARE=1 ;;
            [bB]) break ;;
            *) printf_error "Неверный выбор."; sleep 1 ;;
        esac
    done
}

_skynet_censorcheck_schedule_menu() {
    while true; do
        clear
        menu_header "🗓 Расписание проверок ТСПУ"
        printf_description "Каждый пункт расписания — отдельный прогон по всему флоту"
        printf_description "(один замер на сервер, промахи перепроверяются) с отдельным"
        printf_description "отчётом в Telegram. Норма — 3-4 прогона в день."
        echo ""

        local -a times=(); mapfile -t times < <(_skynet_censorcheck_times)
        if [[ ${#times[@]} -eq 0 ]]; then
            if [[ -f "$_CENSORCHECK_CRON_FILE" ]]; then
                # Файл есть, а разметки времени в нём нет: правили руками или он
                # остался от версии без метки. Что там за время — не угадать.
                printf_description "${C_YELLOW}Задание cron есть, но время в нём не размечено${C_RESET} —"
                printf_description "задай расписание заново через [a], старое будет перезаписано."
            else
                printf_description "${C_RED}Расписание пустое${C_RESET} — автоматические проверки выключены."
            fi
        else
            printf_description "Запусков в день: ${C_GREEN}${#times[@]}${C_RESET}"
            local i
            for i in "${!times[@]}"; do
                printf_description "  $((i + 1)). ${C_GREEN}${times[$i]}${C_RESET} МСК"
            done
        fi
        echo ""

        printf_menu_option "a" "Добавить время"
        printf_menu_option "x" "Удалить время"
        printf_menu_option "c" "Очистить расписание (выключить проверки)"
        echo ""
        printf_menu_option "b" "Назад"
        echo ""

        local choice; choice=$(safe_read "Выбор: " "") || { _LAST_CTRLC_SIGNALED=0; continue; }
        case "$choice" in
            [aA]) _skynet_censorcheck_add_time ;;
            [xX]) _skynet_censorcheck_remove_time ;;
            [cC]) _skynet_censorcheck_clear_cron ;;
            [bB]) break ;;
            *) printf_error "Неверный выбор."; sleep 1 ;;
        esac
    done
}

_skynet_censorcheck_menu() {
    _skynet_censorcheck_refresh_cron
    enable_graceful_ctrlc
    while true; do
        clear
        menu_header "📡 Отчёт «Блокировка ТСПУ» в Telegram"
        printf_description "По расписанию бьёт зондами RIPE Atlas из городов России в IP"
        printf_description "каждого сервера флота и присылает сводный отчёт в Telegram —"
        printf_description "с разбором, в каких городах и чьи сети режут доступ."
        echo ""

        local tg_status="${C_RED}не настроен${C_RESET}"
        [[ -n "${TG_BOT_TOKEN:-}" && -n "${TG_CHAT_ID:-}" ]] && tg_status="${C_GREEN}настроен${C_RESET}"

        local ripe_status="${C_RED}не настроен${C_RESET}"
        [[ -n "${RIPE_API_KEY:-}" ]] && ripe_status="${C_GREEN}настроен${C_RESET}"

        local cron_status="${C_RED}пусто (проверки выключены)${C_RESET}"
        local cron_times; cron_times=$(_skynet_censorcheck_times_inline)
        local cron_count; cron_count=$(_skynet_censorcheck_times | grep -c .)
        if [[ -n "$cron_times" ]]; then
            cron_status="${C_GREEN}${cron_count} в день${C_RESET} (${cron_times})"
        elif [[ -f "$_CENSORCHECK_CRON_FILE" ]]; then
            # Задание, записанное до появления метки времени (или правленное
            # руками): что там за время — не угадать, чинится пересозданием.
            cron_status="${C_YELLOW}задание есть, время не размечено${C_RESET} — задай заново через [e]"
        fi

        local mode_status="${C_GREEN}по географии${C_RESET} (города и операторы)"
        [[ "${TSPU_CHECK_MODE:-geo}" == "common" ]] && mode_status="${C_GREEN}общая${C_RESET} (без разбивки по городам)"

        local servers_status="$(_skynet_tspu_target_count)"
        local excluded_n_status; excluded_n_status=$(_skynet_tspu_excluded_count)
        [[ "$excluded_n_status" -gt 0 ]] && servers_status+=", ${C_YELLOW}исключено ${excluded_n_status}${C_RESET}"

        printf_description "Telegram:          ${tg_status}"
        printf_description "RIPE Atlas ключ:   ${ripe_status}"
        printf_description "Режим проверки:    ${mode_status}"
        printf_description "Серверы в проверке: ${servers_status}"
        printf_description "Расписание:        ${cron_status}"
        printf_description "Пороги флота:      🔴 от ${TSPU_RED_BLOCKED_SHARE:-50}% · замена ${TSPU_REPLACE_CITY_SHARE:-50}%/${TSPU_REPLACE_AVG_THRESHOLD:-55}%"
        printf_description "Пороги инфры:      доступна от ${TSPU_INFRA_OK_THRESHOLD:-60}% зондов · 🔴 от ${TSPU_INFRA_RED_BLOCKED_SHARE:-1}%"
        echo ""

        printf_menu_option "n" "Настроить TG_BOT_TOKEN / TG_CHAT_ID"
        printf_menu_option "k" "Настроить RIPE Atlas API-ключ / SNI"
        local checker_action="Включить"
        [[ "${TSPU_POSTQ_CHECKER:-0}" == 1 ]] && checker_action="Выключить"
        printf_menu_option "x" "${checker_action} VPN-замер из России (status.postq.space)"
        printf_menu_option "g" "Режим проверки, выборка зондов и цена прогона"
        printf_menu_option "s" "Серверы в проверке (включить/исключить)"
        printf_menu_option "e" "Расписание проверок (добавить/убрать время)"
        printf_menu_option "t" "Пороги оценки: флот"
        printf_menu_option "y" "Пороги оценки: инфра"
        printf_menu_option "r" "Запустить проверку и отчёт СЕЙЧАС"
        printf_menu_option "i" "Проверка IP"
        echo ""
        printf_menu_option "b" "Назад"
        echo ""

        local choice; choice=$(safe_read "Выбор: " "") || { _LAST_CTRLC_SIGNALED=0; continue; }
        case "$choice" in
            [nN]) _skynet_censorcheck_configure_telegram ;;
            [kK]) _skynet_censorcheck_configure_ripe ;;
            [xX])
                local checker_enabled=1
                [[ "${TSPU_POSTQ_CHECKER:-0}" == 1 ]] && checker_enabled=0
                if set_config_var TSPU_POSTQ_CHECKER "$checker_enabled"; then
                    TSPU_POSTQ_CHECKER="$checker_enabled"
                else
                    printf_error "Не удалось сохранить настройку."
                    wait_for_enter
                fi
                ;;
            [gG]) _skynet_censorcheck_probe_set_menu ;;
            [sS]) _skynet_censorcheck_servers_menu ;;
            [eE]) _skynet_censorcheck_schedule_menu ;;
            [tT]) _skynet_censorcheck_fleet_thresholds_menu ;;
            [yY]) _skynet_censorcheck_infra_thresholds_menu ;;
            [iI]) _skynet_censorcheck_check_address ;;
            [rR])
                if [[ -z "${TG_BOT_TOKEN:-}" || -z "${TG_CHAT_ID:-}" ]]; then
                    printf_error "Сначала настрой Telegram [n]."
                    sleep 1
                elif [[ -z "${RIPE_API_KEY:-}" ]]; then
                    printf_error "Сначала настрой RIPE Atlas ключ [k]."
                    sleep 1
                else
                    echo ""
                    _skynet_censorcheck_run_locked
                    wait_for_enter
                fi
                ;;
            [bB]) break ;;
            *) printf_error "Неверный выбор."; sleep 1 ;;
        esac
    done
    disable_graceful_ctrlc
}
