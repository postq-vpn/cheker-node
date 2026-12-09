#!/bin/bash
# ============================================================ #
# ==      ИНСТРУМЕНТ «РЕШАЛА» v3.132                        == #
# ============================================================ #
#
# Точка входа. Этот скрипт — прораб. Он только отдаёт команды
# модулям и отрисовывает главное меню.
#
# @menu.manifest
#
# @item( main | d | 🗑️  Удалить Решалу | _reshala_uninstall_wrapper | 90 | 90 | Удаляет все файлы и конфигурацию Решалы. )
#

set -uo pipefail

# Определяем РЕАЛЬНОЕ местоположение скрипта, даже если он запущен через симлинк
SOURCE="${BASH_SOURCE[0]}"
while [ -h "$SOURCE" ]; do
  DIR="$( cd -P "$( dirname "$SOURCE" )" && pwd )"
  SOURCE="$(readlink "$SOURCE")"
  [[ $SOURCE != /* ]] && SOURCE="$DIR/$SOURCE"
done
export SCRIPT_DIR="$( cd -P "$( dirname "$SOURCE" )" && pwd )"

# Гарантируем валидный CWD — после self-update старая директория может быть удалена,
# что приводит к "chdir: error: getcwd: cannot access parent directories"
cd "$SCRIPT_DIR" 2>/dev/null || cd / || true

readonly VERSION="v3.203"

# ============================================================ #
#              ПОДГОТОВКА И ЗАГРУЗКА КОМПОНЕНТОВ               #
# ============================================================ #

# Загружаем конфигурацию
if [ -f "${SCRIPT_DIR}/config/reshala.conf" ]; then
    source "${SCRIPT_DIR}/config/reshala.conf"
else
    echo "[FATAL ERROR] Configuration file config/reshala.conf not found."
    exit 1
fi

# Загружаем общие инструменты
if [ -f "${SCRIPT_DIR}/modules/core/common.sh" ]; then
    source "${SCRIPT_DIR}/modules/core/common.sh"
else
    echo "[FATAL ERROR] Common tools module modules/core/common.sh not found."
    exit 1
fi

# Настройки пользователя перекрывают умолчания из config/reshala.conf (см. common.sh).
if [ -f "$RESHALA_SETTINGS_FILE" ]; then
    source "$RESHALA_SETTINGS_FILE"
fi

# Подключаем секреты (.env), если он уже существует. Хранится в /etc/reshala,
# отдельно от config/reshala.conf, поэтому переживает переустановку/обновление.
if [ -f "$RESHALA_ENV_FILE" ]; then
    source "$RESHALA_ENV_FILE"
fi

# Загружаем систему миграций
if [ -f "${SCRIPT_DIR}/modules/utils/migrations.sh" ]; then
    source "${SCRIPT_DIR}/modules/utils/migrations.sh"
fi

# Загружаем НОВЫЙ генератор меню
debug_log "Загрузка menu_generator.sh..."
source "${SCRIPT_DIR}/modules/core/menu_generator.sh"
source_exit_code=$?
debug_log "Загрузка menu_generator.sh завершена с кодом: $source_exit_code"
if [[ $source_exit_code -ne 0 ]]; then
    echo -e "\n\n[FATAL] КРИТИЧЕСКАЯ ОШИБКА: Не удалось загрузить ядро меню (menu_generator.sh). Скрипт не может продолжаться."
    exit 1
fi
if ! command -v render_menu_items &>/dev/null; then
    echo -e "\n\n[FATAL] КРИТИЧЕСКАЯ ОШИБКА: Функция render_menu_items не определена даже после загрузки. Проблема в файле menu_generator.sh."
    exit 1
fi

# ============================================================ #
#                     ДЕЙСТВИЯ ГЛАВНОГО МЕНЮ                   #
# ============================================================ #

# Это функции-обертки для действий, определенных в манифесте
# этого файла. Они позволяют вызывать логику из других модулей.
_reshala_uninstall_wrapper() {
    run_module core/self_update uninstall_script
}

# ============================================================ #
#                     ГЛАВНАЯ ЛОГИКА                           #
# ============================================================ #

# Универсальный загрузчик и запускатор модулей. Модуль подключается один раз
# за запуск: повторный source на каждый вызов обнулял кэши модулей (дашборд
# заново ходил в ipinfo и читал логи Docker на каждой перерисовке меню).
declare -gA _RESHALA_LOADED_MODULES=()
run_module() {
    local module_name="$1"
    shift
    local module_path="${SCRIPT_DIR}/modules/${module_name}.sh"

    if [[ -z "${_RESHALA_LOADED_MODULES[$module_name]:-}" ]]; then
        if [[ ! -f "$module_path" ]]; then
            log "Критическая ошибка: модуль '${module_name}' не найден."
            printf_error "Модуль '${module_name}' отсутствует. Установка повреждена."
            return 1
        fi
        source "$module_path"
        _RESHALA_LOADED_MODULES[$module_name]=1
    fi

    if command -v "$1" &>/dev/null; then
        "$@"
    else
        log "Ошибка вызова: функция '$1' не найдена в модуле '${module_name}'."
        printf_error "Ошибка: функция '$1' не найдена в модуле '${module_name}'."
    fi
}

# Главное меню
show_main_menu() {
    # Перехватываем Ctrl+C только в главном меню, чтобы вывести сообщение
    trap 'printf "\n%b\n" "Для выхода из Решалы нажмите [q]." >&2' SIGINT

    while true; do
        run_module ui/dashboard show
        run_module core/self_update load_update_state

        # Проверка миграций - раз за кадр, а не дважды (каждая - ufw status).
        local pending_mig=0
        if command -v get_pending_migrations_count &>/dev/null; then
            pending_mig=$(get_pending_migrations_count)
        fi

        if [[ ${UPDATE_AVAILABLE:-0} -eq 1 ]]; then
            printf_critical_warning "ДОСТУПНО ОБНОВЛЕНИЕ! ${VERSION} -> ${LATEST_VERSION}"
        fi

        if [[ $pending_mig -gt 0 ]]; then
            printf_critical_warning "🔥 ЕСТЬ КРИТИЧЕСКИЕ ОБНОВЛЕНИЯ БЕЗОПАСНОСТИ ($pending_mig)!"
        fi
        
        printf "\n%s\n\n" "Выберите действие:"
        
        # 1. Рендерим все пункты меню из 'main'
        render_menu_items "main"

        echo ""

        # 3. Обрабатываем специальные, контекстно-зависимые пункты
        if [[ ${UPDATE_AVAILABLE:-0} -eq 1 ]]; then
            printf_menu_option "u" "‼️ ОБНОВИТЬ РЕШАЛУ ‼️" "${C_BOLD}${C_YELLOW}"
        fi

        if [[ $pending_mig -gt 0 ]]; then
            printf_menu_option "m" "🚀 ПРИМЕНИТЬ КРИТИЧЕСКИЕ ПАТЧИ 🚀" "${C_BOLD}${C_RED}"
        fi
        
        if [ "${SKYNET_MODE:-0}" -eq 1 ]; then
            printf_menu_option "q" "🔙 ВЕРНУТЬСЯ В ЦУП" "${C_CYAN}"
        else
            printf_menu_option "q" "🚪 Выйти из Решалы" "${C_CYAN}"
        fi

        print_separator "-" 60

        local choice
        choice=$(safe_read "Ваш выбор") || {
            _LAST_CTRLC_SIGNALED=0;
            printf "\r\033[K%b" "${C_RED}🛑 Для выхода из главного меню нажмите [q].${C_RESET}\n";
            continue;
        }
        
        # --- ОБРАБОТЧИК НАЖАТИЙ ---
        local action
        # Сначала ищем действие в основных пунктах
        action=$(get_menu_action "main" "$choice")
        
        if [[ -n "$action" ]]; then
            # Спец-обработка для Skynet (запрет вложенности)
            if [[ "$choice" == "0" && "${SKYNET_MODE:-0}" -eq 1 ]]; then
                printf_error "Вы уже находитесь в режиме агента."
            else
                # Выполняем команду, собранную генератором.
                # $action - это всегда "run_module <путь> <функция>" или "<функция>",
                # собранные из манифестов самого репо, поэтому прямой вызов без eval
                # работает идентично, но не тянет за собой риск интерпретации
                # спецсимволов, если формат action когда-нибудь изменится.
                $action
            fi
        else
            # Если действие не найдено в манифестах, проверяем специальные случаи
            case "$choice" in
                m|M)
                    if command -v show_critical_updates_wizard &>/dev/null; then
                        show_critical_updates_wizard
                    fi
                    ;;
                u|U)
                    if [[ ${UPDATE_AVAILABLE:-0} -eq 1 ]]; then
                        if [[ -n "${LATEST_COMMIT_MESSAGE:-}" ]]; then
                            clear
                            local CW=54   # ширина текста в символах (НЕ байтах)
                            local BW=58   # внутренняя ширина рамки (CW + 4 для отступов)
                            local _leq; _leq=$(printf '═%.0s' $(seq 1 $BW))
                            local _ldsh; _ldsh=$(printf '─%.0s' $(seq 1 $BW))

                            # Печатает строку внутри рамки с правильным правым бордером
                            _bbox() {
                                local color="${1}" text="${2:-}"
                                # Обрезаем до CW символов если длиннее
                                if [[ ${#text} -gt $CW ]]; then text="${text:0:$CW}"; fi
                                local rpad=$(( BW - ${#text} - 2 ))
                                printf "  ${C_CYAN}║${C_RESET}  ${color}%s${C_RESET}%${rpad}s${C_CYAN}║${C_RESET}\n" "$text" ""
                            }

                            # UTF-8 перенос слов — bash ${#var} считает символы, не байты
                            _bwrap() {
                                local color="${1}" indent="${2}" text="${3}"
                                local -a words; read -ra words <<< "$text"
                                local line="$indent"
                                for word in "${words[@]}"; do
                                    local cand="${line}${line:+ }${word}"
                                    if [[ ${#cand} -le $CW ]]; then
                                        line="$cand"
                                    else
                                        _bbox "$color" "$line"
                                        line="${indent}${word}"
                                    fi
                                done
                                [[ -n "$line" ]] && _bbox "$color" "$line"
                            }

                            echo ""
                            echo -e "  ${C_CYAN}╔${_leq}╗${C_RESET}"
                            _bbox "${C_YELLOW}${C_BOLD}" "⚡  ЧТО НОВОГО В ОБНОВЛЕНИИ ${LATEST_VERSION}"
                            echo -e "  ${C_CYAN}╠${_ldsh}╣${C_RESET}"
                            _bbox "" ""

                            local _skip_first=1
                            while IFS= read -r raw_line; do
                                # Первая строка (subject коммита) — показываем как подзаголовок
                                if [[ $_skip_first -eq 1 ]]; then
                                    _skip_first=0
                                    _bwrap "${C_WHITE}${C_BOLD}" "" "$raw_line"
                                    continue
                                fi

                                # Пустая строка
                                if [[ -z "${raw_line// /}" ]]; then
                                    _bbox "" ""
                                    continue
                                fi

                                # Строки-разделители (━━━ ═══ ───) → рамочный делитель
                                local _stripped; _stripped=$(echo "$raw_line" | tr -d '━─═ \t')
                                if [[ -z "$_stripped" ]]; then
                                    echo -e "  ${C_CYAN}╠${_ldsh}╣${C_RESET}"
                                    continue
                                fi

                                # Заголовок секции с эмодзи
                                if [[ "$raw_line" =~ ^[[:space:]]*(🚀|🔧|🐛|✨|🛠|💡|⚡|🔒|🧹|📦|🗑️|♻️|🌐|💾|🎯|🆕|⚙️|🔥|✅|📋|🏎️|🛡️|🔍|🗑|🌐|⚠️) ]]; then
                                    _bwrap "${C_CYAN}${C_BOLD}" "" "${raw_line#"${raw_line%%[! ]*}"}"
                                    continue
                                fi

                                # Строки с отступом (sub-items, имена файлов)
                                if [[ "$raw_line" =~ ^[[:space:]]+ ]]; then
                                    _bwrap "${C_GRAY}" "  " "${raw_line#"${raw_line%%[! ]*}"}"
                                    continue
                                fi

                                # Обычный текст — перенос слов с учётом Unicode
                                _bwrap "${C_WHITE}" "" "$raw_line"

                            done <<< "$LATEST_COMMIT_MESSAGE"

                            _bbox "" ""
                            echo -e "  ${C_CYAN}╚${_leq}╝${C_RESET}"
                            echo ""
                            echo -e "  👇 Нажмите ${C_BOLD}[Enter]${C_RESET}, чтобы подтвердить и начать обновление."
                            read -r _
                        fi

                        run_module core/self_update run_update
                    else
                        printf_error "Нет такого пункта."
                    fi
                    ;;
                q|Q)
                    if [ "${SKYNET_MODE:-0}" -eq 1 ]; then
                        exit 0
                    else
                        echo "Работа завершена. 🥃"
                        exit 0
                    fi
                    ;;
                *)
                    printf_error "Нет такого пункта."
                    ;;
            esac
        fi
    done
}

# ============================================================ #
#                       ТОЧКА ВХОДА                            #
# ============================================================ #
main() {
    init_logger

    if [[ $EUID -ne 0 ]]; then
        printf_error "Этот скрипт должен быть запущен от имени root или через sudo."
        exit 1
    fi

    if [[ "${1:-}" == "install" ]]; then
        source "${SCRIPT_DIR}/modules/core/self_update.sh" && install_script || exit 1
        ensure_package "sudo"
        exit 0
    fi

    if [[ "${1:-}" == "ai-monitor" ]]; then
        run_module skynet/ai_monitor _skynet_ai_main "${2:-run}"
        exit $?
    fi

    # Headless-запуск из cron: проверка "Блокировка ТСПУ" по всему флоту
    # с отчётом в Telegram, без выхода в интерактивное меню.
    if [[ "${1:-}" == "censorcheck-report" ]]; then
        # --api: запуск из панели (reshala api tspu run) - Telegram необязателен.
        local cc_mode="--cron"
        [[ "${2:-}" == "--api" ]] && cc_mode="--api"
        run_module skynet/censorcheck_report _skynet_censorcheck_run_locked "$cc_mode"
        exit $?
    fi

    # JSON-интерфейс к флоту и проверке ТСПУ для графической панели
    # (modules/skynet/api.sh). api-ssh - вход для ключа панели, ограниченного
    # в authorized_keys: команду берёт из SSH_ORIGINAL_COMMAND.
    if [[ "${1:-}" == "api" ]]; then
        shift
        run_module skynet/api _api_main "$@"
        exit $?
    fi
    if [[ "${1:-}" == "api-ssh" ]]; then
        run_module skynet/api _api_ssh_entry
        exit $?
    fi

    # Фоновый замер вместимости флота. Отдельный процесс без меню — его
    # запускает сама Решала при старте (_skynet_capacity_auto_maybe_start).
    if [[ "${1:-}" == "fleet-capacity" ]]; then
        run_module skynet/capacity _skynet_capacity_auto_run
        exit $?
    fi

    # При первом обновлении замену файлов выполняет ещё прежний установщик.
    if [[ "$SCRIPT_DIR" == /opt/reshala ]] && { [[ ! -e /etc/cron.d/reshala-ai ]] ||
        grep -Fxq '17 6 * * * root /bin/bash /opt/reshala/reshala.sh ai-monitor run' /etc/cron.d/reshala-ai; }; then
        run_module skynet/ai_monitor _skynet_ai_main enable || log "IPRegion: не удалось включить расписание"
    fi

    log "Запуск фреймворка Решала ${VERSION}"
    # Проверка обновлений идёт в фоне: меню не ждёт GitHub. Результат
    # подхватывает load_update_state на следующей перерисовке.
    run_module core/self_update start_update_check

    # Если Решалу обновили или сервер перезагрузили — перемеряем флот. Замер
    # уходит в фон, меню открывается сразу, результат сам появится на дашборде.
    run_module skynet/capacity _skynet_capacity_auto_maybe_start

    show_main_menu
}

main "$@"
