#!/bin/sh
# Исправление конфигурации radsecproxy на VM2 (OpenWRT)
# Добавляет клиента VM3 и слушает на всех интерфейсах

set -e

echo "=== Исправление конфигурации radsecproxy ==="

# Резервная копия
cp /etc/radsecproxy.conf /etc/radsecproxy.conf.bak

cat > /etc/radsecproxy.conf << 'EOF'
ListenUDP *:1812
ListenUDP *:1813

LogLevel 3
LogDestination file:///var/log/radsecproxy.log

tls default {
    CACertificateFile    /etc/radsecproxy/certs/ca.pem
    CertificateFile      /etc/radsecproxy/certs/client.pem
    CertificateKeyFile   /etc/radsecproxy/certs/client.key
}

client localhost {
    type UDP
    host 127.0.0.1
    secret RadiusLocalSecret
}

client vm3 {
    type UDP
    host 194.87.118.63
    secret RadiusLocalSecret
}

server freeradius-radsec {
    type TLS
    host 5.129.200.169
    port 2083
    secret radsec
}

realm * {
    server freeradius-radsec
}
EOF

echo "Конфигурация обновлена"

# Перезапуск radsecproxy
killall radsecproxy 2>/dev/null || true
sleep 1
/etc/init.d/radsecproxy start 2>/dev/null || radsecproxy -f -c /etc/radsecproxy.conf &

sleep 2
if pgrep -f radsecproxy > /dev/null; then
    echo "radsecproxy перезапущен"
else
    echo "ОШИБКА: radsecproxy не запустился"
    exit 1
fi

echo "=== Готово ==="
