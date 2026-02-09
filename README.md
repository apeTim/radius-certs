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

На машине VM3 исполняем скрипт 04-test-full-chain-client.sh

```
========================================
  Полный тест RadSec цепочки (VM3)
========================================

[STEP] 1. Проверка CA-сертификата...
[OK] CA-сертификат найден: /etc/ssl/radsec/ca.pem
Certificate will not expire
[OK] Сертификат действителен
[STEP] 2. Проверка доступности OpenWRT (89.169.190.204)...
[OK] OpenWRT доступен
[STEP] 3. Проверка доступности FreeRADIUS (5.129.200.169)...
[OK] FreeRADIUS доступен
[STEP] 4. Проверка RadSec порта (TCP/2083) на FreeRADIUS...
[OK] RadSec порт открыт
[STEP] 5. Проверка TLS сертификата FreeRADIUS...
[OK] TLS сертификат сервера валиден

========================================
  Проверка RADIUS аутентификации
========================================

[STEP] 6. Проверка наличия radclient...
[OK] radclient установлен
[STEP] 7. Прямая RADIUS аутентификация на FreeRADIUS (UDP)...
[OK] FreeRADIUS: Access-Accept (аутентификация успешна)
[STEP] 8. RADIUS аутентификация через radsecproxy на OpenWRT (RadSec)...
  Цепочка: клиент -> radsecproxy (UDP) -> RadSec (TLS) -> FreeRADIUS
[OK] RadSec цепочка: Access-Accept (полная цепочка работает!)

========================================
  Негативные тесты
========================================

[STEP] 9. Негативный тест: неверный пароль...
[OK] Неверный пароль отклонён (Access-Reject)
[STEP] 10. Негативный тест: несуществующий пользователь...
[OK] Несуществующий пользователь отклонён (Access-Reject)

========================================
  Результаты теста
========================================

  Пройдено: 10
  Провалено: 0

[OK] Все тесты пройдены! RadSec цепочка работает.

  Клиент -> radsecproxy (UDP) -> RadSec (TLS:2083) -> FreeRADIUS -> Access-Accept

========================================
```