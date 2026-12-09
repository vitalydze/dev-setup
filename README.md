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

```bash
ssh root@live.vps 'runuser -u caddie -- tee -a /home/caddie/.ssh/authorized_keys >/dev/null' < /root/.ssh/id_ed25519.pub
```

Проверка с агентского VPS:

```bash
ssh caddie@live.vps 'docker ps -a'
```
