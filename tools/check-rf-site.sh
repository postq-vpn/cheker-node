#!/usr/bin/env bash
# POSTQ check-rf-site v1.1.3
set -u
export LC_ALL=C
DIR=/opt/ru-certs
SYS=/etc/ssl/certs/ca-certificates.crt
CA=$DIR/ca-bundle.crt
domains=(
gosuslugi.ru www.gosuslugi.ru esia.gosuslugi.ru lk.gosuslugi.ru pos.gosuslugi.ru
nalog.gov.ru nalog.ru lkfl2.nalog.ru mos.ru pgu.mos.ru sfr.gov.ru fssp.gov.ru gibdd.ru rosreestr.gov.ru pochta.ru cbr.ru government.ru kremlin.ru
sberbank.ru www.sberbank.ru online.sberbank.ru sber.ru tbank.ru www.tbank.ru tinkoff.ru vtb.ru www.vtb.ru online.vtb.ru alfabank.ru click.alfabank.ru www.gazprombank.ru ib.online.gpb.ru psbank.ru ib2.psbank.ru sovcombank.ru halvacard.ru rshb.ru mkb.ru raiffeisen.ru unicreditbank.ru www.akbars.ru online.akbars.ru uralsib.ru bspb.ru domrfbank.ru www.rusnarbank.ru otpbank.ru avangard.ru zenit.ru mtsbank.ru finance.ozon.ru bank.yandex.ru
ozon.ru wildberries.ru yandex.ru mail.ru vk.com rutube.ru kinopoisk.ru
)
need() { local c; for c in "$@"; do command -v "$c" >/dev/null || { echo "Не установлена команда: $c" >&2; return 1; }; done; }
install_ca() (
 echo "Загрузка сертификатов Минцифры…"
 need curl openssl flock || exit 1
 (( EUID == 0 )) || { echo "Запустите через sudo"; exit 1; }
 umask 022
 install -d -m 0755 "$DIR" || exit 1
 exec 9>"$DIR/.lock" || exit 1
 flock -x 9 || exit 1
 tmp=$(mktemp -d "$DIR/.stage.XXXXXXXX") || exit 1
 trap 'rm -rf -- "$tmp"' EXIT
 base=https://gu-st.ru/content/Other/doc
 fetch() {
   local name=$1 expected=$2 actual
   curl -q -4 --noproxy '*' --proto '=https' --proto-redir '=https' --cacert "$SYS" -fsSL --connect-timeout 10 --max-time 30 "$base/$name.cer" -o "$tmp/$name.cer" || return 1
   openssl x509 -inform DER -in "$tmp/$name.cer" -out "$tmp/$name.crt" 2>/dev/null || openssl x509 -in "$tmp/$name.cer" -out "$tmp/$name.crt" || return 1
   actual=$(openssl x509 -in "$tmp/$name.crt" -noout -fingerprint -sha256) || return 1
   [[ "${actual#*=}" == "$expected" ]] || { echo "Отпечаток $name изменился. Требуется проверка нового сертификата." >&2; return 1; }
   echo "Сертификат загружен, отпечаток совпадает."
 }
 fetch russian_trusted_root_ca D2:6D:2D:02:31:B7:C3:9F:92:CC:73:85:12:BA:54:10:35:19:E4:40:5D:68:B5:BD:70:3E:97:88:CA:8E:CF:31 || exit 1
 fetch russian_trusted_sub_ca BB:BD:E2:10:3E:79:0B:99:9E:C6:2B:D0:3C:F6:25:A5:A2:E7:C3:16:E1:0A:FE:6A:49:0E:ED:EA:D8:B3:FD:9B || exit 1
 root="$tmp/russian_trusted_root_ca.crt"
 sub="$tmp/russian_trusted_sub_ca.crt"
 openssl verify -check_ss_sig -CAfile "$root" "$root" >/dev/null || exit 1
 openssl verify -CAfile "$root" "$sub" >/dev/null || exit 1
 cat "$SYS" "$root" "$sub" > "$tmp/ca-bundle.crt" || exit 1
 chmod 0644 "$tmp/ca-bundle.crt" || exit 1
 mv -f "$root" "$sub" "$DIR/" || exit 1
 mv -f "$tmp/ca-bundle.crt" "$CA" || exit 1
 echo "Сертификаты успешно проверены и установлены. Системное хранилище Ubuntu не изменено."
 cert_status
)
status_text() {
 case "$1" in
 OK) echo "Доступно";;
 RESTRICTED) echo "Ограничено";;
 HTTP_ERROR) echo "Ошибка HTTP";;
 DNS_FAIL) echo "Ошибка DNS";;
 TCP_FAIL) echo "Ошибка TCP";;
 TLS_FAIL) echo "Ошибка TLS";;
 CERT_ERROR) echo "Ошибка сертификата";;
 CERT_NAME) echo "Имя сертификата не совпадает";;
 CERT_CHAIN) echo "Недоверенная цепочка сертификатов";;
 TLS_LEGACY) echo "Несовместимый устаревший TLS";;
 CONNECTION_RESET) echo "Сброс соединения";;
 RECV_FAIL) echo "Ошибка получения данных";;
 SEND_FAIL) echo "Ошибка отправки данных";;
 EMPTY_REPLY) echo "Пустой ответ сервера";;
 CA_FILE_ERROR) echo "Ошибка хранилища";;
 TCP_TIMEOUT) echo "Нет ответа TCP";;
 TLS_TIMEOUT) echo "Нет ответа TLS";;
 HTTP_TIMEOUT) echo "Тайм-аут HTTP";;
 DNS_OR_TCP_TIMEOUT) echo "Тайм-аут DNS/TCP";;
 CURL_*) echo "Ошибка curl (${1#CURL_})";;
 *) echo "$1";;
 esac
}
check_sites() {
 need curl awk getent timeout || return 1
 local bundle=$CA domain result rc ip dns tcp tls total http status err attempt resolved retries=0
 local ok=0 restricted=0 failed=0 http_errors=0 verified=0
 local -a failures=() targets=("${domains[@]}")
 if (($#)); then targets=("$@"); fi
 if [[ ! -s "$bundle" ]]; then
   echo "Сертификаты Минцифры не установлены. Используются системные CA. Для установки выберите пункт 2."
   bundle=$SYS
 fi
 printf '%-29s %-16s %7s %7s %7s %7s %5s %s\n' DOMAIN IPv4 DNS TCP TLS TOTAL HTTP STATUS
 for domain in "${targets[@]}"; do
   for attempt in 1 2; do
     result=$(curl -q -4 -sS --noproxy '*' --proto '=https' --cacert "$bundle" --connect-timeout 5 --max-time 10 -o /dev/null -w '\n%{remote_ip}|%{time_namelookup}|%{time_connect}|%{time_appconnect}|%{time_total}|%{http_code}' -- "https://$domain/" 2>&1)
     rc=$?
     err=${result%$'\n'*}
     IFS='|' read -r ip dns tcp tls total http <<< "${result##*$'\n'}"
     case "$rc" in
       6|7|28|52|55|56) if ((attempt == 1)); then ((retries+=1)); continue; fi;;
     esac
     break
   done
   if [[ -z "$ip" ]]; then
     resolved=$(timeout 3 getent ahostsv4 "$domain" | awk 'NR==1 {print $1}')
     ip=${resolved:+$resolved*}
   fi
   if awk -v t="${tls:-0}" 'BEGIN {exit !(t>0)}'; then ((verified+=1)); fi
   case "$rc" in
     0) case "$http" in
          2*|3*) status=OK; ((ok+=1));;
          401|403|417|429|451) status=RESTRICTED; ((restricted+=1));;
          *) status=HTTP_ERROR; ((http_errors+=1));;
        esac;;
     6) status=DNS_FAIL;;
     7) status=TCP_FAIL;;
     28) status=$(awk -v d="${dns:-0}" -v c="${tcp:-0}" -v t="${tls:-0}" 'BEGIN {if(t>0) print "HTTP_TIMEOUT"; else if(c>0) print "TLS_TIMEOUT"; else if(d>0) print "TCP_TIMEOUT"; else print "DNS_OR_TCP_TIMEOUT"}');;
     35) case "$err" in *"unsafe legacy renegotiation"*) status=TLS_LEGACY;; *) status=TLS_FAIL;; esac;;
     60) case "$err" in
           *"no alternative certificate subject name"*|*"does not match"*|*"subject name"*) status=CERT_NAME;;
           *"issuer certificate"*|*"self-signed"*|*"unable to verify"*) status=CERT_CHAIN;;
           *) status=CERT_ERROR;;
         esac;;
     52) status=EMPTY_REPLY;;
     55) status=SEND_FAIL;;
     56) case "$err" in *"reset by peer"*) status=CONNECTION_RESET;; *) status=RECV_FAIL;; esac;;
     77) status=CA_FILE_ERROR;;
     *) status="CURL_$rc";;
   esac
   if ((rc == 0)) && [[ "$status" != OK ]]; then failures+=("$domain : $(status_text "$status") (HTTP $http)"); fi
   if ((rc != 0)); then ((failed+=1)); failures+=("$domain : $(status_text "$status")"); fi
   printf '%-29s %-16s ' "$domain" "${ip:--}"
   awk -v d="${dns:-0}" -v c="${tcp:-0}" -v t="${tls:-0}" -v a="${total:-0}" 'BEGIN {printf "%5.0fms %5.0fms %5.0fms %5.0fms ",d*1000,(c>0?c-d:0)*1000,(t>0?t-c:0)*1000,a*1000}'
   printf '%5s %s\n' "${http:-000}" "$(status_text "$status")"
 done
 printf '\nВсего: %s | TLS проверен: %s | Доступно: %s | Ограничено: %s | Ошибки HTTP: %s | Ошибки DNS/TCP/TLS/передачи: %s\n' "${#targets[@]}" "$verified" "$ok" "$restricted" "$http_errors" "$failed"
 printf 'Повторных проверок: %s. * IPv4 получен из DNS, соединение не установлено.\n' "$retries"
 if (("${#failures[@]}">0)); then printf '%s\n' "${failures[@]}"; fi
 ((failed == 0))
}
geo() {
 need curl || return 1
 local url
 for url in https://api.ipify.org https://ipinfo.io/json https://ipwho.is/ https://www.cloudflare.com/cdn-cgi/trace; do
   printf '\n=== %s ===\n' "$url"
   curl -q -4 -fsS --noproxy '*' --connect-timeout 3 --max-time 6 "$url" || :
   echo
 done
}
network() {
 need ip nstat || return 1
 ip -br addr
 ip -4 route show
 ip -4 rule show
 ip -s link
 nstat -az | grep -E 'TcpRetransSegs|TCPSynRetrans|TCPTimeouts' || :
 sysctl net.netfilter.nf_conntrack_count net.netfilter.nf_conntrack_max 2>/dev/null || :
 if command -v mtr >/dev/null; then
   for host in ozon.ru nalog.gov.ru tbank.ru 1.1.1.1; do
     echo "=== TCP MTR: $host ==="
     timeout 30 mtr -4 -n -T -P 443 -r -w -c 10 "$host" || :
   done
 else echo "Optional: sudo apt install mtr-tiny"; fi
}
TIMER=check-rf-site-ca.timer
SERVICE=check-rf-site-ca.service
RUNNER=/usr/local/lib/check-rf-site/check-rf-site.sh
auto_state() {
 if ! command -v systemctl >/dev/null || [[ ! -d /run/systemd/system ]]; then
   echo "недоступно (нет systemd)"
 elif systemctl is-enabled --quiet "$TIMER" 2>/dev/null; then
   if systemctl is-active --quiet "$TIMER"; then echo "включено"; else echo "включено, но не запущено"; fi
 else echo "выключено"; fi
}
cert_status() {
 need openssl date || return 1
 local f raw end now days errors=0
 now=$(date +%s) || return 1
 echo
 echo "Сертификаты Минцифры"
 for f in "$DIR"/russian_trusted_{root,sub}_ca.crt; do
   echo
   case "$f" in *root_ca.crt) echo "Корневой сертификат";; *) echo "Выпускающий сертификат";; esac
   if [[ ! -s "$f" ]]; then echo "  Не установлен"; errors=1; continue; fi
   raw=$(openssl x509 -in "$f" -noout -enddate) || { errors=1; continue; }
   end=$(date -u -d "${raw#*=}" +%s) || { errors=1; continue; }
   echo "  Действует до: $(date -u -d "@$end" +%d.%m.%Y) (UTC)"
   if ((end <= now)); then echo "  Срок действия истёк"; errors=1
   else
     days=$(((end-now)/86400))
     echo "  Осталось полных дней: $days"
     if ((days < 30)); then echo "  Скоро потребуется обновление"; else echo "  Срок действия в порядке"; fi
   fi
 done
 echo
 if [[ -s "$CA" ]]; then echo "Хранилище для HTTPS-проверок создано."; else echo "Хранилище отсутствует. Выберите пункт 2."; errors=1; fi
 echo "Автообновление: $(auto_state)"
 return "$errors"
}
auto_on() (
 (( EUID == 0 )) || { echo "Запустите через sudo."; exit 1; }
 need systemctl install bash || exit 1
 [[ -d /run/systemd/system ]] || { echo "systemd недоступен."; exit 1; }
 install_ca || exit 1
 install -d -m 0755 /usr/local/lib/check-rf-site || exit 1
 tmp_runner=$(mktemp /usr/local/lib/check-rf-site/.runner.XXXXXXXX) || exit 1
 trap 'rm -f -- "$tmp_runner"' EXIT
 install -m 0755 -o root -g root "${BASH_SOURCE[0]}" "$tmp_runner" || exit 1
 /bin/bash -n "$tmp_runner" || exit 1
 mv -f "$tmp_runner" "$RUNNER" || exit 1
 cat > /etc/systemd/system/"$SERVICE" <<'UNIT' || exit 1
[Unit]
Description=Check RF Site CA refresh
Wants=network-online.target
After=network-online.target
[Service]
Type=oneshot
ExecStart=/bin/bash /usr/local/lib/check-rf-site/check-rf-site.sh --install-ca
TimeoutStartSec=180
NoNewPrivileges=yes
PrivateTmp=yes
ProtectHome=yes
ProtectSystem=strict
ReadWritePaths=/opt/ru-certs
UNIT
 cat > /etc/systemd/system/"$TIMER" <<'UNIT' || exit 1
[Unit]
Description=Check RF Site daily CA refresh
[Timer]
OnCalendar=*-*-* 04:00:00 UTC
RandomizedDelaySec=15min
Persistent=true
[Install]
WantedBy=timers.target
UNIT
 systemctl daemon-reload || exit 1
 systemctl enable --now "$TIMER" || exit 1
 echo "Автообновление включено: ежедневно в 04:00 UTC (задержка до 15 минут)."
)
auto_off() {
 (( EUID == 0 )) || { echo "Запустите через sudo."; return 1; }
 need systemctl || return 1
 if [[ -f /etc/systemd/system/$TIMER ]]; then
   systemctl disable --now "$TIMER" || return 1
   systemctl stop "$SERVICE" || return 1
 fi
 echo "Автообновление выключено. Сертификаты сохранены."
}
pause_menu() {
 local reply
 printf '\n'
 read -r -p 'Нажмите Enter для возврата в меню… ' reply || return 1
}
clear_menu() {
 if [[ -t 1 && -n "${TERM:-}" && "${TERM:-}" != dumb ]]; then
   printf '\033[2J\033[H'
 fi
}
auto_menu() {
 local choice
 echo "Автообновление: $(auto_state)"
 echo "1. Включить / обновить службу"
 echo "2. Выключить"
 echo "3. Последний журнал обновления"
 echo "0. Назад"
 read -r -p "Выберите пункт [0]: " choice || return 0
 case "$choice" in
 1) clear_menu; auto_on;;
 2) clear_menu; auto_off;;
 3) clear_menu; journalctl -u "$SERVICE" -n 25 --no-pager;;
 0|'') return 0;;
 *) echo "Неизвестный пункт";;
 esac
}

