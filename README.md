# Аутентификация на Radius-сервере по сертификатам 

### Для тестирования были созданы 3 машины

- 5.129.200.169 \
Тег: VM1 \
Роль: Radius-сервер \
OC: Ubuntu 24.04.3 LTS \
Установленное ПО: FreeRADIUS

- 89.169.190.204 \
Тег: VM2 \
Роль: Точка доступа/OpenWRT-сервер \
OC: OpenWRT 22.03.5

- 194.87.118.63 \
Тег: VM3 \
Роль: Клиент для подключения к OpenWRT \
OC: Ubuntu 24.04.3 LTS

### Шаг #1
На машине VM1 исполняем скрипт 01-freeradius-server-setup.sh

Копируем сертификаты с VM1 на VM2 \
`
scp /etc/freeradius/3.0/certs/ca.pem root@89.169.190.204:/etc/radsecproxy/certs/ &&
scp /etc/freeradius/3.0/certs/client.pem root@89.169.190.204:/etc/radsecproxy/certs/ &&
scp /etc/freeradius/3.0/certs/client.key root@89.169.190.204:/etc/radsecproxy/certs/
`

Копируем сертификаты с VM1 на VM3 \
`
scp /etc/freeradius/3.0/certs/ca.pem user@192.168.1.100:/etc/ssl/radsec/ &&
scp /etc/freeradius/3.0/certs/ca.pem user@192.168.1.100:/etc/ssl/radsec/
`

### Шаг #2
На машине VM2 исполняем скрипт 02-openwrt-nas-setup.sh

Проверяем установку OpenWRT и подключение к Radius:
`nc -zv 5.129.200.169 2083`

Вывод:

```
BusyBox v1.35.0 (2023-04-27 20:28:15 UTC) multi-call binary.

Usage: nc [IPADDR PORT]

Open a pipe to IP:PORT
```

Данный вывод символизирует об успешно завершении шага

### Шаг #3
На машине VM3 исполняем скрипт 03-ubuntu-client-setup.sh


### ТЕСТИРОВАНИЕ

05-test-full-chain-client.sh