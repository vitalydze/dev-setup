#!/usr/bin/env bash
# Управляющий VPS Hermes Agent, Ubuntu 22.04 / 24.04 / 26.04.
set -euo pipefail

hermes_ref=a6d60eda2aa6d0bf59189a79647ca8e35600a141  # v0.23.6
node_ref=2ab8f93d34196297e0d772f7f6935832b886f887
projects=/srv/projects
usage='sudo bash setup-agent-vps.sh [--with-node-plugin]'

die() { echo "$*" >&2; exit 1; }

as_agent() {
    local -a runuser_options=()
    if [[ $1 == --pty ]]; then
        runuser_options=(--pty)
        shift
    fi
    runuser -u agent "${runuser_options[@]}" -- env -i HOME="$agent_home" USER=agent LOGNAME=agent \
        PATH="$agent_home/.local/bin:/usr/local/bin:/usr/bin:/bin" "$@" 9>&-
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

main() {
    local node=false
    case "${1:-}" in
        -h|--help) echo "$usage"; return ;;
        --with-node-plugin) node=true; shift ;;
    esac
    (( $# == 0 )) || die "$usage"
    (( EUID == 0 )) || die "$usage"
    # shellcheck disable=SC1091
    source /etc/os-release
    [[ $ID == ubuntu && $VERSION_ID =~ ^(22|24|26)\.04$ ]] || die 'Требуется Ubuntu LTS 22.04, 24.04 или 26.04.'
    cd /
    exec 9>/run/setup-agent-vps.lock
    flock 9

    export DEBIAN_FRONTEND=noninteractive
    local -a apt=(apt-get -o DPkg::Lock::Timeout=300)
    "${apt[@]}" update
    "${apt[@]}" install -y --no-install-recommends ca-certificates curl git gh libatomic1 openssh-server libpam-modules
    setup_ssh_password_lockout

    id agent >/dev/null 2>&1 || useradd --create-home --user-group --shell /bin/bash agent
    [[ $(id -u agent) != 0 ]] || die 'Пользователь agent должен быть непривилегированным.'
    agent_home=$(getent passwd agent | cut -d: -f6)
    if [[ ! -e $projects ]]; then
        install -d -m 0750 -o agent -g "$(id -gn agent)" "$projects"
    fi
    # shellcheck disable=SC2016
    as_agent sh -c 'test -d "$1" && test -w "$1" && test -x "$1"' sh "$projects" ||
        die "Проверь права agent на $projects."

    if ! as_agent hermes config --help >/dev/null 2>&1; then
        curl -fsSL "https://raw.githubusercontent.com/NousResearch/hermes-agent/$hermes_ref/scripts/install.sh" |
            as_agent bash -s -- --commit "$hermes_ref" --non-interactive --skip-browser --skip-computer-use
    fi
    if ! as_agent hermes config get mcp_servers.notion >/dev/null; then
        as_agent hermes config set mcp_servers.notion '{"url":"https://mcp.notion.com/mcp","auth":"oauth"}'
    fi
    if "$node" && ! as_agent hermes node --help >/dev/null 2>&1; then
        if ! as_agent test -f "$agent_home/.hermes/plugins/hermes-node-plugin/plugin.yaml"; then
            as_agent hermes plugins install blaspat/hermes-node-plugin --ref "$node_ref" --yes-deps --enable
        else
            as_agent hermes plugins enable hermes-node-plugin
        fi
        as_agent hermes node --help >/dev/null
    fi

    if [[ -t 0 ]]; then
        if ! as_agent gh auth status --hostname github.com >/dev/null 2>&1; then
            as_agent --pty gh auth login --hostname github.com --git-protocol https --web
        fi
        as_agent gh auth setup-git --hostname github.com

        case "$(as_agent hermes config get model.provider 2>/dev/null || true)" in
            ''|auto)
                echo 'В Hermes выбери OpenRouter, введи API-ключ и выбери модель.'
                as_agent --pty hermes model
                ;;
        esac
    else
        echo 'Для входа в GitHub и выбора модели запусти скрипт повторно из интерактивного SSH-сеанса.'
    fi

    cat <<'EOF'
Под пользователем agent (sudo -iu agent):
  hermes mcp login notion
  gh repo clone vitalydze/selvie /srv/projects/selvie
  cd /srv/projects/selvie && hermes

Скиллы из Git подключаются через skills.external_dirs, мессенджеры — hermes gateway setup.
Перенос профиля: hermes backup -o agent.zip на старом VPS, hermes import agent.zip на новом.
Для удалённого исполнения установи плагин флагом --with-node-plugin.
На VPS выполни hermes node pair --name <узел> и опубликуй /ws/nodes через TLS-прокси на 127.0.0.1:7000.
На исполнительной машине настрой права Hermes Node и используй hermes-node pair с адресом WSS и токеном узла.
EOF
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
