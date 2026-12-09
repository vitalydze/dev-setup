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

setup_ssh_password_lockout() (
    local pam_dir=/etc/pam.d
    local auth_profile=setup-live-vps-sshd-auth
    local options='silent deny=3 fail_interval=300 unlock_time=600 even_deny_root root_unlock_time=600 dir=/run/setup-live-vps-ssh-faillock'
    local tmp_dir

    if ! /usr/sbin/sshd -T | awk '
        $1 == "usepam" { enabled = ($2 == "yes") }
        $1 == "pamservicename" && $2 != "sshd" { custom_service = 1 }
        END { exit !(enabled && !custom_service) }
    '; then
        echo 'Для ограничения паролей нужен UsePAM yes со стандартным PAM-сервисом sshd.' >&2
        exit 1
    fi

    tmp_dir=$(mktemp -d "$pam_dir/.setup-live-vps.XXXXXX")
    trap 'rm -rf -- "$tmp_dir"' EXIT

    # Сохраняем обычные модули проверки пароля и их переходы в отдельном профиле SSH.
    if ! awk -v opts="$options" '
        BEGIN { print "auth requisite pam_faillock.so preauth " opts }
        /^[[:space:]]*(#|$)/ { next }
        $1 == "auth" && $2 == "requisite" && $3 == "pam_deny.so" {
            deny++
            print "auth [default=die] pam_faillock.so authfail " opts
            print "auth required pam_faillock.so authsucc " opts
            next
        }
        $1 != "auth" || $2 ~ /^(include|substack|sufficient)$/ || /=(done|die|reset)([[:space:]]|\])/ || /pam_faillock[.]so/ {
            unsupported = 1
        }
        { print }
        END { exit !(deny == 1 && !unsupported) }
    ' "$pam_dir/common-auth" > "$tmp_dir/$auth_profile"; then
        echo 'Нестандартный стек common-auth. Настройки PAM для SSH не изменены.' >&2
        exit 1
    fi

    # OpenSSH проверяет ключи отдельно. Правило затрагивает только секцию PAM auth.
    if ! awk -v profile="$auth_profile" '
        ($1 == "@include" && $2 == "common-auth") ||
        ($1 == "auth" && $2 == "include" && $3 == profile) {
            matches++
            print "auth include " profile
            next
        }
        $1 == "auth" || $1 == "-auth" { unsupported = 1 }
        { print }
        END { exit !(matches == 1 && !unsupported) }
    ' "$pam_dir/sshd" > "$tmp_dir/sshd"; then
        echo 'Нестандартный стек sshd. Настройки PAM для SSH не изменены.' >&2
        exit 1
    fi

    chmod 0644 "$tmp_dir/$auth_profile"
    chmod --reference="$pam_dir/sshd" "$tmp_dir/sshd"
    chown --reference="$pam_dir/sshd" "$tmp_dir/sshd"
    if ! cmp -s "$tmp_dir/$auth_profile" "$pam_dir/$auth_profile"; then
        mv -fT -- "$tmp_dir/$auth_profile" "$pam_dir/$auth_profile"
    fi
    if ! cmp -s "$tmp_dir/sshd" "$pam_dir/sshd"; then
        mv -fT -- "$tmp_dir/sshd" "$pam_dir/sshd"
    fi
)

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
        echo 'Чтобы добавить ключ, запустите настройку снова и вставьте вывод sudo cat /root/.ssh/id_ed25519.pub с dev VPS.'
    fi
    runuser -u "$user" -- docker info >/dev/null
    runuser -u "$user" -- docker compose version

    printf 'Проверка с dev VPS под root: ssh -i /root/.ssh/id_ed25519 %s@live.vps "docker ps -a"\n' "$user"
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
    apt-get install -y --no-install-recommends openssh-server ca-certificates libpam-modules ufw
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

    setup_ssh_password_lockout
    cat <<EOF
Готово. В репозитории приложения → Settings → Environments → prod укажите:
  Variables: PROD_SSH_HOST — адрес live.vps, PROD_SSH_PORT — его SSH-порт, PROD_SSH_USER — github.
  Secret: PROD_SSH_KEY — весь вывод команды sudo cat $key_dir/deploy_key
Затем запустите Actions → Deploy to production → Run workflow.
EOF
    if [[ -n $agent_user ]]; then
        setup_agent_user "$agent_user" "$agent_key"
    fi
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main
fi
