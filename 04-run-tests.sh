#!/bin/bash
# Скрипт 4: Тестирование RadSec стенда
# Может запускаться с любой машины в зависимости от теста

set -e

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_test() { echo -e "${BLUE}[TEST]${NC} $1"; }

FREERADIUS_IP="5.129.200.169"
OPENWRT_IP="89.169.190.204"

# Определение на какой машине запущен скрипт
detect_machine() {
    local my_ip
    my_ip=$(hostname -I 2>/dev/null | awk '{print $1}')

    case "$my_ip" in
        5.129.200.169*)
            echo "freeradius"
            ;;
        89.169.190.204*)
            echo "openwrt"
            ;;
        194.87.118.63*)
            echo "client"
            ;;
        *)
            echo "unknown"
            ;;
    esac
}

# ============================================
# Тест 1: Проверка связности сети
# ============================================
test_network_connectivity() {
    log_test "Тест 1: Проверка связности сети"

    echo "Ping FreeRADIUS ($FREERADIUS_IP)..."
    if ping -c 2 -W 2 "$FREERADIUS_IP" > /dev/null 2>&1; then
        log_info "FreeRADIUS доступен"
    else
        log_error "FreeRADIUS недоступен!"
        return 1
    fi

    echo "Ping OpenWRT ($OPENWRT_IP)..."
    if ping -c 2 -W 2 "$OPENWRT_IP" > /dev/null 2>&1; then
        log_info "OpenWRT доступен"
    else
        log_error "OpenWRT недоступен!"
        return 1
    fi

    log_info "Тест 1 пройден: все хосты доступны"
    return 0
}

# ============================================
# Тест 2: Проверка RadSec порта
# ============================================
test_radsec_port() {
    log_test "Тест 2: Проверка RadSec порта (TCP/2083)"

    if command -v nc &> /dev/null; then
        if nc -zv -w 3 "$FREERADIUS_IP" 2083 2>&1 | grep -q "succeeded\|open"; then
            log_info "Порт RadSec (2083) открыт на FreeRADIUS"
            return 0
        else
            log_error "Порт RadSec (2083) недоступен на FreeRADIUS!"
            return 1
        fi
    else
        # Альтернатива через /dev/tcp (bash)
        if (echo > /dev/tcp/$FREERADIUS_IP/2083) 2>/dev/null; then
            log_info "Порт RadSec (2083) открыт на FreeRADIUS"
            return 0
        else
            log_error "Порт RadSec (2083) недоступен на FreeRADIUS!"
            return 1
        fi
    fi
}

# ============================================
# Тест 3: Проверка TLS-соединения
# ============================================
test_tls_handshake() {
    log_test "Тест 3: Проверка TLS-соединения"

    local cert_dir=""

    # Определяем где искать сертификаты
    if [ -f "/etc/radsecproxy/certs/client.pem" ]; then
        cert_dir="/etc/radsecproxy/certs"
    elif [ -f "/etc/freeradius/3.0/certs/client.pem" ]; then
        cert_dir="/etc/freeradius/3.0/certs"
    else
        log_warn "Клиентские сертификаты не найдены, пропускаю тест TLS handshake"
        return 0
    fi

    echo "Проверка TLS handshake с FreeRADIUS..."

    local result
    result=$(echo "Q" | timeout 10 openssl s_client -connect "$FREERADIUS_IP:2083" \
        -cert "$cert_dir/client.pem" \
        -key "$cert_dir/client.key" \
        -CAfile "$cert_dir/ca.pem" 2>&1)

    if echo "$result" | grep -q "Verify return code: 0"; then
        log_info "TLS handshake успешен, сертификат валиден"
        return 0
    else
        log_error "TLS handshake не прошел!"
        echo "$result" | grep -E "(error|Verify)" | head -5
        return 1
    fi
}

# ============================================
# Тест 4: Локальный RADIUS тест (только на FreeRADIUS)
# ============================================
test_local_radius() {
    log_test "Тест 4: Локальный RADIUS тест"

    if [ "$(detect_machine)" != "freeradius" ]; then
        log_warn "Этот тест должен выполняться на VM1 (FreeRADIUS)"
        return 0
    fi

    if ! command -v radclient &> /dev/null; then
        log_error "radclient не найден!"
        return 1
    fi

    echo "Отправка Access-Request..."
    local result
    result=$(echo "User-Name = testuser, User-Password = testpass123" | \
        radclient -x 127.0.0.1 auth testing123 2>&1)

    if echo "$result" | grep -q "Access-Accept"; then
        log_info "Получен Access-Accept - аутентификация успешна"
        return 0
    else
        log_error "Аутентификация не прошла!"
        echo "$result"
        return 1
    fi
}

# ============================================
# Тест 5: RADIUS через radsecproxy (только на OpenWRT)
# ============================================
test_radsecproxy() {
    log_test "Тест 5: RADIUS через radsecproxy"

    local machine=$(detect_machine)

    if [ "$machine" != "openwrt" ]; then
        log_warn "Этот тест должен выполняться на VM2 (OpenWRT)"
        return 0
    fi

    # Проверяем что radsecproxy работает
    if ! pgrep -f radsecproxy > /dev/null; then
        log_error "radsecproxy не запущен!"
        return 1
    fi

    # Если есть radclient
    if command -v radclient &> /dev/null; then
        echo "Отправка запроса через radsecproxy..."
        local result
        result=$(echo "User-Name = testuser, User-Password = testpass123" | \
            radclient -x 127.0.0.1 auth RadiusLocalSecret 2>&1)

        if echo "$result" | grep -q "Access-Accept"; then
            log_info "radsecproxy -> RadSec -> FreeRADIUS: Access-Accept"
            return 0
        else
            log_error "Запрос через radsecproxy не прошел!"
            echo "$result"
            return 1
        fi
    else
        log_warn "radclient не установлен, проверяем только процесс radsecproxy"
        log_info "radsecproxy работает (PID: $(pgrep -f radsecproxy))"
        return 0
    fi
}

