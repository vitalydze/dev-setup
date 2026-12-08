# dev-setup


## Настройка продакшн сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-live-vps.sh && sudo bash setup-live-vps.sh
```

```
sudo bash setup-live-vps.sh
```

### SSH-доступ агента к live VPS

При запуске `sudo bash setup-live-vps.sh` ответь `y` на вопрос о создании пользователя для агента. На вопрос об имени нажми Enter, чтобы оставить `caddie`. Установщик добавит пользователя в `docker` и `systemd-journal`. Группа `docker` даёт права уровня root на live VPS.

На агентском VPS под `root` выполни одну команду. Нужен уже настроенный SSH-доступ к `root@live.vps`. Подставь адрес live VPS и путь к публичному ключу, который хочешь добавить:

```bash
ssh-copy-id -f -i /root/.ssh/id_ed25519.pub -t /home/caddie/.ssh/authorized_keys root@live.vps
```

На Ubuntu 22.04 у `ssh-copy-id` нет опции `-t`. С такого VPS под `root` используй:

```bash
ssh root@live.vps 'runuser -u caddie -- tee -a /home/caddie/.ssh/authorized_keys >/dev/null' < /root/.ssh/id_ed25519.pub
```

Проверка с агентского VPS:

```bash
ssh caddie@live.vps 'docker ps -a'
```

## Настройка агентского сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-agent-vps.sh && sudo bash setup-agent-vps.sh
```
