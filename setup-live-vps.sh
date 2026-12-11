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

setup_ssh() (
    local admin=${SUDO_USER:-root} public=${LIVE_ADMIN_PUBLIC_KEY:-} home_dir
    local config=/etc/ssh/sshd_config.d/00-live-vps.conf candidate previous='' user effective

    if [[ $admin == root ]]; then
        admin=live-admin
        if [[ ! -s /etc/sudoers.d/90-live-admin ]]; then
            if [[ -z $public ]]; then
                read -r -p 'Публичный SSH-ключ для live-admin: ' public || exit 1
            fi
            if [[ ! $public =~ ^(ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp(256|384|521))[[:blank:]] || $public == *$'\n'* ]] ||
                ! ssh-keygen -l -f - <<< "$public" >/dev/null 2>&1; then
                echo 'Нужен корректный публичный SSH-ключ администратора.' >&2
                exit 1
            fi
            if ! id "$admin" >/dev/null 2>&1; then
                useradd --create-home --user-group --shell /bin/bash "$admin"
            fi
            home_dir=$(getent passwd "$admin" | cut -d: -f6)
            install -d -m 0700 -o "$admin" -g "$(id -gn "$admin")" "$home_dir/.ssh"
            runuser -u "$admin" -- bash -c "$(declare -f authorize_key); authorize_key \"\$1\" \"\$2\"" bash "$home_dir/.ssh/authorized_keys" "$public"
            printf '%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$admin" |
                install -m 0440 /dev/stdin /etc/sudoers.d/90-live-admin
        fi
    fi

    home_dir=$(getent passwd "$admin" | cut -d: -f6)
    if [[ -z $home_dir ]] ||
        ! runuser -u "$admin" -- ssh-keygen -l -f "$home_dir/.ssh/authorized_keys" >/dev/null 2>&1 ||
        ! sudo -l -U "$admin" -- /usr/bin/true >/dev/null 2>&1; then
        echo "Для отключения входа root нужен SSH-ключ и sudo у пользователя $admin." >&2
        exit 1
    fi

    candidate=$(mktemp /etc/ssh/sshd_config.d/.live-vps.XXXXXX)
    trap 'rm -f -- "$candidate" "${previous:-}"' EXIT
    cat > "$candidate" <<'EOF'
PubkeyAuthentication yes
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
EOF
    chmod 0644 "$candidate"
    if [[ -e $config ]]; then
        previous=$(mktemp /etc/ssh/sshd_config.d/.live-vps.previous.XXXXXX)
        cp -p -- "$config" "$previous"
    fi
    mv -T -- "$candidate" "$config"

    for user in "$admin" github root; do
        if effective=$(/usr/sbin/sshd -T -C "user=$user,host=localhost,addr=127.0.0.1") &&
            grep -Fxq 'authenticationmethods publickey' <<< "$effective" &&
            grep -Fxq 'passwordauthentication no' <<< "$effective" &&
            grep -Fxq 'kbdinteractiveauthentication no' <<< "$effective" &&
            grep -Fxq 'pubkeyauthentication yes' <<< "$effective" &&
            grep -Fxq 'permitrootlogin no' <<< "$effective"; then
            continue
        fi
        if [[ -n $previous ]]; then mv -T -- "$previous" "$config"; else rm -f -- "$config"; fi
        echo "Не удалось подтвердить настройки sshd для $user. Исходный конфиг восстановлен." >&2
        exit 1
    done

    if ! /usr/sbin/sshd -t || ! systemctl reload ssh; then
        if [[ -n $previous ]]; then mv -T -- "$previous" "$config"; else rm -f -- "$config"; fi
        echo 'Не удалось применить настройки sshd. Исходный конфиг восстановлен.' >&2
        exit 1
    fi
    echo "Администрирование по SSH: $admin. Проверьте вход в новой сессии."
)

