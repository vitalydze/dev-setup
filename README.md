# dev-setup


## Настройка продакшн сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-live-vps.sh && sudo bash setup-live-vps.sh
```

```
sudo bash setup-live-vps.sh
```

### SSH-доступ агента к live VPS

На агентском VPS под пользователем, от которого работает агент, создай отдельный ключ:

```bash
ssh-keygen -t ed25519 -f ~/.ssh/live-vps-caddie -C caddie-live
```

Перенеси файл `live-vps-caddie.pub` на live VPS через свой админский доступ. На live VPS запусти установщик с этим файлом:

```bash
sudo bash setup-live-vps.sh --caddie-key ./live-vps-caddie.pub
```

Установщик создаёт `caddie`, добавляет его в группы `docker` и `systemd-journal` и дописывает ключ к существующим. Его можно запускать повторно. Группа `docker` даёт права уровня root на live VPS.

Проверка с агентского VPS (`live.vps` замени адресом сервера). При первом подключении сверь отпечаток ключа хоста:

```bash
ssh -i ~/.ssh/live-vps-caddie caddie@live.vps 'docker ps -a'
ssh -i ~/.ssh/live-vps-caddie -o BatchMode=yes caddie@live.vps 'journalctl -u docker.service -n 50 --no-pager'
```

## Настройка агентского сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-agent-vps.sh && sudo bash setup-agent-vps.sh
```
