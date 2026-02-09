# План реализации RadSec (RADIUS over TLS) — FreeRADIUS + OpenWRT

## Архитектура стенда

```
┌──────────────────┐      Wi-Fi (WPA2-Enterprise)      ┌──────────────────┐
│  VM 3: Ubuntu    │ ◄──────────────────────────────── │  VM 2: OpenWRT   │
│  (Клиент/        │      EAP-PEAP (логин/пароль)      │  (Точка доступа  │
│   Суппликант)    │                                    │   / NAS)         │
│  194.87.118.63   │                                    │  89.169.190.204     │
└──────────────────┘                                    └────────┬─────────┘
                                                                 │
                                                        RadSec (TLS, TCP/2083)
                                                        Сертификаты вместо
                                                        shared secret
                                                                 │
                                                        ┌────────▼─────────┐
                                                        │  VM 1: Ubuntu    │
                                                        │  + FreeRADIUS    │
                                                        │  (RADIUS-сервер) │
                                                        │  5.129.200.169    │
                                                        └──────────────────┘
```

**Сеть:** все три машины в одной подсети `192.168.1.0/24`.

---

## Часть 1. Bash-скрипты

### Скрипт 1 — `01-freeradius-server-setup.sh`
**Выполняется на: VM 1 (Ubuntu + FreeRADIUS)**

Устанавливает FreeRADIUS, генерирует CA и сертификаты, настраивает RadSec.

```bash
#!/bin/bash
set -e

echo "=== [VM1] Установка FreeRADIUS на Ubuntu ==="

# 1. Установка пакетов
apt update
apt install -y freeradius freeradius-utils freeradius-common openssl

# 2. Остановка сервиса перед настройкой
systemctl stop freeradius

# ============================================
# 3. Генерация сертификатов (собственный CA)
# ============================================
CERT_DIR="/etc/freeradius/3.0/certs"
cd "$CERT_DIR"

# --- Создание Root CA ---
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

# Объединяем клиентский сертификат и ключ в один файл (нужен для FreeRADIUS)
cat client.pem client.key > client-combined.pem

# Генерация DH-параметров (может занять время)
openssl dhparam -out dh 2048

# Права доступа
chown -R freerad:freerad "$CERT_DIR"
chmod 640 "$CERT_DIR"/*.key "$CERT_DIR"/*.pem

echo "=== Сертификаты созданы в $CERT_DIR ==="

# ============================================
# 4. Настройка TLS virtual server (RadSec)
# ============================================
RADDB="/etc/freeradius/3.0"

# Включаем tls virtual server
ln -sf "$RADDB/sites-available/tls" "$RADDB/sites-enabled/tls"

# Настраиваем tls virtual server — указываем клиента OpenWRT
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

# ============================================
# 5. Добавление тестового пользователя
# ============================================
# Добавляем пользователя в файл users
grep -q "^testuser " "$RADDB/users" 2>/dev/null || \
    echo 'testuser Cleartext-Password := "testpass123"' >> "$RADDB/users"

# ============================================
# 6. Настройка EAP (для Wi-Fi клиентов)
# ============================================
# EAP уже настроен по умолчанию с PEAP/MSCHAPv2.
# Убедимся, что пути к сертификатам верные в mods-enabled/eap:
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
ufw allow 2083/tcp comment "RadSec" 2>/dev/null || true
ufw allow 1812/udp comment "RADIUS Auth" 2>/dev/null || true
ufw allow 1813/udp comment "RADIUS Acct" 2>/dev/null || true

# ============================================
# 8. Запуск FreeRADIUS
# ============================================
echo "=== Запуск FreeRADIUS ==="
systemctl enable freeradius
systemctl start freeradius

echo ""
echo "=== [VM1] Настройка FreeRADIUS завершена ==="
echo ""
echo "Для отладки запустите: freeradius -fxxl /dev/stdout"
echo ""
echo "ВАЖНО: скопируйте на OpenWRT (VM2) следующие файлы:"
echo "  $CERT_DIR/ca.pem"
echo "  $CERT_DIR/client.pem"
echo "  $CERT_DIR/client.key"
```

---

### Скрипт 2 — `02-openwrt-nas-setup.sh`
**Выполняется на: VM 2 (OpenWRT)**

Настраивает OpenWRT как точку доступа с WPA2-Enterprise и radsecproxy для RadSec-связи с FreeRADIUS.

