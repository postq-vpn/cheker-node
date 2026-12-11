#!/bin/bash
# ============================================================ #
# ==             SKYNET: УПРАВЛЕНИЕ SSH-КЛЮЧАМИ             == #
# ============================================================ #
#
# Модуль отвечает за генерацию, хранение и распространение
# SSH-ключей для доступа к удаленным серверам.
#
[[ "${BASH_SOURCE[0]}" == "${0}" ]] && exit 1 # Защита от прямого запуска

# Подключаем модуль для работы с базой данных
source "${SCRIPT_DIR}/modules/skynet/db.sh"


# Проверяет/создаёт главный мастер-ключ
# ВАЖНО: ВСЁ, что идёт в stdout, должно быть ТОЛЬКО путём до ключа,
# чтобы можно было безопасно писать $( _ensure_master_key ).
_ensure_master_key() {
    local key_path="${HOME}/.ssh/${SKYNET_MASTER_KEY_NAME}"
    if [[ ! -f "$key_path" ]]; then
        printf_info "🔑 Генерирую МАСТЕР-КЛЮЧ (${SKYNET_MASTER_KEY_NAME})..." >&2
        ssh-keygen -t ed25519 -f "$key_path" -N "" -q
    fi
    echo "$key_path"
}

# Генерирует уникальный ключ для конкретного сервера
# Аналогично: stdout = только путь до ключа.
_generate_unique_key() {
    local name="$1"
    local ip="$2" # New argument
    local safe_name_part; safe_name_part=$(echo "$name" | tr -cd '[:alnum:]_-')
    local safe_ip_part; safe_ip_part=$(echo "$ip" | tr '.' '_') # Replace dots with underscores for filename safety

    local key_filename="${SKYNET_UNIQUE_KEY_PREFIX}${safe_name_part}_${safe_ip_part}"
    local key_path="${HOME}/.ssh/${key_filename}"

    if [ ! -f "$key_path" ]; then
        printf_info "🔑 Генерирую УНИКАЛЬНЫЙ ключ для '${name}' (${ip})..." >&2
        ssh-keygen -t ed25519 -f "$key_path" -N "" -q
    fi
    echo "$key_path"
}

# Лечит ошибку "Host key verification failed", если сервер был переустановлен
_skynet_heal_host_key() {
    local ip="$1"
    local port="$2"
    # ВАЖНО: явно указываем -f. Без него ssh-keygen резолвит домашнюю
    # директорию через getpwuid(), а не через $HOME, и может обратиться
    # к другому known_hosts, чем тот, с которым работает остальной код.
    local khf="${HOME}/.ssh/known_hosts"
    # Подавляем вывод, т.к. ошибка, если ключа нет, - это нормально
    ssh-keygen -R "$ip" -f "$khf" >/dev/null 2>&1
    ssh-keygen -R "[$ip]:$port" -f "$khf" >/dev/null 2>&1
}

