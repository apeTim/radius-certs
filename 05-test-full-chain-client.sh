#!/bin/bash
# Скрипт 6: Полный тест RadSec цепочки
# Выполняется на: VM3 (Ubuntu клиент) - 194.87.118.63
# Проверяет: связность, сертификаты, TLS, аутентификацию через RadSec

# НЕ используем set -e, чтобы скрипт продолжал выполнение при ошибках отдельных тестов

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info() { echo -e "${GREEN}[OK]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[FAIL]${NC} $1"; }
log_step() { echo -e "${BLUE}[STEP]${NC} $1"; }

# Конфигурация
FREERADIUS_IP="5.129.200.169"
OPENWRT_IP="89.169.190.204"
CA_CERT="/etc/ssl/radsec/ca.pem"

# Счётчики
PASSED=0
FAILED=0

echo ""
echo "========================================"
echo "  Полный тест RadSec цепочки (VM3)"
echo "========================================"
echo ""

# --- Шаг 1: Проверка CA-сертификата ---
log_step "1. Проверка CA-сертификата..."
if [ -f "$CA_CERT" ]; then
    log_info "CA-сертификат найден: $CA_CERT"

    if openssl x509 -in "$CA_CERT" -noout -checkend 0 2>/dev/null; then
        log_info "Сертификат действителен"
        PASSED=$((PASSED + 1))
    else
        log_error "Сертификат истёк или невалиден!"
        FAILED=$((FAILED + 1))
    fi
else
    log_error "CA-сертификат не найден: $CA_CERT"
    echo "  Скопируйте с FreeRADIUS:"
    echo "  scp root@$FREERADIUS_IP:/etc/freeradius/3.0/certs/ca.pem $CA_CERT"
    FAILED=$((FAILED + 1))
fi

# --- Шаг 2: Проверка доступности OpenWRT ---
log_step "2. Проверка доступности OpenWRT ($OPENWRT_IP)..."
if ping -c 2 -W 3 "$OPENWRT_IP" > /dev/null 2>&1; then
    log_info "OpenWRT доступен"
    PASSED=$((PASSED + 1))
else
    log_error "OpenWRT недоступен!"
    FAILED=$((FAILED + 1))
fi

# --- Шаг 3: Проверка доступности FreeRADIUS ---
log_step "3. Проверка доступности FreeRADIUS ($FREERADIUS_IP)..."
if ping -c 2 -W 3 "$FREERADIUS_IP" > /dev/null 2>&1; then
    log_info "FreeRADIUS доступен"
    PASSED=$((PASSED + 1))
else
    log_error "FreeRADIUS недоступен!"
    FAILED=$((FAILED + 1))
fi

# --- Шаг 4: Проверка RadSec порта ---
log_step "4. Проверка RadSec порта (TCP/2083) на FreeRADIUS..."
if timeout 5 bash -c "echo > /dev/tcp/$FREERADIUS_IP/2083" 2>/dev/null; then
    log_info "RadSec порт открыт"
    PASSED=$((PASSED + 1))
else
    log_error "RadSec порт закрыт или недоступен!"
    FAILED=$((FAILED + 1))
fi

# --- Шаг 5: Проверка TLS сертификата сервера ---
log_step "5. Проверка TLS сертификата FreeRADIUS..."
if [ -f "$CA_CERT" ]; then
    TLS_RESULT=$(echo "Q" | timeout 10 openssl s_client -connect "$FREERADIUS_IP:2083" \
        -CAfile "$CA_CERT" 2>&1 || true)

    if echo "$TLS_RESULT" | grep -q "Verify return code: 0"; then
        log_info "TLS сертификат сервера валиден"
        PASSED=$((PASSED + 1))
    else
        log_warn "TLS проверка не прошла (возможно требуется client cert)"
        echo "$TLS_RESULT" | grep -E "Verify|error" | head -3
    fi
else
    log_warn "Пропуск TLS проверки (нет CA-сертификата)"
fi

echo ""
echo "========================================"
echo "  Проверка RADIUS аутентификации"
echo "========================================"
echo ""