```bash
#!/bin/sh
set -e

echo "=== [VM2] Настройка OpenWRT как NAS + RadSec клиент ==="

# ============================================
# 1. Установка пакетов
# ============================================
opkg update
opkg install wpad-openssl    # полный wpad с поддержкой Enterprise
opkg install radsecproxy     # RadSec proxy (RADIUS <-> RadSec)
opkg install openssl-util

# Удаляем wpad-basic если есть (конфликтует)
opkg remove wpad-basic-wolfssl 2>/dev/null || true
opkg remove wpad-basic-mbedtls 2>/dev/null || true

# ============================================
# 2. Размещение сертификатов
# ============================================
# ПРЕДВАРИТЕЛЬНО: скопируйте с VM1 файлы ca.pem, client.pem, client.key
# например через scp:
#   scp root@5.129.200.169:/etc/freeradius/3.0/certs/ca.pem /etc/radsecproxy/
#   scp root@5.129.200.169:/etc/freeradius/3.0/certs/client.pem /etc/radsecproxy/
#   scp root@5.129.200.169:/etc/freeradius/3.0/certs/client.key /etc/radsecproxy/

mkdir -p /etc/radsecproxy/certs

echo "ВНИМАНИЕ: Убедитесь, что файлы сертификатов размещены:"
echo "  /etc/radsecproxy/certs/ca.pem"
echo "  /etc/radsecproxy/certs/client.pem"
echo "  /etc/radsecproxy/certs/client.key"

# ============================================
# 3. Настройка radsecproxy
# ============================================
# radsecproxy принимает обычный RADIUS (UDP) от hostapd локально
# и пересылает его на FreeRADIUS по RadSec (TLS/TCP:2083)

cat > /etc/radsecproxy.conf << 'RADSECCONF'
# Слушаем локальный UDP для запросов от hostapd
ListenUDP 127.0.0.1:1812
ListenUDP 127.0.0.1:1813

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

# Удаляем существующий wifi-iface, создаём новый
uci delete wireless.default_radio0 2>/dev/null || true

uci set wireless.radio0.disabled='0'
uci set wireless.radio0.channel='6'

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

uci commit wireless

# ============================================
# 5. Firewall — разрешить RadSec исходящий
# ============================================
# OpenWRT по умолчанию разрешает исходящий трафик, но на всякий случай:
uci add firewall rule
uci set firewall.@rule[-1].name='Allow-RadSec-Out'
uci set firewall.@rule[-1].src='lan'
uci set firewall.@rule[-1].dest='wan'
uci set firewall.@rule[-1].dest_port='2083'
uci set firewall.@rule[-1].proto='tcp'
uci set firewall.@rule[-1].target='ACCEPT'
uci commit firewall

# ============================================
# 6. Запуск сервисов
# ============================================
# Включаем и запускаем radsecproxy
/etc/init.d/radsecproxy enable 2>/dev/null || true
/etc/init.d/radsecproxy start 2>/dev/null || radsecproxy -f -c /etc/radsecproxy.conf &

# Перезапуск Wi-Fi
wifi down
wifi up

# Перезапуск firewall
/etc/init.d/firewall restart

echo ""
echo "=== [VM2] Настройка OpenWRT завершена ==="
echo ""
echo "SSID: RadSec-Lab"
echo "Encryption: WPA2-Enterprise"
echo "RADIUS: через radsecproxy -> RadSec -> FreeRADIUS (5.129.200.169)"
echo ""
echo "Для отладки radsecproxy: radsecproxy -f -d 5 -c /etc/radsecproxy.conf"
```

---

### Скрипт 3 — `03-ubuntu-client-setup.sh`
**Выполняется на: VM 3 (Ubuntu — клиент)**

Устанавливает необходимые пакеты и готовит конфигурацию для подключения к WPA2-Enterprise.

