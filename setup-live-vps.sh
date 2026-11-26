#!/usr/bin/env bash
# Подготовка live.vps для деплоя Selvie через GitHub Actions.
# Запуск на Ubuntu 22.04, 24.04 или 26.04: sudo bash setup-live-vps.sh
set -euo pipefail

setup_key() {
    local key=$1
    if [[ ! -e $key ]]; then
        ssh-keygen -q -t ed25519 -N '' -C github-actions-live -f "$key"
    fi
    ssh-keygen -y -P '' -f "$key"
}

authorize_key() {
    local file=$1 public=$2
    umask 077
    touch "$file"
    chmod 600 "$file"
    grep -qxF -- "$public" "$file" || printf '\n%s\n' "$public" >> "$file"
}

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
    apt-get install -y --no-install-recommends openssh-server ca-certificates ufw
    ufw default deny incoming
    ufw allow 22,443/tcp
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
    cat <<EOF
Готово. В vitalydze/selvie → Settings → Environments → prod укажите:
  Variables: PROD_SSH_HOST — адрес live.vps, PROD_SSH_PORT — его SSH-порт, PROD_SSH_USER — github.
  Secret: PROD_SSH_KEY — весь вывод команды sudo cat $key_dir/deploy_key
Затем запустите Actions → Deploy to production → Run workflow.
EOF
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main
fi
