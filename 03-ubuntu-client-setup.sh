#!/bin/bash
# Скрипт 3: Настройка Ubuntu клиента (суппликант)
# Выполняется на: VM 3 (Ubuntu клиент) - 194.87.118.63
# ПРЕДВАРИТЕЛЬНО: скопируйте ca.pem с VM1

set -e

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Проверка прав root
if [[ $EUID -ne 0 ]]; then
   log_error "Этот скрипт должен запускаться с правами root (sudo)"
   exit 1
fi

log_info "=== [VM3] Настройка Ubuntu-клиента ==="

# ============================================
# 1. Установка пакетов
# ============================================
log_info "Установка необходимых пакетов..."
apt update
apt install -y wpasupplicant network-manager wireless-tools iw

# Опционально: установка radclient для тестирования
apt install -y freeradius-utils 2>/dev/null || {
    log_warn "freeradius-utils не установлен (опционально для тестов)"
}

# ============================================
# 2. Создание директории для сертификатов
# ============================================
CERT_DIR="/etc/ssl/radsec"
mkdir -p "$CERT_DIR"

# Проверка наличия CA-сертификата
if [ ! -f "$CERT_DIR/ca.pem" ]; then
    log_warn "CA-сертификат не найден!"
    echo ""
    echo "Скопируйте ca.pem с VM1:"
    echo "  scp root@5.129.200.169:/etc/freeradius/3.0/certs/ca.pem $CERT_DIR/"
    echo ""
    echo "После копирования запустите скрипт повторно."
    exit 1
fi

log_info "CA-сертификат найден: $CERT_DIR/ca.pem"

# ============================================
# 3. Настройка wpa_supplicant для WPA2-Enterprise
# ============================================
log_info "Создание конфигурации wpa_supplicant..."

cat > /etc/wpa_supplicant/wpa_supplicant-wlan0.conf << 'WPACONF'
ctrl_interface=/var/run/wpa_supplicant
ctrl_interface_group=0
update_config=1

network={
    ssid="RadSec-Lab"
    scan_ssid=1
    key_mgmt=WPA-EAP
    eap=PEAP
    identity="testuser"
    password="testpass123"
    ca_cert="/etc/ssl/radsec/ca.pem"
    phase1="peaplabel=0"
    phase2="auth=MSCHAPV2"
    priority=1
}
WPACONF

chmod 600 /etc/wpa_supplicant/wpa_supplicant-wlan0.conf

# ============================================
# 4. Создание профиля NetworkManager
# ============================================
log_info "Создание профиля NetworkManager..."

# Удаляем старый профиль если есть
nmcli con delete "RadSec-Lab" 2>/dev/null || true

# Определяем имя Wi-Fi интерфейса
WIFI_IFACE=$(iw dev | grep Interface | awk '{print $2}' | head -1)
if [ -z "$WIFI_IFACE" ]; then
    WIFI_IFACE="wlan0"
    log_warn "Wi-Fi интерфейс не найден, используем $WIFI_IFACE по умолчанию"
fi

log_info "Wi-Fi интерфейс: $WIFI_IFACE"

# Создаем профиль подключения
nmcli con add type wifi ifname "$WIFI_IFACE" con-name "RadSec-Lab" ssid "RadSec-Lab" \
    wifi-sec.key-mgmt wpa-eap \
    802-1x.eap peap \
    802-1x.identity testuser \
    802-1x.password testpass123 \
    802-1x.ca-cert "$CERT_DIR/ca.pem" \
    802-1x.phase2-auth mschapv2 || {
    log_warn "Не удалось создать профиль NetworkManager"
    log_info "Используйте wpa_supplicant для подключения"
}

# ============================================
# 5. Создание скрипта подключения
# ============================================
log_info "Создание вспомогательных скриптов..."

cat > /usr/local/bin/radsec-connect << 'CONNECTSCRIPT'
#!/bin/bash
# Скрипт подключения к RadSec-Lab

WIFI_IFACE=$(iw dev | grep Interface | awk '{print $2}' | head -1)
[ -z "$WIFI_IFACE" ] && WIFI_IFACE="wlan0"

echo "Попытка подключения через NetworkManager..."
nmcli con up "RadSec-Lab" 2>/dev/null && exit 0

echo "NetworkManager не работает, пробуем wpa_supplicant..."

# Остановка NetworkManager для wpa_supplicant
systemctl stop NetworkManager 2>/dev/null || true

# Включение интерфейса
ip link set "$WIFI_IFACE" up

# Запуск wpa_supplicant
echo "Запуск wpa_supplicant на $WIFI_IFACE..."
wpa_supplicant -i "$WIFI_IFACE" -c /etc/wpa_supplicant/wpa_supplicant-wlan0.conf -B

# Ожидание подключения
sleep 5

# Получение IP через DHCP
echo "Получение IP-адреса..."
dhclient "$WIFI_IFACE" 2>/dev/null || dhcpcd "$WIFI_IFACE" 2>/dev/null

echo "Проверка подключения..."
ip addr show "$WIFI_IFACE"
CONNECTSCRIPT

chmod +x /usr/local/bin/radsec-connect

# Скрипт отключения
cat > /usr/local/bin/radsec-disconnect << 'DISCONNECTSCRIPT'
#!/bin/bash
# Скрипт отключения от RadSec-Lab

nmcli con down "RadSec-Lab" 2>/dev/null || true
killall wpa_supplicant 2>/dev/null || true

WIFI_IFACE=$(iw dev | grep Interface | awk '{print $2}' | head -1)
[ -z "$WIFI_IFACE" ] && WIFI_IFACE="wlan0"

dhclient -r "$WIFI_IFACE" 2>/dev/null || true
ip addr flush dev "$WIFI_IFACE" 2>/dev/null || true

echo "Отключено от RadSec-Lab"
DISCONNECTSCRIPT

chmod +x /usr/local/bin/radsec-disconnect

# ============================================
# 6. Вывод итоговой информации
# ============================================
echo ""
log_info "=== [VM3] Настройка клиента завершена ==="
echo ""
echo "Способы подключения к RadSec-Lab:"
echo ""
echo "1. Через NetworkManager (рекомендуется):"
echo "   nmcli con up 'RadSec-Lab'"
echo ""
echo "2. Через wpa_supplicant (для отладки):"
echo "   sudo wpa_supplicant -i $WIFI_IFACE -c /etc/wpa_supplicant/wpa_supplicant-wlan0.conf -d"
echo ""
echo "3. Быстрое подключение:"
echo "   sudo radsec-connect"
echo ""
echo "4. Отключение:"
echo "   sudo radsec-disconnect"
echo ""
echo "Проверка подключения:"
echo "   ip addr show $WIFI_IFACE"
echo "   ping 89.169.190.204"