# Показывает fingerprint удалённого хоста и явно спрашивает подтверждение
# перед тем, как запомнить его (TOFU - trust on first use). Если ключ уже
# известен и совпадает - молча возвращает успех без вопросов. Если ключ
# ИЗМЕНИЛСЯ - показывает явное предупреждение (возможен MITM ИЛИ
# переустановка сервера) и требует осознанного подтверждения.
# Возвращает 0, если можно продолжать подключение, 1 - если пользователь
# отказался (или отменил из-за недоступности хоста).
_skynet_confirm_and_pin_host_key() {
    local ip="$1" port="$2"
    local khf="${HOME}/.ssh/known_hosts"
    mkdir -p "${HOME}/.ssh"
    touch "$khf"

    local scanned
    scanned=$(ssh-keyscan -p "$port" -T 5 "$ip" 2>/dev/null | grep -v '^#')
    if [[ -z "$scanned" ]]; then
        printf_warning "Не удалось получить ключ хоста ${ip}:${port} (сервер недоступен или порт закрыт)." >&2
        if ask_yes_no "Продолжить БЕЗ проверки fingerprint? (небезопасно, риск MITM)" "n"; then
            return 0
        fi
        return 1
    fi

    # Сравниваем с тем, что уже есть в known_hosts (по алгоритму+блобу ключа,
    # а не просто по факту наличия записи), чтобы отличить "уже знаком и
    # ключ тот же" от "ключ реально сменился".
    local known_lines=""
    known_lines+=$'\n'"$(ssh-keygen -F "[$ip]:$port" -f "$khf" 2>/dev/null | grep -v '^#')"
    if [[ "$port" == "22" ]]; then
        known_lines+=$'\n'"$(ssh-keygen -F "$ip" -f "$khf" 2>/dev/null | grep -v '^#')"
    fi

    local status="NEW"
    if [[ -n "${known_lines//$'\n'/}" ]]; then
        status="MATCH"
        local mismatch=0
        while IFS= read -r new_line; do
            [[ -z "$new_line" ]] && continue
            local new_algo new_blob
            new_algo=$(awk '{print $2}' <<< "$new_line")
            new_blob=$(awk '{print $3}' <<< "$new_line")
            while IFS= read -r old_line; do
                [[ -z "$old_line" ]] && continue
                local old_algo old_blob
                old_algo=$(awk '{print $2}' <<< "$old_line")
                old_blob=$(awk '{print $3}' <<< "$old_line")
                if [[ "$old_algo" == "$new_algo" && "$old_blob" != "$new_blob" ]]; then
                    mismatch=1
                fi
            done <<< "$known_lines"
        done <<< "$scanned"
        [[ "$mismatch" -eq 1 ]] && status="MISMATCH"
    fi

    if [[ "$status" == "MATCH" ]]; then
        return 0
    fi

    echo "" >&2
    if [[ "$status" == "MISMATCH" ]]; then
        printf_error "☢️  ВНИМАНИЕ: FINGERPRINT ХОСТА ${ip}:${port} ИЗМЕНИЛСЯ!" >&2
        printf_warning "Это нормально, если сервер недавно переустановили." >&2
        printf_warning "Но точно так же выглядит атака 'человек посередине' (MITM)." >&2
    else
        printf_info "🔑 Первое подключение к ${ip}:${port}. Fingerprint ключа хоста:" >&2
    fi
    echo "" >&2

    while IFS= read -r line; do
        [[ -z "$line" ]] && continue
        local fp; fp=$(ssh-keygen -lf /dev/stdin <<< "$line" 2>/dev/null)
        [[ -n "$fp" ]] && printf "   %s\n" "$fp" >&2
    done <<< "$scanned"

    echo "" >&2
    printf_description "Сверь его с тем, что покажет сама машина:" >&2
    printf_description "  ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub" >&2
    echo "" >&2

    local prompt="Доверяешь этому ключу и хочешь его запомнить? (y/n): "
    [[ "$status" == "MISMATCH" ]] && prompt="Я ПОНИМАЮ РИСК и всё равно хочу принять НОВЫЙ ключ? (y/n): "

    if ask_yes_no "$prompt" "n"; then
        if [[ "$status" == "MISMATCH" ]]; then
            _skynet_heal_host_key "$ip" "$port"
        fi
        printf '%s\n' "$scanned" >> "$khf"
        printf_ok "Ключ хоста ${ip}:${port} сохранён." >&2
        return 0
    fi

    printf_warning "Отменено пользователем." >&2
    return 1
}