```bash
#!/bin/bash
set -e

echo "=== [VM3] Настройка Ubuntu-клиента ==="

# 1. Установка пакетов
apt update
apt install -y wpasupplicant freeradius-utils network-manager

# 2. Копирование CA-сертификата
# ПРЕДВАРИТЕЛЬНО: скопируйте с VM1:
#   scp root@5.129.200.169:/etc/freeradius/3.0/certs/ca.pem /etc/ssl/radsec/
mkdir -p /etc/ssl/radsec

echo "ВНИМАНИЕ: Убедитесь, что CA-сертификат размещён:"
echo "  /etc/ssl/radsec/ca.pem"

# 3. Конфигурация wpa_supplicant для WPA2-Enterprise (PEAP)
cat > /etc/wpa_supplicant/wpa_supplicant-wlan0.conf << 'WPACONF'
network={
    ssid="RadSec-Lab"
    key_mgmt=WPA-EAP
    eap=PEAP
    identity="testuser"
    password="testpass123"
    ca_cert="/etc/ssl/radsec/ca.pem"
    phase2="auth=MSCHAPV2"
}
WPACONF

echo ""
echo "=== [VM3] Настройка клиента завершена ==="
echo ""
echo "Подключение к Wi-Fi:"
echo "  nmcli con add type wifi ifname wlan0 con-name RadSec-Lab ssid RadSec-Lab \\"
echo "    wifi-sec.key-mgmt wpa-eap 802-1x.eap peap 802-1x.identity testuser \\"
echo "    802-1x.password testpass123 802-1x.ca-cert /etc/ssl/radsec/ca.pem \\"
echo "    802-1x.phase2-auth mschapv2"
echo ""
echo "Или вручную: wpa_supplicant -i wlan0 -c /etc/wpa_supplicant/wpa_supplicant-wlan0.conf"
```

---

## Часть 2. Порядок исполнения

| Шаг | Машина | Действие |
|-----|--------|----------|
| 1 | VM1 (Ubuntu + FreeRADIUS) | `sudo bash 01-freeradius-server-setup.sh` |
| 2 | VM1 | Проверить: `sudo freeradius -fxxl /dev/stdout` — убедиться, что слушает TCP/2083 |
| 3 | VM1 | Проверить локально: `echo "User-Name = testuser" \| radclient 127.0.0.1 auth testing123` |
| 4 | VM1 → VM2 | Скопировать сертификаты через scp: `ca.pem`, `client.pem`, `client.key` |
| 5 | VM2 (OpenWRT) | `sh 02-openwrt-nas-setup.sh` |
| 6 | VM2 | Проверить radsecproxy: `radsecproxy -f -d 5 -c /etc/radsecproxy.conf` |
| 7 | VM1 → VM3 | Скопировать `ca.pem` на клиента |
| 8 | VM3 (Ubuntu клиент) | `sudo bash 03-ubuntu-client-setup.sh` |
| 9 | VM3 | Подключиться к Wi-Fi `RadSec-Lab` |

---

## Часть 3. План тестирования (с машины Ubuntu-клиент)

### Тест 1: Проверка связности сети

```bash
# С VM3 проверяем, что видим обе машины
ping -c 3 5.129.200.169    # FreeRADIUS сервер
ping -c 3 89.169.190.204     # OpenWRT
```

**Ожидаемый результат:** оба хоста отвечают.

---

### Тест 2: Проверка RadSec порта

```bash
# С VM3 (или VM2) проверяем, что порт RadSec открыт на FreeRADIUS
nc -zv 5.129.200.169 2083
```

**Ожидаемый результат:** `Connection to 5.129.200.169 2083 port [tcp/*] succeeded!`

---

### Тест 3: Проверка TLS-соединения вручную

```bash
# С VM2 (OpenWRT) или VM3 проверяем TLS handshake:
openssl s_client -connect 5.129.200.169:2083 \
    -cert /etc/radsecproxy/certs/client.pem \
    -key /etc/radsecproxy/certs/client.key \
    -CAfile /etc/radsecproxy/certs/ca.pem
```

**Ожидаемый результат:** TLS handshake успешен, `Verify return code: 0 (ok)`.

---

### Тест 4: Прямой RADIUS-тест через radclient (UDP, минуя RadSec)

```bash
# С VM1 — локальный тест, что FreeRADIUS вообще работает
echo "User-Name = testuser, User-Password = testpass123" | \
    radclient 127.0.0.1 auth testing123
```

**Ожидаемый результат:** `Received Access-Accept`.

---

### Тест 5: RADIUS через radsecproxy (RadSec)

```bash
# С VM2 (OpenWRT) — отправляем запрос через radsecproxy
echo "User-Name = testuser, User-Password = testpass123" | \
    radclient 127.0.0.1 auth RadiusLocalSecret
```

**Ожидаемый результат:** запрос уходит в radsecproxy → по TLS на FreeRADIUS → `Access-Accept`.

Параллельно на VM1 в debug-режиме (`freeradius -fxxl /dev/stdout`) вы должны увидеть:
- входящее TLS-соединение
- обработку Access-Request
- отправку Access-Accept

