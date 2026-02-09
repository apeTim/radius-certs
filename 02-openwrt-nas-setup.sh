#!/bin/sh
# Скрипт 2: Настройка OpenWRT как NAS + RadSec клиент
# Выполняется на: VM 2 (OpenWRT) - 89.169.190.204
# ПРЕДВАРИТЕЛЬНО: скопируйте сертификаты с VM1

set -e

# Цвета для вывода (POSIX-совместимые)
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { printf "${GREEN}[INFO]${NC} %s\n" "$1"; }
log_warn() { printf "${YELLOW}[WARN]${NC} %s\n" "$1"; }
log_error() { printf "${RED}[ERROR]${NC} %s\n" "$1"; }

log_info "=== [VM2] Настройка OpenWRT как NAS + RadSec клиент ==="

# ============================================
# 1. Установка пакетов
# ============================================
log_info "Обновление списка пакетов..."
opkg update

log_info "Установка необходимых пакетов..."

# Удаляем базовый wpad если есть (конфликтует с wpad-openssl)
opkg remove wpad-basic-wolfssl 2>/dev/null || true
opkg remove wpad-basic-mbedtls 2>/dev/null || true
opkg remove wpad-basic 2>/dev/null || true

# Устанавливаем полный wpad с поддержкой Enterprise
opkg install wpad-openssl || {
    log_error "Не удалось установить wpad-openssl"
    exit 1
}

# Устанавливаем radsecproxy
opkg install radsecproxy || {
    log_error "Не удалось установить radsecproxy"
    exit 1
}

opkg install openssl-util || true

# ============================================
# 2. Проверка и размещение сертификатов
# ============================================
CERT_DIR="/etc/radsecproxy/certs"
mkdir -p "$CERT_DIR"

log_info "Проверка наличия сертификатов..."

CERTS_MISSING=0
if [ ! -f "$CERT_DIR/ca.pem" ]; then
    log_warn "Отсутствует: $CERT_DIR/ca.pem"
    CERTS_MISSING=1
fi
if [ ! -f "$CERT_DIR/client.pem" ]; then
    log_warn "Отсутствует: $CERT_DIR/client.pem"
    CERTS_MISSING=1
fi
if [ ! -f "$CERT_DIR/client.key" ]; then
    log_warn "Отсутствует: $CERT_DIR/client.key"
    CERTS_MISSING=1
fi

if [ "$CERTS_MISSING" -eq 1 ]; then
    echo ""
    log_warn "Сертификаты не найдены! Скопируйте их с VM1:"
    echo "  scp root@5.129.200.169:/etc/freeradius/3.0/certs/ca.pem $CERT_DIR/"
    echo "  scp root@5.129.200.169:/etc/freeradius/3.0/certs/client.pem $CERT_DIR/"
    echo "  scp root@5.129.200.169:/etc/freeradius/3.0/certs/client.key $CERT_DIR/"
    echo ""
    echo "После копирования запустите скрипт повторно."
    exit 1
fi

log_info "Все сертификаты на месте"

# Установка правильных прав
chmod 600 "$CERT_DIR/client.key"
chmod 644 "$CERT_DIR/ca.pem" "$CERT_DIR/client.pem"

# ============================================
# 3. Настройка radsecproxy
# ============================================
log_info "Настройка radsecproxy..."

# Создаем резервную копию
if [ -f /etc/radsecproxy.conf ]; then
    cp /etc/radsecproxy.conf /etc/radsecproxy.conf.bak
fi

cat > /etc/radsecproxy.conf << 'RADSECCONF'
# radsecproxy configuration
# Принимает RADIUS (UDP) и пересылает на FreeRADIUS по RadSec (TLS/TCP:2083)

# Слушаем на всех интерфейсах (для hostapd и внешних тестов)
ListenUDP *:1812
ListenUDP *:1813

# Логирование
LogLevel 3
LogDestination file:///var/log/radsecproxy.log

# TLS-конфигурация для исходящего RadSec-соединения
tls default {
    CACertificateFile    /etc/radsecproxy/certs/ca.pem
    CertificateFile      /etc/radsecproxy/certs/client.pem
    CertificateKeyFile   /etc/radsecproxy/certs/client.key
}

# Клиент — локальный hostapd
client localhost {
    type UDP
    host 127.0.0.1
    secret RadiusLocalSecret
}

# Клиент — VM3 (для тестирования)
client vm3 {
    type UDP
    host 194.87.118.63
    secret RadiusLocalSecret
}

# Сервер — удалённый FreeRADIUS через RadSec
server freeradius-radsec {
    type TLS
    host 5.129.200.169
    port 2083
    secret radsec
}

# Маршрут: все запросы → на RadSec сервер
realm * {
    server freeradius-radsec
}
RADSECCONF

# ============================================
# 4. Настройка Wi-Fi — WPA2-Enterprise
# ============================================
log_info "Настройка Wi-Fi с WPA2-Enterprise..."

