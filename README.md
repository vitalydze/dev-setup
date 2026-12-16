# dev-setup


## Настройка продакшн сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-live-vps.sh && sudo bash setup-live-vps.sh
```

Скрипт настраивает UFW и автоматические обновления, устанавливает Caddy как системный сервис и подключает `/etc/caddy/sites/*.caddy`. Let’s Encrypt обслуживает домены, когда для них добавлены маршруты. HTTPS и HTTP открываются на TCP 443 и 80. Для каждого сайта направьте DNS на VPS.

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

На новом VPS скрипт создаёт системный файл подкачки `/swapfile` размером 2 ГиБ. Существующий `/swapfile` или прежний `/swap-hermes` сохраняет свой размер и имя.

После установки Hermes скрипт добавляет раздел «Память» в `SOUL.md` пользователя `agent`. Если раздел уже есть, скрипт оставляет его без изменений. После авторизации в Notion агент ищет оглавление по названию Strata и просит ссылку, если точных совпадений нет или их несколько.

Скрипт устанавливает Docker и Docker Compose, включает автозапуск Docker и проверяет доступ от имени `agent`. Пользователь может запускать тесты без `sudo`. Членство в группе `docker` фактически даёт права root на dev VPS.

Если при повторном запуске скрипта `agent` впервые получил доступ к Docker, заново войдите в открытые SSH-сеансы этого пользователя и перезапустите уже работающие процессы Hermes. Для пользовательских служб systemd может потребоваться перезагрузка VPS.

### SSH-доступ с dev VPS на live VPS

`setup-live-vps.sh` создаёт пользователя `caddie` и файл `/home/caddie/.ssh/authorized_keys`. Выполните в Bash на dev VPS от `root` команду, которую напечатает скрипт. Она читает публичный SSH-ключ пользователя `agent`, под которым работает Hermes, и добавляет его в `authorized_keys` пользователя `caddie` через административный вход `root@live.vps`.

```bash
agent_key=$(runuser -u agent -- sh -c 'cat "$HOME/.ssh/id_ed25519.pub"') &&
  [[ -n $agent_key ]] &&
  ssh root@live.vps 'runuser -u caddie -- tee -a "/home/caddie/.ssh/authorized_keys" >/dev/null' <<< "$agent_key"
```

### Приватные образы GHCR

При первом входе и повторной настройке скрипт проверяет права GitHub CLI на изменение Projects (`project`) и чтение пакетов (`read:packages`). Аккаунту также нужен доступ к самому пакету.

На существующем VPS выполните от имени `agent` для обновления прав без повторного запуска мастера и входа Docker в GHCR:

```bash
gh auth refresh --hostname github.com --scopes read:packages
gh auth token --hostname github.com | docker login ghcr.io -u "$(gh api --hostname github.com user --jq .login)" --password-stdin
```

После входа через мастер для авторизации Docker достаточно второй команды. Без хранилища учётных данных Docker сохраняет токен в `~/.docker/config.json` без шифрования.