---

### Тест 6: Подключение по Wi-Fi (полный флоу)

**Вариант A — через NetworkManager (графический или CLI):**

```bash
nmcli con add type wifi ifname wlan0 con-name "RadSec-Lab" ssid "RadSec-Lab" \
    wifi-sec.key-mgmt wpa-eap \
    802-1x.eap peap \
    802-1x.identity testuser \
    802-1x.password testpass123 \
    802-1x.ca-cert /etc/ssl/radsec/ca.pem \
    802-1x.phase2-auth mschapv2

nmcli con up "RadSec-Lab"
```

**Вариант B — через wpa_supplicant:**

```bash
sudo wpa_supplicant -i wlan0 -c /etc/wpa_supplicant/wpa_supplicant-wlan0.conf -d
```

**Ожидаемый результат:**
- В логе wpa_supplicant: `EAP-PEAP: Phase 2 completed` и `CTRL-EVENT-CONNECTED`
- В debug FreeRADIUS: видно входящий RadSec-запрос, EAP-PEAP обмен, `Access-Accept`
- `ip addr show wlan0` показывает полученный IP-адрес
- `ping 89.169.190.204` работает

---

### Тест 7: Негативный тест — неверные учётные данные

```bash
nmcli con add type wifi ifname wlan0 con-name "RadSec-Bad" ssid "RadSec-Lab" \
    wifi-sec.key-mgmt wpa-eap \
    802-1x.eap peap \
    802-1x.identity wronguser \
    802-1x.password wrongpass \
    802-1x.ca-cert /etc/ssl/radsec/ca.pem \
    802-1x.phase2-auth mschapv2

nmcli con up "RadSec-Bad"
```

**Ожидаемый результат:** подключение отклонено, `Access-Reject` в логах FreeRADIUS.

---

### Тест 8: Негативный тест — недоверенный сертификат

Временно подменяем `client.pem` на radsecproxy самоподписанным сертификатом от другого CA.

```bash
# На VM2 (OpenWRT):
# Сохраняем оригинал
cp /etc/radsecproxy/certs/client.pem /etc/radsecproxy/certs/client.pem.bak

# Генерируем "чужой" сертификат
openssl req -x509 -newkey rsa:2048 -keyout /tmp/fake.key -out /tmp/fake.pem \
    -days 30 -nodes -subj "/CN=FakeClient"

# Подставляем
cp /tmp/fake.pem /etc/radsecproxy/certs/client.pem
cp /tmp/fake.key /etc/radsecproxy/certs/client.key

# Перезапуск radsecproxy
/etc/init.d/radsecproxy restart
```

**Ожидаемый результат:** TLS handshake отклонён, FreeRADIUS не принимает соединение. Это подтверждает, что аутентификация работает именно по сертификатам.

```bash
# Восстановление:
cp /etc/radsecproxy/certs/client.pem.bak /etc/radsecproxy/certs/client.pem
# ... и восстановить client.key аналогично
/etc/init.d/radsecproxy restart
```

---

### Тест 9: Захват трафика (доказательство TLS)

```bash
# На VM1 или VM2 — запускаем tcpdump
sudo tcpdump -i any port 2083 -w /tmp/radsec-capture.pcap &

# Выполняем подключение Wi-Fi с VM3
# ... (тест 6)

# Останавливаем захват
sudo kill %1

# Анализ в Wireshark или tshark:
tshark -r /tmp/radsec-capture.pcap -Y "tls"
```

**Ожидаемый результат:** видно TLS-хэндшейк (ClientHello, ServerHello, Certificate, ...), но содержимое RADIUS-пакетов зашифровано — в отличие от обычного RADIUS/UDP, где всё видно в открытом виде.

---

## Краткая сводка: что доказывают тесты

| Тест | Что проверяет |
|------|---------------|
| 1-2 | Базовая связность и доступность RadSec порта |
| 3 | TLS handshake работает с нашими сертификатами |
| 4 | FreeRADIUS корректно аутентифицирует пользователей |
| 5 | radsecproxy корректно проксирует через RadSec |
| 6 | Полный флоу: Wi-Fi клиент → OpenWRT → RadSec → FreeRADIUS |
| 7 | Неверные credentials отклоняются |
| 8 | Недоверенный сертификат отклоняется (главная суть задания!) |
| 9 | Трафик между OpenWRT и FreeRADIUS зашифрован TLS |