# Удаляем существующие wifi-iface конфигурации
uci delete wireless.default_radio0 2>/dev/null || true
uci delete wireless.wpa_enterprise 2>/dev/null || true

# Включаем радио
uci set wireless.radio0.disabled='0'
uci set wireless.radio0.channel='6'
uci set wireless.radio0.htmode='HT20'
uci set wireless.radio0.country='RU'

# Создаем интерфейс WPA2-Enterprise
uci set wireless.wpa_enterprise=wifi-iface
uci set wireless.wpa_enterprise.device='radio0'
uci set wireless.wpa_enterprise.mode='ap'
uci set wireless.wpa_enterprise.network='lan'
uci set wireless.wpa_enterprise.ssid='RadSec-Lab'
uci set wireless.wpa_enterprise.encryption='wpa2'
uci set wireless.wpa_enterprise.server='127.0.0.1'
uci set wireless.wpa_enterprise.port='1812'
uci set wireless.wpa_enterprise.key='RadiusLocalSecret'
uci set wireless.wpa_enterprise.acct_server='127.0.0.1'
uci set wireless.wpa_enterprise.acct_port='1813'
uci set wireless.wpa_enterprise.acct_secret='RadiusLocalSecret'
uci set wireless.wpa_enterprise.ieee80211w='0'

uci commit wireless

# ============================================
# 5. Firewall — разрешить RadSec исходящий
# ============================================
log_info "Настройка firewall..."

# Проверяем, не добавлено ли уже правило
RULE_EXISTS=$(uci show firewall | grep "Allow-RadSec-Out" || true)
if [ -z "$RULE_EXISTS" ]; then
    uci add firewall rule
    uci set firewall.@rule[-1].name='Allow-RadSec-Out'
    uci set firewall.@rule[-1].src='lan'
    uci set firewall.@rule[-1].dest='wan'
    uci set firewall.@rule[-1].dest_port='2083'
    uci set firewall.@rule[-1].proto='tcp'
    uci set firewall.@rule[-1].target='ACCEPT'
    uci commit firewall
    log_info "Добавлено правило firewall для RadSec"
else
    log_info "Правило firewall для RadSec уже существует"
fi

# ============================================
# 6. Создание init-скрипта для radsecproxy
# ============================================
log_info "Создание init-скрипта для radsecproxy..."

cat > /etc/init.d/radsecproxy << 'INITSCRIPT'
#!/bin/sh /etc/rc.common

START=90
STOP=10
USE_PROCD=1
PROG=/usr/sbin/radsecproxy
CONF=/etc/radsecproxy.conf

start_service() {
    procd_open_instance
    procd_set_param command $PROG -f -c $CONF
    procd_set_param respawn
    procd_set_param stdout 1
    procd_set_param stderr 1
    procd_close_instance
}

stop_service() {
    killall radsecproxy 2>/dev/null || true
}
INITSCRIPT

chmod +x /etc/init.d/radsecproxy

# ============================================
# 7. Запуск сервисов
# ============================================
log_info "Запуск сервисов..."

# Включаем и запускаем radsecproxy
/etc/init.d/radsecproxy enable
/etc/init.d/radsecproxy stop 2>/dev/null || true
/etc/init.d/radsecproxy start

# Перезапуск Wi-Fi
log_info "Перезапуск Wi-Fi..."
wifi down
sleep 2
wifi up

# Перезапуск firewall
/etc/init.d/firewall restart

# Проверка запуска radsecproxy
sleep 3
if pgrep -f radsecproxy > /dev/null; then
    log_info "radsecproxy успешно запущен"
else
    log_warn "radsecproxy не запустился, пробуем запустить вручную..."
    radsecproxy -f -c /etc/radsecproxy.conf &
    sleep 2
    if pgrep -f radsecproxy > /dev/null; then
        log_info "radsecproxy запущен вручную"
    else
        log_error "Не удалось запустить radsecproxy"
    fi
fi

# ============================================
# 8. Вывод итоговой информации
# ============================================
echo ""
log_info "=== [VM2] Настройка OpenWRT завершена ==="
echo ""
echo "Конфигурация:"
echo "  SSID: RadSec-Lab"
echo "  Encryption: WPA2-Enterprise"
echo "  RADIUS: radsecproxy -> RadSec (TLS:2083) -> FreeRADIUS (5.129.200.169)"
echo ""
echo "Проверка подключения к FreeRADIUS:"
echo "  nc -zv 5.129.200.169 2083"
echo ""
echo "Отладка radsecproxy:"
echo "  /etc/init.d/radsecproxy stop"
echo "  radsecproxy -f -d 5 -c /etc/radsecproxy.conf"
echo ""
echo "Проверка логов:"
echo "  cat /var/log/radsecproxy.log"
echo "  logread | grep -i radius"
