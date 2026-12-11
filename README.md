# dev-setup


## Настройка продакшн сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-live-vps.sh && sudo bash setup-live-vps.sh
```

Скрипт настраивает UFW и автоматические обновления, устанавливает Caddy как системный сервис и подключает `/etc/caddy/sites/*.caddy`. Let’s Encrypt обслуживает домены, когда для них добавлены маршруты. HTTPS и HTTP открываются на TCP 443 и 80. Для каждого сайта направьте DNS на VPS.

Если запустить скрипт через `sudo` из учётной записи администратора с ключом в `~/.ssh/authorized_keys`, скрипт разрешит вход по ключам и отключит вход по паролю и по SSH под `root`. При прямом запуске от `root` или если у текущего администратора нет ключа либо доступа к `sudo`, скрипт сохраняет действующие настройки SSH.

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

На live VPS запусти `setup-live-vps.sh` и выбери создание пользователя для агента (по умолчанию `caddie`). Добавь скопированный ключ отдельной строкой через `sudoedit /home/caddie/.ssh/authorized_keys`. Если выбрал другое имя, подставь его в путь и в команду проверки. Проверь подключение с dev VPS. Если `live.vps` там недоступен по имени, используй IP сервера:

```bash
sudo -iu agent ssh caddie@live.vps 'docker ps -a'
```