# Закидывает ключ на удалённый сервер.
# ВАЖНО: ключ хоста здесь заранее НЕ лечится - к этому моменту он уже
# должен быть проверен и явно подтверждён через _skynet_confirm_and_pin_host_key.
_deploy_key_to_host() {
    local ip="$1" port="$2" user="$3" key_path="$4"
    if [[ "$key_path" == *.pub || ! -s "$key_path" || ! -s "${key_path}.pub" ]]; then
        err "Некорректная пара SSH-ключей: требуется приватный ключ и его .pub."
        return 1
    fi

    printf "   👉 %s@%s:%s... " "$user" "$ip" "$port"
    # Сначала пробуем тихо войти по ключу, вдруг доступ уже есть
    if ssh -q -F /dev/null -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=3 -o StrictHostKeyChecking=accept-new -i "$key_path" -p "$port" "${user}@${ip}" exit; then
        ok "Доступ подтверждён."
        return 0
    fi

    printf "\n"; warn "🔓 Вводи пароль (один раз), чтобы закинуть ключ..."
    # ВАЖНО: без IdentitiesOnly=yes — он блокирует аутентификацию паролем,
    # а ssh-copy-id должен войти паролем, чтобы скопировать ключ
    if ssh-copy-id -f -o StrictHostKeyChecking=accept-new -i "${key_path}.pub" -p "$port" "${user}@${ip}"; then
        if ssh -q -F /dev/null -o IdentitiesOnly=yes -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=accept-new -i "$key_path" -p "$port" "${user}@${ip}" exit; then
            ok "Ключ установлен, доступ подтверждён."
            return 0
        fi
        err "Ключ скопирован, но вход по нему не подтверждён. Сервер не добавлен."
        return 1
    else
        err "Не удалось закинуть ключ."
        printf_description "Возможные причины:"
        printf_description "1. Неверный пароль или SSH недоступен."
        printf_description "2. На сервере запрещен вход по паролю (PasswordAuthentication no)."
        printf_description "3. Сработал Fail2Ban (смени IP или подожди)."
        return 1
    fi
}

# Returns a comma-separated list of server names using the provided key_path
_get_servers_using_key() {
    local target_key_path="$1"
    local server_names=""
    local server_line
    if [ -f "$FLEET_DATABASE_FILE" ]; then
        while IFS='|' read -r name user ip port key_path sudo_pass category _; do
            if [[ "$key_path" == "$target_key_path" ]]; then
                if [[ -z "$server_names" ]]; then
                    server_names="$name"
                else
                    server_names="$server_names, $name"
                fi
            fi
        done < "$FLEET_DATABASE_FILE"
    fi
    echo "$server_names"
}




# Returns "server_name|server_ip" for a given key_path, or empty if not found.
_get_server_info_by_key_path() {
    local target_key_path="$1"
    local server_info=""
    if [ -f "$FLEET_DATABASE_FILE" ]; then
        while IFS='|' read -r name user ip port key_path sudo_pass category _; do
            if [[ "$key_path" == "$target_key_path" ]]; then
                server_info="${name}|${ip}"
                break
            fi
        done < "$FLEET_DATABASE_FILE"
    fi
    echo "$server_info"
}



