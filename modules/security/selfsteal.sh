#!/bin/bash
# @menu.manifest
# @item( security | 9 | 🔐 Selfsteal (Caddy) | show_selfsteal_menu | 90 | 10 | Локальный TLS-сервер для Reality. )
[[ "${BASH_SOURCE[0]}" == "${0}" ]] && exit 1

_reshala_ss_run() (
    umask 077
    local dir="${SCRIPT_DIR}/tools/selfsteal" tmp
    command -v python3 >/dev/null && command -v flock >/dev/null || {
        printf_error "Требуются python3 и flock."; return 1;
    }
    mkdir -p /run/lock || return 1
    exec 9>/run/lock/reshala-selfsteal.lock || return 1
    flock -n 9 || { printf_error "Selfsteal: другая операция выполняется."; return 1; }
    case "${1:-}" in
        install)
            if [[ -e /opt/caddy || -e /opt/nginx-selfsteal ]] ||
                docker container inspect caddy-selfsteal >/dev/null 2>&1 ||
                docker container inspect nginx-selfsteal >/dev/null 2>&1; then
                printf_error "Найдена существующая установка. Переустановка запрещена."
                return 1
            fi
            docker info >/dev/null 2>&1 && docker compose version >/dev/null 2>&1 || {
                printf_error "Сначала установите и запустите Docker Compose."; return 1;
            }
            ;;
        status|restart|logs|reissue-cert|edit|uninstall)
            if [[ ! -f /opt/caddy/docker-compose.yml || ! -f /opt/caddy/.env ||
                  ! -f /opt/caddy/Caddyfile ]] ||
                ! grep -q 'caddy-selfsteal' /opt/caddy/docker-compose.yml ||
                ! grep -q '^SELF_STEAL_DOMAIN=' /opt/caddy/.env; then
                printf_error "Установка Caddy Selfsteal не обнаружена."; return 1
            fi
            ;;
        *) return 1 ;;
    esac
    tmp=$(mktemp /tmp/reshala-selfsteal.XXXXXXXX) || return 1
    trap 'rm -f -- "$tmp"' EXIT
    python3 "$dir/adapt.py" "$dir" > "$tmp" && bash -n "$tmp" || return 1
    bash "$tmp" --caddy "$@"
)

_reshala_ss_reality() {
    local domain port
    [[ -f /opt/caddy/.env ]] || { printf_error "Selfsteal не установлен."; return 1; }
    domain=$(sed -n 's/^SELF_STEAL_DOMAIN=//p' /opt/caddy/.env | head -1)
    port=$(sed -n 's/^SELF_STEAL_PORT=//p' /opt/caddy/.env | head -1)
    [[ "$domain" =~ ^[A-Za-z0-9.-]+$ && "$port" =~ ^[0-9]{1,5}$ ]] || {
        printf_error "Некорректные настройки."; return 1;
    }
    printf '"target": "127.0.0.1:%s",\n"xver": 1,\n"serverNames": ["%s"]\n' "$port" "$domain"
    echo "Сохраните privateKey и shortIds. Измените SNI в Remnawave вручную."
}

show_selfsteal_menu() {
    local choice
    while true; do
        clear
        menu_header "🔐 Selfsteal (Caddy)"
        printf_description "Reality TLS: локальный порт 1443 по умолчанию. Без HTML. Обновление через Решалу."
        printf_menu_option "1" "Установка"
        printf_menu_option "2" "Статус и сертификат"
        printf_menu_option "3" "Перевыпуск сертификата"
        printf_menu_option "4" "Перезапуск"
        printf_menu_option "5" "Параметры Reality"
        printf_menu_option "6" "Логи"
        printf_menu_option "7" "Редактировать Caddyfile"
        printf_menu_option "8" "Удаление"
        printf_menu_option "b" "Назад"
        choice=$(safe_read "Выберите действие" "") || break
        case "$choice" in
            1) _reshala_ss_run install ;;
            2) _reshala_ss_run status ;;
            3) ask_yes_no "Перевыпустить сертификат?" && _reshala_ss_run reissue-cert ;;
            4) ask_yes_no "Перезапустить Caddy?" && _reshala_ss_run restart ;;
            5) _reshala_ss_reality ;;
            6) _reshala_ss_run logs ;;
            7) _reshala_ss_run edit ;;
            8) ask_yes_no "Удалить Caddy Selfsteal? Reality target перестанет работать." && _reshala_ss_run uninstall ;;
            b|B) break ;;
            *) printf_error "Нет такого пункта." ;;
        esac
        wait_for_enter
    done
    return 2
}
