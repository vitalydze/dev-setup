# dev-setup


## Настройка продакшн сервера

```
curl -fsSLO https://raw.githubusercontent.com/vitalydze/dev-setup/main/setup-live-vps.sh && sudo bash setup-live-vps.sh
```

### SSH-доступ агента к live VPS

Попробовать так на современной убунту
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