# Presents a list of all managed SSH keys and allows user to select one.
# Returns the full path to the selected private key.
_select_existing_ssh_key() {
    local available_keys=()
    local key_map_choice_to_path=()
    local i=1

    # Redirect all menu output to stderr
    clear >&2
    menu_header "🔑 ВЫБОР СУЩЕСТВУЮЩЕГО SSH КЛЮЧА" >&2
    echo "" >&2
    printf_description "Выберите один из доступных ключей или [b] для отмены." >&2
    echo "" >&2
    print_separator "-" 50 >&2

    # 1. Мастер-ключ
    local master_path="${HOME}/.ssh/${SKYNET_MASTER_KEY_NAME}"
    if [ -f "$master_path" ]; then
        printf "   [%d] %bMASTER KEY%b (Основной)\n" "$i" "${C_GREEN}" "${C_RESET}" >&2
        key_map_choice_to_path[$i]="$master_path"
        ((i++))
    fi

    # 2. Уникальные и Импортированные ключи
    for k in "${HOME}/.ssh/${SKYNET_UNIQUE_KEY_PREFIX}"* "${HOME}/.ssh/reshala_imported_"*; do
        if [[ -f "$k" ]] && [[ "$k" != *.pub ]]; then
            local k_name_full=$(basename "$k")
            local display_label="$k_name_full"

            if [[ "$k_name_full" == "${SKYNET_UNIQUE_KEY_PREFIX}"* ]]; then
                local server_info=$(_get_server_info_by_key_path "$k")
                if [[ -n "$server_info" ]]; then
                    IFS='|' read -r s_name s_ip <<< "$server_info"
                    display_label="UNIQUE KEY (Для сервера: ${s_name} IP: ${s_ip})"
                else
                    display_label="UNIQUE KEY (не назначен серверу)"
                fi
            elif [[ "$k_name_full" == "reshala_imported_"* ]]; then
                display_label="Импортированный ключ (${k_name_full#reshala_imported_})"
            fi
            
            printf "   [%d] %b%s%b\n" "$i" "${C_YELLOW}" "$display_label" "${C_RESET}" >&2
            key_map_choice_to_path[$i]="$k"
            ((i++))
        fi
    done
    
    if [ "$i" -eq 1 ]; then
        printf_warning "Нет доступных ключей для выбора." >&2
        sleep 1
        return 1 # Indicate no key was selected
    fi

    print_separator "-" 50 >&2
    printf_menu_option "b" "Назад" >&2
    echo "" >&2

    local choice_num
    choice_num=$(safe_read "Выберите номер ключа: ") || return 1

    if [[ "$choice_num" == "b" || "$choice_num" == "B" ]]; then
        return 1 # User chose to go back
    fi

    if [[ "$choice_num" =~ ^[0-9]+$ ]] && [ -n "${key_map_choice_to_path[$choice_num]:-}" ]; then
        echo "${key_map_choice_to_path[$choice_num]}" # Return the selected key path to STDOUT
        return 0
    else
        printf_error "Неверный выбор." >&2
        sleep 1
        return 1
    fi
}

# Deletes SSH key files and updates fleet database entries
_delete_ssh_key() {
    local key_path="$1"
    local key_description="$2"
    
    printf_warning "Будет удалён ключ: %s (%s)" "$key_description" "$key_path"
    if ask_yes_no "Подтвердите удаление ключа (y/n): " "n"; then
        if [ -f "$key_path" ]; then
            rm -f "$key_path" # Delete private key
            printf_ok "Приватный ключ удален: %s" "$key_path"
        fi
        if [ -f "${key_path}.pub" ]; then
            rm -f "${key_path}.pub" # Delete public key
            printf_ok "Публичный ключ удален: %s" "${key_path}.pub"
        fi

        # Update fleet database entries
        # _remove_key_path_from_fleet_db needs to be implemented in db.sh
        _remove_key_path_from_fleet_db "$key_path"

        printf_ok "Ключ '%s' удален и записи в базе флота обновлены." "$key_description"
    else
        printf_info "Удаление ключа отменено."
    fi
    sleep 1
}

