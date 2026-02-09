#!/bin/bash
# Скрипт 1: Установка и настройка FreeRADIUS сервера с RadSec
# Выполняется на: VM 1 (Ubuntu + FreeRADIUS) - 5.129.200.169

set -e

# Цвета для вывода
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m' # No Color

log_info() { echo -e "${GREEN}[INFO]${NC} $1"; }
log_warn() { echo -e "${YELLOW}[WARN]${NC} $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }

# Проверка прав root
if [[ $EUID -ne 0 ]]; then
   log_error "Этот скрипт должен запускаться с правами root (sudo)"
   exit 1
fi

log_info "=== [VM1] Установка FreeRADIUS на Ubuntu ==="

# ============================================
# 1. Установка пакетов
# ============================================
log_info "Установка необходимых пакетов..."
apt update
apt install -y freeradius freeradius-utils freeradius-common openssl

# 2. Остановка сервиса перед настройкой
log_info "Остановка FreeRADIUS для настройки..."
systemctl stop freeradius || true

# ============================================
# 3. Генерация сертификатов (собственный CA)
# ============================================
CERT_DIR="/etc/freeradius/3.0/certs"
log_info "Генерация сертификатов в $CERT_DIR..."

# Создаем резервную копию существующих сертификатов
if [[ -f "$CERT_DIR/ca.pem" ]]; then
    log_warn "Обнаружены существующие сертификаты, создаю резервную копию..."
    mkdir -p "$CERT_DIR/backup_$(date +%Y%m%d_%H%M%S)"
    cp -r "$CERT_DIR"/*.pem "$CERT_DIR"/*.key "$CERT_DIR/backup_$(date +%Y%m%d_%H%M%S)/" 2>/dev/null || true
fi

cd "$CERT_DIR"

# --- Создание Root CA ---
log_info "Создание Root CA..."
cat > ca.cnf << 'CACNF'
[req]
default_bits = 2048
prompt = no
default_md = sha256
distinguished_name = dn
x509_extensions = v3_ca

[dn]
C = RU
ST = Moscow
L = Moscow
O = LabOrg
CN = LabOrg Root CA

[v3_ca]
basicConstraints = critical, CA:TRUE
keyUsage = critical, keyCertSign, cRLSign
subjectKeyIdentifier = hash
authorityKeyIdentifier = keyid:always,issuer
CACNF

openssl req -x509 -newkey rsa:2048 -keyout ca.key -out ca.pem \
    -days 365 -nodes -config ca.cnf

# --- Создание серверного сертификата ---
log_info "Создание серверного сертификата..."
cat > server.cnf << 'SRVCNF'
[req]
default_bits = 2048
prompt = no
default_md = sha256
distinguished_name = dn
req_extensions = v3_req

[dn]
C = RU
ST = Moscow
L = Moscow
O = LabOrg
CN = 5.129.200.169

[v3_req]
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = serverAuth
subjectAltName = IP:5.129.200.169
SRVCNF

openssl req -newkey rsa:2048 -keyout server.key -out server.csr \
    -nodes -config server.cnf
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key \
    -CAcreateserial -out server.pem -days 365 \
    -extfile server.cnf -extensions v3_req

# --- Создание клиентского сертификата (для OpenWRT / NAS) ---
log_info "Создание клиентского сертификата для OpenWRT..."
cat > client.cnf << 'CLICNF'
[req]
default_bits = 2048
prompt = no
default_md = sha256
distinguished_name = dn
req_extensions = v3_req

[dn]
C = RU
ST = Moscow
L = Moscow
O = LabOrg
CN = 89.169.190.204

[v3_req]
basicConstraints = CA:FALSE
keyUsage = digitalSignature, keyEncipherment
extendedKeyUsage = clientAuth
subjectAltName = IP:89.169.190.204
CLICNF

openssl req -newkey rsa:2048 -keyout client.key -out client.csr \
    -nodes -config client.cnf
openssl x509 -req -in client.csr -CA ca.pem -CAkey ca.key \
    -CAcreateserial -out client.pem -days 365 \
    -extfile client.cnf -extensions v3_req

# Объединяем клиентский сертификат и ключ в один файл
cat client.pem client.key > client-combined.pem

# Генерация DH-параметров
log_info "Генерация DH-параметров (может занять несколько минут)..."
openssl dhparam -out dh 2048

# Права доступа
chown -R freerad:freerad "$CERT_DIR"
chmod 640 "$CERT_DIR"/*.key "$CERT_DIR"/*.pem "$CERT_DIR"/dh 2>/dev/null || true

log_info "Сертификаты успешно созданы в $CERT_DIR"

# ============================================
# 4. Настройка TLS virtual server (RadSec)
# ============================================
RADDB="/etc/freeradius/3.0"

log_info "Настройка RadSec (TLS virtual server)..."

# Создаем резервную копию оригинального файла
if [[ -f "$RADDB/sites-available/tls" ]]; then
    cp "$RADDB/sites-available/tls" "$RADDB/sites-available/tls.bak"
fi

# Настраиваем tls virtual server
cat > "$RADDB/sites-available/tls" << 'TLSCONF'
listen {
    ipaddr = *
    port = 2083
    type = auth+acct
    proto = tcp

    virtual_server = default

    clients = radsec

    limit {
        max_connections = 16
        lifetime = 0
        idle_timeout = 30
    }

    tls {
        private_key_file = ${certdir}/server.key
        certificate_file = ${certdir}/server.pem
        ca_file = ${certdir}/ca.pem
        dh_file = ${certdir}/dh

        fragment_size = 8192
        ca_path = ${cadir}

        cipher_list = "DEFAULT"

        require_client_cert = yes
    }
}

clients radsec {
    client openwrt-nas {
        ipaddr = 89.169.190.204
        proto = tls
        secret = radsec
        virtual_server = default
    }
}
TLSCONF

# Включаем tls virtual server
ln -sf "$RADDB/sites-available/tls" "$RADDB/sites-enabled/tls"

# ============================================
# 5. Добавление клиента VM3 для UDP-тестов
# ============================================
log_info "Добавление клиента VM3 (194.87.118.63)..."
if ! grep -q "vm3-client" "$RADDB/clients.conf" 2>/dev/null; then
    cat >> "$RADDB/clients.conf" << 'CLIENTCONF'

client vm3-client {
    ipaddr = 194.87.118.63
    secret = testing123
}
CLIENTCONF
fi

# ============================================
# 6. Добавление тестового пользователя
# ============================================
log_info "Добавление тестового пользователя..."
grep -q "^testuser " "$RADDB/users" 2>/dev/null || \
    echo 'testuser Cleartext-Password := "testpass123"' >> "$RADDB/users"

# ============================================
# 6. Настройка EAP (для Wi-Fi клиентов)
# ============================================
log_info "Настройка модуля EAP..."

# Создаем резервную копию (вне mods-enabled чтобы не загружалась дважды)
mkdir -p "$RADDB/backup"
cp "$RADDB/mods-enabled/eap" "$RADDB/backup/eap.bak.$(date +%Y%m%d_%H%M%S)" 2>/dev/null || true

# Обновляем пути к сертификатам в EAP
sed -i 's|private_key_file = .*|private_key_file = ${certdir}/server.key|' \
    "$RADDB/mods-enabled/eap"
sed -i 's|certificate_file = .*|certificate_file = ${certdir}/server.pem|' \
    "$RADDB/mods-enabled/eap"
sed -i 's|ca_file = .*|ca_file = ${certdir}/ca.pem|' \
    "$RADDB/mods-enabled/eap"
sed -i 's|dh_file = .*|dh_file = ${certdir}/dh|' \
    "$RADDB/mods-enabled/eap"

# ============================================
# 7. Открытие портов в firewall
# ============================================
log_info "Настройка firewall..."
if command -v ufw &> /dev/null; then
    ufw allow 2083/tcp comment "RadSec" 2>/dev/null || true
    ufw allow 1812/udp comment "RADIUS Auth" 2>/dev/null || true
    ufw allow 1813/udp comment "RADIUS Acct" 2>/dev/null || true
else
    log_warn "UFW не установлен, пропускаю настройку firewall"
fi

# ============================================
# 8. Проверка конфигурации и запуск FreeRADIUS
# ============================================
log_info "Проверка конфигурации FreeRADIUS..."
if freeradius -C; then
    log_info "Конфигурация корректна"
else
    log_error "Ошибка в конфигурации FreeRADIUS!"
    exit 1
fi

log_info "Запуск FreeRADIUS..."
systemctl enable freeradius
systemctl start freeradius

# Проверка статуса
sleep 2
if systemctl is-active --quiet freeradius; then
    log_info "FreeRADIUS успешно запущен"
else
    log_error "Ошибка запуска FreeRADIUS!"
    systemctl status freeradius
    exit 1
fi

# ============================================
# 9. Вывод итоговой информации
# ============================================
echo ""
log_info "=== [VM1] Настройка FreeRADIUS завершена ==="
echo ""
echo "Для отладки запустите:"
echo "  sudo systemctl stop freeradius"
echo "  sudo freeradius -fxxl /dev/stdout"
echo ""
echo "Локальная проверка:"
echo "  echo 'User-Name = testuser, User-Password = testpass123' | radclient 127.0.0.1 auth testing123"
echo ""
echo -e "${YELLOW}ВАЖНО: скопируйте на OpenWRT (VM2) следующие файлы:${NC}"
echo "  scp $CERT_DIR/ca.pem root@89.169.190.204:/etc/radsecproxy/certs/"
echo "  scp $CERT_DIR/client.pem root@89.169.190.204:/etc/radsecproxy/certs/"
echo "  scp $CERT_DIR/client.key root@89.169.190.204:/etc/radsecproxy/certs/"
echo ""
echo -e "${YELLOW}ВАЖНО: скопируйте CA-сертификат на клиента (VM3):${NC}"
echo "  scp $CERT_DIR/ca.pem user@194.87.118.63:/etc/ssl/radsec/"
