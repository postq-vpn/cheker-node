# Check RF Site

Утилита для проверки доступности российских интернет-ресурсов по TCP/TLS/HTTPS и диагностики сети. Раньше жила в отдельном репозитории `postq-vpn/check-rf-site`, теперь входит в Решалу: файл `tools/check-rf-site.sh`.

## Запуск

Из Решалы: **🔧 Сервисное меню → 8. 🇷🇺 Проверка РФ-сайтов**.

Без Решалы, одной командой:

```bash
curl -fsSL "https://raw.githubusercontent.com/postq-vpn/cheker-node/main/tools/check-rf-site.sh?t=$(date +%s)" -o check.sh && sudo bash check.sh
```

Флаги для скриптов: `--check [домены...]`, `--install-ca`, `--geo`, `--network`, `--cert-status`, `--auto-on`, `--auto-off`, `--auto-status`.

## Возможности

- Проверка доступности российских сайтов, банков и государственных сервисов.
- Измерение времени DNS, TCP, TLS и HTTPS-запросов.
- Установка сертификатов Минцифры в отдельное хранилище `/opt/ru-certs` (системное не меняется) и их ежедневное автообновление через systemd.
- Определение публичного IP-адреса и его геолокации.
- Диагностика сетевых интерфейсов и маршрутизации, TCP MTR.

## Требования

Linux, Bash, curl, OpenSSL и iproute2. Для TCP MTR дополнительно необходим `mtr` (`sudo apt install mtr-tiny` на Ubuntu).
