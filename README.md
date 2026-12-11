# dev-setup


## Настройка продакшн сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-live-vps.sh && sudo bash setup-live-vps.sh
```

Скрипт настраивает SSH по ключам, UFW и автоматические обновления, устанавливает Caddy как системный сервис и подключает `/etc/caddy/sites/*.caddy`. Let’s Encrypt обслуживает домены, когда для них добавлены маршруты. HTTPS и HTTP открываются на TCP 443 и 80. Для каждого сайта направьте DNS на VPS.

При запуске через `sudo` у текущего администратора должен быть публичный ключ в `~/.ssh/authorized_keys`. Если запускаете напрямую из провайдерской учётки `root`, скрипт создаст администратора `live-admin` и запросит его публичный ключ. Можно передать его заранее в `LIVE_ADMIN_PUBLIC_KEY`. Оставьте исходный терминал открытым и проверьте вход нового администратора в отдельной сессии.

На чистом VPS после сетапа обновите SSH-реквизиты GitHub Environment `prod` по выводу скрипта. Дальше запускайте workflow каждого приложения.

### Маршруты Caddy

Сетап создаёт `/etc/caddy/sites/routes.caddy` с закомментированным примером. Чтобы добавить первый маршрут, раскомментируйте весь блок, укажите свой домен и порт приложения, затем проверьте и примените конфигурацию.

```sh
sudoedit /etc/caddy/sites/routes.caddy
sudo -u caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile &&
  sudo systemctl reload caddy
```

Дальше редактируйте `routes.caddy` и применяйте конфигурацию теми же командами проверки и перезагрузки. Можно держать по одному `.caddy`-файлу на сайт.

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