# ============================================
# Тест 6: Статус Wi-Fi (на OpenWRT)
# ============================================
test_wifi_status() {
    log_test "Тест 6: Статус Wi-Fi на OpenWRT"

    if [ "$(detect_machine)" != "openwrt" ]; then
        log_warn "Этот тест должен выполняться на VM2 (OpenWRT)"
        return 0
    fi

    echo "Проверка Wi-Fi конфигурации..."

    local ssid
    ssid=$(uci get wireless.wpa_enterprise.ssid 2>/dev/null)

    if [ "$ssid" = "RadSec-Lab" ]; then
        log_info "SSID: RadSec-Lab"

        local encryption
        encryption=$(uci get wireless.wpa_enterprise.encryption 2>/dev/null)
        log_info "Encryption: $encryption"

        local server
        server=$(uci get wireless.wpa_enterprise.server 2>/dev/null)
        log_info "RADIUS server: $server"

        # Проверка hostapd
        if pgrep hostapd > /dev/null; then
            log_info "hostapd работает"
        else
            log_warn "hostapd не запущен"
        fi

        return 0
    else
        log_error "Wi-Fi интерфейс RadSec-Lab не настроен!"
        return 1
    fi
}

# ============================================
# Тест 7: Негативный тест - неверные учетные данные
# ============================================
test_wrong_credentials() {
    log_test "Тест 7: Негативный тест - неверные учетные данные"

    local machine=$(detect_machine)

    if [ "$machine" = "freeradius" ]; then
        if ! command -v radclient &> /dev/null; then
            log_warn "radclient не найден, пропускаю тест"
            return 0
        fi

        echo "Отправка запроса с неверным паролем..."
        local result
        result=$(echo "User-Name = testuser, User-Password = wrongpassword" | \
            radclient -x 127.0.0.1 auth testing123 2>&1)

        if echo "$result" | grep -q "Access-Reject"; then
            log_info "Получен Access-Reject - безопасность работает"
            return 0
        else
            log_error "Ожидался Access-Reject!"
            echo "$result"
            return 1
        fi
    else
        log_warn "Этот тест лучше выполнять на VM1 (FreeRADIUS)"
        return 0
    fi
}

# ============================================
# Главное меню
# ============================================
show_menu() {
    echo ""
    echo "============================================"
    echo "   Тестирование RadSec стенда"
    echo "============================================"
    echo ""
    echo "Текущая машина: $(detect_machine)"
    echo ""
    echo "Доступные тесты:"
    echo "  1. Проверка связности сети"
    echo "  2. Проверка RadSec порта (TCP/2083)"
    echo "  3. Проверка TLS-соединения"
    echo "  4. Локальный RADIUS тест (VM1)"
    echo "  5. RADIUS через radsecproxy (VM2)"
    echo "  6. Статус Wi-Fi (VM2)"
    echo "  7. Негативный тест - неверные credentials"
    echo "  a. Запустить все тесты"
    echo "  q. Выход"
    echo ""
}

run_all_tests() {
    local passed=0
    local failed=0

    echo ""
    echo "============================================"
    echo "   Запуск всех тестов"
    echo "============================================"
    echo ""

    test_network_connectivity && ((passed++)) || ((failed++))
    echo ""

    test_radsec_port && ((passed++)) || ((failed++))
    echo ""

    test_tls_handshake && ((passed++)) || ((failed++))
    echo ""

    test_local_radius && ((passed++)) || ((failed++))
    echo ""

    test_radsecproxy && ((passed++)) || ((failed++))
    echo ""

    test_wifi_status && ((passed++)) || ((failed++))
    echo ""

    test_wrong_credentials && ((passed++)) || ((failed++))
    echo ""

    echo "============================================"
    echo "   Результаты: $passed пройдено, $failed провалено"
    echo "============================================"
}

# Обработка аргументов командной строки
case "${1:-}" in
    1) test_network_connectivity ;;
    2) test_radsec_port ;;
    3) test_tls_handshake ;;
    4) test_local_radius ;;
    5) test_radsecproxy ;;
    6) test_wifi_status ;;
    7) test_wrong_credentials ;;
    all|a) run_all_tests ;;
    *)
        # Интерактивный режим
        while true; do
            show_menu
            read -p "Выберите тест: " choice

            case "$choice" in
                1) test_network_connectivity ;;
                2) test_radsec_port ;;
                3) test_tls_handshake ;;
                4) test_local_radius ;;
                5) test_radsecproxy ;;
                6) test_wifi_status ;;
                7) test_wrong_credentials ;;
                a|A) run_all_tests ;;
                q|Q) exit 0 ;;
                *) echo "Неверный выбор" ;;
            esac

            echo ""
            read -p "Нажмите Enter для продолжения..."
        done
        ;;
esac