setup_caddy() (
    local config=/etc/caddy/Caddyfile marker='# managed by setup-live-vps.sh'
    local repo=https://dl.cloudsmith.io/public/caddy/stable
    local keyring=/etc/apt/keyrings/caddy-stable.gpg source=/etc/apt/sources.list.d/caddy-stable.list
    local tmp_dir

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

setup_caddy_deploy() {
    install -d -m 0755 /usr/local/sbin
    cat <<'SCRIPT' | install -m 0755 /dev/stdin /usr/local/sbin/install-caddy-site
#!/usr/bin/env bash
set -euo pipefail

name=${1:-}
if [[ $# != 1 || ! $name =~ ^[a-z][a-z0-9-]{0,62}$ ]]; then
    echo 'Укажите имя файла маршрута без расширения.' >&2
    exit 1
fi

sites=/etc/caddy/sites
target=$sites/$name.caddy
exec 8>/run/install-caddy-site.lock
flock 8

incoming=$(mktemp "$sites/.$name.incoming.XXXXXX")
previous=
rollback=false
cleanup() {
    if $rollback; then
        if [[ -n $previous ]]; then
            mv -T -- "$previous" "$target"
        else
            rm -f -- "$target"
        fi
    fi
    rm -f -- "$incoming" "${previous:-}"
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM

cat > "$incoming"
test -s "$incoming"
if cmp -s -- "$incoming" "$target"; then
    exit 0
fi
chmod 0644 "$incoming"
if [[ -f $target ]]; then
    previous=$(mktemp "$sites/.$name.previous.XXXXXX")
    cp -p -- "$target" "$previous"
fi
rollback=true
mv -T -- "$incoming" "$target"

runuser -u caddy -- caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile
systemctl reload caddy
rollback=false
SCRIPT
    local policy
    policy=$(mktemp)
    printf 'github ALL=(root) NOPASSWD: /usr/local/sbin/install-caddy-site *\n' > "$policy"
    if ! visudo -cf "$policy"; then
        rm -f -- "$policy"
        return 1
    fi
    install -m 0440 "$policy" /etc/sudoers.d/90-caddy-deploy
    rm -f -- "$policy"
}

setup_agent_user() {
    local user=$1 public=${2:-} home_dir key_file
    if [[ -n $public ]] &&
        { [[ $public != ssh-ed25519\ * || $public == *$'\n'* ]] ||
          ! ssh-keygen -l -f - <<< "$public" >/dev/null 2>&1; }; then
        echo 'Вставьте одну строку публичного ключа ssh-ed25519 с dev VPS.' >&2
        return 1
    fi
    if ! id "$user" >/dev/null 2>&1; then
        useradd --create-home --user-group --shell /bin/bash "$user"
    fi
    if [[ $(id -u "$user") == 0 ]]; then
        echo 'Укажите отдельного пользователя для агента.' >&2
        return 1
    fi
    usermod -aG docker,systemd-journal "$user"
    home_dir=$(getent passwd "$user" | cut -d: -f6)
    key_file="$home_dir/.ssh/authorized_keys"
    runuser -u "$user" -- install -d -m 0700 "$home_dir/.ssh"
    if [[ -n $public ]]; then
        runuser -u "$user" -- bash -c "$(declare -f authorize_key); authorize_key \"\$1\" \"\$2\"" bash "$key_file" "$public"
    else
        runuser -u "$user" -- sh -c 'umask 077; touch "$1" && chmod 0600 "$1"' sh "$key_file"
        echo 'Чтобы добавить ключ, запустите настройку снова и вставьте вывод sudo -iu agent cat /home/agent/.ssh/id_ed25519.pub с dev VPS.'
    fi
    runuser -u "$user" -- docker info >/dev/null
    runuser -u "$user" -- docker compose version

    printf 'Проверка с dev VPS: sudo -iu agent ssh %s@live.vps "docker ps -a"\n' "$user"
    echo 'Если имя live.vps недоступно с dev VPS, укажите IP сервера.'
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
    local answer agent_user='' agent_key=''
    if read -r -p 'Настроить SSH-пользователя для dev VPS? [y/N] ' answer && [[ ${answer,,} =~ ^(y|yes|д|да)$ ]]; then
        read -r -p 'Имя пользователя [caddie]: ' agent_user || return 1
        agent_user=${agent_user:-caddie}
        if [[ ! $agent_user =~ ^[a-z_][a-z0-9_-]{0,31}$ || $agent_user == root || $agent_user == github ]]; then
            echo 'Укажите допустимое имя отдельного пользователя Linux.' >&2
            return 1
        fi
        read -r -p 'Публичный ключ с dev VPS (Enter — пропустить): ' agent_key || agent_key=''
    fi
    exec 9>/run/setup-live-vps.lock
    flock 9
    export DEBIAN_FRONTEND=noninteractive
    apt-get update
    apt-get install -y --no-install-recommends openssh-server sudo ca-certificates curl gpg ufw unattended-upgrades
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

    setup_ssh
    setup_caddy
    setup_caddy_deploy
    local host_fingerprint
    host_fingerprint=$(ssh-keygen -lf /etc/ssh/ssh_host_ed25519_key.pub | awk '{print $2}')
    cat <<EOF
Готово. В репозитории приложения → Settings → Environments → prod укажите:
  Variables: PROD_SSH_HOST — адрес live.vps, PROD_SSH_PORT — его SSH-порт, PROD_SSH_USER — github.
  Secret: PROD_SSH_KEY — весь вывод команды sudo cat $key_dir/deploy_key
  Variable: PROD_SSH_FINGERPRINT — $host_fingerprint
Запустите workflow деплоя приложения. Он установит маршрут Caddy из своего репозитория.
EOF
    if [[ -n $agent_user ]]; then
        setup_agent_user "$agent_user" "$agent_key"
    fi
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main
fi
