# dev-setup


## Настройка продакшн сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-live-vps.sh && sudo bash setup-live-vps.sh
```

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
