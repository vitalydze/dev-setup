#!/usr/bin/env bash
# Подготовка live.vps для деплоя через GitHub Actions и доступа агента.
# Ubuntu 22.04, 24.04 или 26.04: sudo bash setup-live-vps.sh
set -euo pipefail

setup_key() {
    local key=$1
    if [[ ! -e $key ]]; then
        ssh-keygen -q -t ed25519 -N '' -C github-actions-live -f "$key"
    fi
    ssh-keygen -y -P '' -f "$key"
}

authorize_key() {
    local file=$1 public=$2 type blob
    read -r type blob _ <<< "$public"
    umask 077
    touch "$file"
    chmod 600 "$file"
    awk -v type="$type" -v blob="$blob" '
        !/^[[:space:]]*#/ {
            for (i = 1; i < NF; i++) {
                if ($i == type && $(i + 1) == blob) found = 1
            }
        }
        END { exit !found }
    ' "$file" || printf '\n%s\n' "$public" >> "$file"
}

setup_caddy() (
    local config=/etc/caddy/Caddyfile marker='# managed by setup-live-vps.sh'
    local repo=https://dl.cloudsmith.io/public/caddy/stable
    local keyring=/etc/apt/keyrings/caddy-stable.gpg source=/etc/apt/sources.list.d/caddy-stable.list
    local tmp_dir routes=/etc/caddy/sites/routes.caddy

    if [[ -e $config ]] && ! grep -Fxq "$marker" "$config"; then
        echo "Найден существующий $config без отметки setup-live-vps.sh. Конфигурация сохранена." >&2
        exit 1
    fi

    install -d -m 0755 /etc/apt/keyrings /etc/caddy/sites
    if [[ ! -s $keyring || ! -s $source ]]; then
        tmp_dir=$(mktemp -d)
        trap 'rm -rf -- "$tmp_dir"' EXIT
        curl -fsSL "$repo/gpg.key" -o "$tmp_dir/caddy.asc"
        gpg --batch --dearmor -o "$tmp_dir/caddy.gpg" "$tmp_dir/caddy.asc"
        install -m 0644 "$tmp_dir/caddy.gpg" "$keyring"
        printf 'deb [signed-by=%s] %s/deb/debian any-version main\n' "$keyring" "$repo" > "$source"
    fi

    # Пакет может запустить Caddy при установке. Сразу задаём конфиг без публичного сайта.
    if [[ ! -e $config ]]; then
        cat <<EOF | install -m 0644 /dev/stdin "$config"
$marker
{
	admin 127.0.0.1:2019
	acme_ca https://acme-v02.api.letsencrypt.org/directory
}

import sites/*.caddy
EOF
    fi

    if [[ ! -e $routes ]]; then
        cat <<'EOF' | install -m 0644 /dev/stdin "$routes"
# Раскомментируйте весь блок и замените домен и порт.
# example.com {
#	reverse_proxy 127.0.0.1:8080
# }
EOF
    fi

    apt-get update
    apt-get -o Dpkg::Options::=--force-confold install -y --no-install-recommends caddy
    cat > /etc/apt/apt.conf.d/52-live-vps-caddy <<'EOF'
Unattended-Upgrade::Origins-Pattern:: "site=dl.cloudsmith.io,origin=cloudsmith/caddy/stable";
EOF
    cat > /etc/apt/apt.conf.d/52-live-vps-periodic <<'EOF'
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
EOF
    systemctl enable --now apt-daily.timer apt-daily-upgrade.timer
    runuser -u caddy -- caddy validate --config "$config" --adapter caddyfile
    systemctl enable --now caddy
)

main() {
    if (( EUID != 0 )); then
        echo 'Запустите через sudo bash setup-live-vps.sh' >&2
        exit 1
    fi
    source /etc/os-release
    if [[ $ID != ubuntu || ! $VERSION_ID =~ ^(22|24|26)\.04$ ]]; then
        echo 'Поддерживается Ubuntu 22.04, 24.04 и 26.04.' >&2
        exit 1
    fi
    exec 9>/run/setup-live-vps.lock
    flock 9
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y --no-install-recommends openssh-server sudo ca-certificates curl gpg ufw unattended-upgrades nano
    ufw default deny incoming
    ufw allow 22,443/tcp
    ufw allow 80/tcp
    ufw --force enable
    if ! command -v docker >/dev/null; then
        apt-get install -y --no-install-recommends docker.io
    fi
    if ! docker compose version >/dev/null 2>&1; then
        if dpkg-query -W -f='${Status}' docker-ce-cli 2>/dev/null | grep -qx 'install ok installed'; then
            apt-get install -y docker-compose-plugin
        else
            apt-get install -y docker-compose-v2
        fi
    fi
    systemctl enable --now docker
    systemctl start ssh
    if ! id github >/dev/null 2>&1; then
        useradd --create-home --user-group --shell /bin/bash github
    fi
    usermod -aG docker github
    install -d -m 0750 -o github -g "$(id -gn github)" /srv/deploy

    # Приватный ключ хранится в каталоге root. authorized_keys правит сам github.
    local key_dir=/root/.ssh/live-vps
    install -d -m 0700 "$key_dir"
    local home_dir
    home_dir=$(getent passwd github | cut -d: -f6)
    runuser -u github -- install -d -m 0700 "$home_dir/.ssh"
    local public
    public=$(setup_key "$key_dir/deploy_key")
    runuser -u github -- bash -c "$(declare -f authorize_key); authorize_key \"\$1\" \"\$2\"" bash "$home_dir/.ssh/authorized_keys" "$public"
    runuser -u github -- docker info >/dev/null
    runuser -u github -- docker compose version
    runuser -u github -- test -w /srv/deploy

    setup_caddy

    if ! id caddie >/dev/null 2>&1; then
        useradd --create-home --home-dir /home/caddie --user-group --shell /bin/bash caddie
    fi
    if [[ $(id -u caddie) == 0 ]]; then
        echo 'У пользователя caddie не должно быть UID 0.' >&2
        return 1
    fi
    usermod -aG docker,systemd-journal caddie
    local caddie_home
    caddie_home=$(getent passwd caddie | cut -d: -f6)
    runuser -u caddie -- install -d -m 0700 "$caddie_home/.ssh"
    runuser -u caddie -- sh -c 'umask 077; touch "$1" && chmod 0600 "$1"' sh "$caddie_home/.ssh/authorized_keys"
    runuser -u caddie -- docker info >/dev/null
    runuser -u caddie -- docker compose version

    cat <<EOF
Готово. В репозитории приложения → Settings → Environments → prod укажите:
  Variables: PROD_SSH_HOST — адрес live.vps, PROD_SSH_PORT — его SSH-порт, PROD_SSH_USER — github.
  Secret: PROD_SSH_KEY — весь вывод команды sudo cat $key_dir/deploy_key
Маршруты Caddy: /etc/caddy/sites/routes.caddy. Настройте их по инструкции в README.

Чтобы добавить публичный SSH-ключ пользователя agent для доступа Hermes, выполните команду в Bash на dev VPS от root.
agent_key=\$(runuser -u agent -- sh -c 'cat "\$HOME/.ssh/id_ed25519.pub"') &&
  [[ -n \$agent_key ]] &&
  ssh root@live.vps 'runuser -u caddie -- tee -a "$caddie_home/.ssh/authorized_keys" >/dev/null' <<< "\$agent_key"
EOF
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main
fi
