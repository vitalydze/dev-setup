# dev-setup


## Настройка продакшн сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-live-vps.sh && sudo bash setup-live-vps.sh
```

Скрипт настраивает SSH по ключам, UFW и автоматические обновления, устанавливает Caddy как системный сервис и подключает `/etc/caddy/sites/*.caddy`. Let’s Encrypt обслуживает домены, когда для них добавлены маршруты. Workflow каждого приложения устанавливает свой файл маршрута через `install-caddy-site`. Скрипт проверяет общий конфиг и перезагружает Caddy при изменении маршрута. HTTPS и HTTP открываются на TCP 443 и 80. Для каждого сайта направьте DNS на VPS.

При запуске через `sudo` у текущего администратора должен быть публичный ключ в `~/.ssh/authorized_keys`. Если запускаете напрямую из провайдерской учётки `root`, скрипт создаст администратора `live-admin` и запросит его публичный ключ. Можно передать его заранее в `LIVE_ADMIN_PUBLIC_KEY`. Оставьте исходный терминал открытым и проверьте вход нового администратора в отдельной сессии.

На чистом VPS после сетапа обновите SSH-реквизиты GitHub Environment `prod` по выводу скрипта. Дальше запускайте workflow каждого приложения.

## Настройка агентского сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-agent-vps.sh && sudo bash setup-agent-vps.sh
```

### Настройка ssh доступа к live.vps с dev.vps

Скопируй публичный ключ пользователя `agent` с dev VPS:

```bash
sudo -iu agent cat /home/agent/.ssh/id_ed25519.pub
```

На live VPS запусти `setup-live-vps.sh`, выбери настройку SSH-пользователя `caddie` и вставь эту строку. Проверь подключение с dev VPS. Если `live.vps` там недоступен по имени, используй IP сервера:

```bash
sudo -iu agent ssh caddie@live.vps 'docker ps -a'
```