# Imports an existing SSH key pair into Reshala's management using nano
_import_ssh_key() {
    # Выходной путь передаётся вызывающей функции через переменную Bash,
    # без перехвата вывода интерактивного редактора.
    local -n imported_result="$1"
    imported_result=""
    clear
    menu_header "📥 ИМПОРТ СВОЕГО SSH КЛЮЧА"
    printf_description "Вставьте ПРИВАТНЫЙ ключ. Публичная часть будет создана автоматически."

    local key_name target_private_path target_public_path tmp_dir
    key_name=$(ask_non_empty "Придумай имя для ключа (латиница, цифры)") || return 1
    key_name=$(printf '%s' "$key_name" | tr -cd '[:alnum:]_-')
    if [[ -z "$key_name" ]]; then
        printf_error "Некорректное имя ключа."
        return 1
    fi
    target_private_path="${HOME}/.ssh/reshala_imported_${key_name}"
    target_public_path="${target_private_path}.pub"
    if [[ -e "$target_private_path" || -e "$target_public_path" ]]; then
        if ! ask_yes_no "Ключ уже существует. Перезаписать? (y/n): " "n"; then
            printf_info "Импорт отменен."
            return 1
        fi
    fi

    mkdir -p "${HOME}/.ssh" || return 1
    tmp_dir=$(mktemp -d "${HOME}/.ssh/.reshala-import.XXXXXXXX") || return 1
    touch "$tmp_dir/private" && chmod 600 "$tmp_dir/private" || {
        rm -rf -- "$tmp_dir"; return 1;
    }
    printf_info "Откроется nano. Вставьте ключ целиком, включая BEGIN/END."
    printf_description "Ctrl+O, Enter — сохранить; Ctrl+X — выйти."
    if ! wait_for_enter "Нажмите Enter, чтобы открыть редактор..." ||
       ! nano "$tmp_dir/private" ||
       [[ ! -s "$tmp_dir/private" ]] ||
       ! ssh-keygen -y -P '' -f "$tmp_dir/private" > "$tmp_dir/public" 2>/dev/null ||
       [[ ! -s "$tmp_dir/public" ]]; then
        rm -rf -- "$tmp_dir"
        printf_error "Импорт отменен: требуется действительный приватный ключ без парольной фразы."
        return 1
    fi
    if ! chmod 644 "$tmp_dir/public" ||
       ! mv -fT -- "$tmp_dir/private" "$target_private_path" ||
       ! mv -fT -- "$tmp_dir/public" "$target_public_path"; then
        rm -rf -- "$tmp_dir"
        printf_error "Не удалось сохранить пару SSH-ключей."
        return 1
    fi
    rm -rf -- "$tmp_dir"
    imported_result="$target_private_path"
    printf_ok "Ключ успешно импортирован!"
    printf_info "Путь: ${target_private_path}"
}


