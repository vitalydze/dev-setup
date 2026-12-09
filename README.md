# dev-setup


## Настройка продакшн сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-live-vps.sh && sudo bash setup-live-vps.sh
```

### SSH-доступ агента к live VPS

Запусти `setup-agent-vps.sh` на dev VPS и выведи публичный ключ:

```bash
sudo cat /root/.ssh/id_ed25519.pub
```

На live VPS запусти `setup-live-vps.sh`, согласись настроить SSH-пользователя, оставь имя `caddie` и вставь эту строку. Затем проверь подключение с dev VPS. Если имя `live.vps` там недоступно, подставь IP сервера:

```bash
sudo ssh -i /root/.ssh/id_ed25519 caddie@live.vps 'docker ps -a'
```

## Настройка агентского сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-agent-vps.sh && sudo bash setup-agent-vps.sh
```