# --- Шаг 6: Проверка radclient ---
log_step "6. Проверка наличия radclient..."
if command -v radclient &> /dev/null; then
    log_info "radclient установлен"
    PASSED=$((PASSED + 1))
else
    log_error "radclient не найден!"
    echo "  Установите: sudo apt install -y freeradius-utils"
    FAILED=$((FAILED + 1))

    echo ""
    echo "========================================"
    echo "  Результаты: Пройдено: $PASSED, Провалено: $FAILED"
    echo "========================================"
    exit 1
fi

# --- Шаг 7: Прямая аутентификация на FreeRADIUS (UDP, без RadSec) ---
log_step "7. Прямая RADIUS аутентификация на FreeRADIUS (UDP)..."
RESULT=$(echo "User-Name = testuser, User-Password = testpass123" | \
    timeout 10 radclient -x "$FREERADIUS_IP" auth testing123 2>&1 || true)

if echo "$RESULT" | grep -q "Access-Accept"; then
    log_info "FreeRADIUS: Access-Accept (аутентификация успешна)"
    PASSED=$((PASSED + 1))
else
    log_error "FreeRADIUS не вернул Access-Accept"
    echo "$RESULT" | head -5
    FAILED=$((FAILED + 1))
fi

# --- Шаг 8: Аутентификация через radsecproxy (RadSec цепочка) ---
log_step "8. RADIUS аутентификация через radsecproxy на OpenWRT (RadSec)..."
echo "  Цепочка: клиент -> radsecproxy (UDP) -> RadSec (TLS) -> FreeRADIUS"

RESULT=$(echo "User-Name = testuser, User-Password = testpass123" | \
    timeout 10 radclient -x "$OPENWRT_IP" auth RadiusLocalSecret 2>&1 || true)

if echo "$RESULT" | grep -q "Access-Accept"; then
    log_info "RadSec цепочка: Access-Accept (полная цепочка работает!)"
    PASSED=$((PASSED + 1))
else
    log_error "RadSec цепочка не работает"
    echo "$RESULT" | head -5
    FAILED=$((FAILED + 1))
fi

echo ""
echo "========================================"
echo "  Негативные тесты"
echo "========================================"
echo ""

# --- Шаг 9: Негативный тест — неверный пароль ---
log_step "9. Негативный тест: неверный пароль..."
RESULT=$(echo "User-Name = testuser, User-Password = wrongpassword" | \
    timeout 10 radclient -x "$FREERADIUS_IP" auth testing123 2>&1 || true)

if echo "$RESULT" | grep -q "Access-Reject"; then
    log_info "Неверный пароль отклонён (Access-Reject)"
    PASSED=$((PASSED + 1))
else
    log_error "Ожидался Access-Reject, но получено другое"
    echo "$RESULT" | head -5
    FAILED=$((FAILED + 1))
fi

# --- Шаг 10: Негативный тест — несуществующий пользователь ---
log_step "10. Негативный тест: несуществующий пользователь..."
RESULT=$(echo "User-Name = fakeuser, User-Password = fakepass" | \
    timeout 10 radclient -x "$FREERADIUS_IP" auth testing123 2>&1 || true)

if echo "$RESULT" | grep -q "Access-Reject"; then
    log_info "Несуществующий пользователь отклонён (Access-Reject)"
    PASSED=$((PASSED + 1))
else
    log_error "Ожидался Access-Reject, но получено другое"
    echo "$RESULT" | head -5
    FAILED=$((FAILED + 1))
fi

# ============================================
# Итоги
# ============================================
echo ""
echo "========================================"
echo "  Результаты теста"
echo "========================================"
echo ""
echo "  Пройдено: $PASSED"
echo "  Провалено: $FAILED"
echo ""

if [ "$FAILED" -eq 0 ]; then
    log_info "Все тесты пройдены! RadSec цепочка работает."
    echo ""
    echo "  Клиент -> radsecproxy (UDP) -> RadSec (TLS:2083) -> FreeRADIUS -> Access-Accept"
    EXIT_CODE=0
else
    log_error "Есть проблемы. Проверьте логи выше."
    EXIT_CODE=1
fi

echo ""
echo "========================================"

exit ${EXIT_CODE:-0}