# Меню для просмотра и управления ключами
_show_keys_menu() {
    enable_graceful_ctrlc
    while true; do
        clear
        menu_header "🔑 УПРАВЛЕНИЕ SSH КЛЮЧАМИ"
        echo ""
        printf_description "Здесь можно посмотреть, импортировать или удалить SSH-ключи."
        printf_description "Осторожно: удаление ключа, используемого сервером, заблокирует доступ."
        echo ""

        local keys=()
        local formatted_key_lines=()
        local i=1

        # 1. Мастер-ключ
        local master_path="${HOME}/.ssh/${SKYNET_MASTER_KEY_NAME}"
        if [ -f "$master_path" ]; then
            keys[$i]="${master_path}|MASTER KEY (Основной)"
            local users_of_master_key=$(_get_servers_using_key "$master_path")
            local line_content="   [${i}] ${C_GREEN}MASTER KEY${C_RESET} (Используется на: ${users_of_master_key:-'0'} серверах)"
            formatted_key_lines+=("$line_content")
            ((i++))
        fi

        # 2. Уникальные и Импортированные ключи
        for k in "${HOME}/.ssh/${SKYNET_UNIQUE_KEY_PREFIX}"* "${HOME}/.ssh/reshala_imported_"*; do
            if [[ -f "$k" ]] && [[ "$k" != *.pub ]]; then
                local k_name_full=$(basename "$k")
                local display_label="$k_name_full"
                local key_type_color="${C_YELLOW}"
                local key_type_label="UNIQUE KEY"
                
                if [[ "$k_name_full" == "reshala_imported_"* ]]; then
                    key_type_color="${C_CYAN}"
                    key_type_label="IMPORTED KEY"
                    display_label="(${k_name_full#reshala_imported_})"
                fi

                local server_info=$(_get_server_info_by_key_path "$k")
                local server_text=""
                if [[ -n "$server_info" ]]; then
                    IFS='|' read -r s_name s_ip <<< "$server_info"
                    server_text="(Сервер: ${s_name} | IP: ${s_ip})"
                fi

                keys[$i]="$k|$k_name_full"
                local line_content="   [${i}] ${key_type_color}${key_type_label}${C_RESET} ${display_label} ${server_text}"
                formatted_key_lines+=("$line_content")
                ((i++))
            fi
        done
        
        local max_width=60
        # Determine max width for the separator
        for line in "${formatted_key_lines[@]}"; do
            local visible_len=$(_get_visible_length "$line")
            if (( visible_len > max_width )); then
                max_width=$visible_len
            fi
        done

        print_separator "-" $((max_width + 4))
        if [ ${#formatted_key_lines[@]} -gt 0 ]; then
            # Print the collected key lines
            for line in "${formatted_key_lines[@]}"; do
                echo -e "$line"
            done
        else
            printf_info "Не найдено ключей, управляемых Reshala."
            printf_info "Сгенерируй Мастер-ключ или импортируй свой."
        fi
        print_separator "-" $((max_width + 4))

        printf_menu_option "g" "Создать/Проверить Мастер-ключ"
        printf_description "     - Гарантирует наличие основного ключа для новых серверов."
        printf_menu_option "i" "Импортировать свой ключ"
        printf_description "     - Добавляет ваш существующий ключ в управление Reshala."
        printf_menu_option "d" "Удалить ключ по номеру"
        printf_description "     - Стирает выбранный ключ с диска и из базы."
        printf_menu_option "b" "Назад"
        echo ""

        local choice
        choice=$(safe_read "Выбор (или номер ключа для просмотра)" "") || { _LAST_CTRLC_SIGNALED=0; continue; }

        case "$choice" in
            [bB]) break ;;
            [gG]) 
                _ensure_master_key >/dev/null # Ensure it exists, ignore output
                printf_ok "Мастер-ключ проверен/создан."
                sleep 1
                ;;
            [iI]) local imported_key=""; _import_ssh_key imported_key ;;
            [dD])
                local del_num
                del_num=$(safe_read "Номер ключа для УДАЛЕНИЯ: ")
                if [[ "$del_num" =~ ^[0-9]+$ ]] && [ -n "${keys[$del_num]:-}" ]; then
                    IFS='|' read -r k_path k_desc <<< "${keys[$del_num]}"
                    _delete_ssh_key "$k_path" "$k_desc"
                else
                    printf_error "Неверный номер."
                    sleep 1
                fi
                ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && [ -n "${keys[$choice]:-}" ]; then
                    IFS='|' read -r k_path k_desc <<< "${keys[$choice]}"
                    
                    clear
                    menu_header "🔍 ПРОСМОТР КЛЮЧА: ${k_desc}"
                    
                    local users=$(_get_servers_using_key "$k_path")
                    if [[ -n "$users" ]]; then
                        printf_info "Используется на серверах: ${users}"
                    else
                        printf_warning "Этот ключ сейчас не используется ни одним сервером."
                    fi
                    echo ""

                    printf_info "Что показать?"
                    printf_menu_option "1" "Публичный ключ (для authorized_keys)"
                    printf_menu_option "2" "Приватный ключ (СЕКРЕТ!)"
                    printf_menu_option "b" "Назад"
                    echo ""
                    local type_choice; type_choice=$(safe_read "Выбор: " "")

                    case "$type_choice" in
                        1)
                            echo ""
                            info "Содержимое публичного ключа (.pub):"
                            printf "${C_GREEN}%s${C_RESET}\n" "$(cat "${k_path}.pub" 2>/dev/null)"
                            wait_for_enter
                            ;;
                        2)
                            echo ""
                            err "☢️  ВНИМАНИЕ! ЭТО СЕКРЕТНЫЙ КЛЮЧ! ☢️"
                            warn "Никому не показывай. Скопируй и сразу очисти экран."
                            wait_for_enter
                            cat "$k_path"
                            echo ""
                            print_separator "-" 50
                            wait_for_enter
                            ;;
                        *) continue ;;
                    esac
                else
                    printf_error "Неверный выбор."
                    sleep 1
                fi
                ;;
        esac
    done
    disable_graceful_ctrlc
}