case "${1:-}" in
 --check) shift; check_sites "$@"; exit $?;;
 --install-ca) install_ca; exit $?;;
 --geo) geo; exit $?;;
 --network) network; exit $?;;
 --cert-status) cert_status; exit $?;;
 --auto-on) auto_on; exit $?;;
 --auto-off) auto_off; exit $?;;
 --auto-status) auto_state; exit 0;;
 "") ;;
 *) echo "Usage: $0 [--check [domains...]|--install-ca|--geo|--network|--cert-status|--auto-on|--auto-off|--auto-status]"; exit 2;;
esac
while :; do
 clear_menu
 printf '\nPOSTQ — CHECK RF SITE v1.1.3\n1. Проверка TCP / TLS / HTTPS\n2. Установка / обновление сертификатов Минцифры\n3. Публичный IP / GeoIP\n4. Диагностика сети / MTR\n5. Срок действия сертификатов\n6. Автообновление сертификатов [%s]\n0. Выход\n' "$(auto_state)"
 read -r -p 'Выберите пункт [0]: ' choice || exit 0
 case "$choice" in
 0|'') exit 0;;
 1|2|3|4|5|6) clear_menu;;
 esac
 case "$choice" in
 1) check_sites || :;;
 2) install_ca || echo "Не удалось обновить сертификаты.";;
 3) geo || :;;
 4) network || :;;
 5) cert_status || :;;
 6) auto_menu || echo "Не удалось выполнить операцию.";;
 *) echo "Неизвестный пункт";;
 esac
 pause_menu || exit 0
done
