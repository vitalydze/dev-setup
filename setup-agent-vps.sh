#!/usr/bin/env bash
# Управляющий VPS Hermes Agent (Ubuntu).
set -euo pipefail

agent_user=agent
projects_dir=/srv/projects
# Hermes Agent v0.23.6. Обновления работающей установки — через hermes update.
hermes_ref=a6d60eda2aa6d0bf59189a79647ca8e35600a141

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

install_packages() {
    local -a apt=(apt-get -o DPkg::Lock::Timeout=300)
    "${apt[@]}" update
    "${apt[@]}" install -y --no-install-recommends \
        ca-certificates curl git libatomic1 openssh-client
}

setup_agent() {
    if ! id "$agent_user" >/dev/null 2>&1; then
        useradd --create-home --user-group --shell /bin/bash "$agent_user"
    fi
    [[ $(id -u "$agent_user") != 0 ]] || die 'Hermes требует непривилегированного пользователя.'
    if [[ ! -e $projects_dir ]]; then
        install -d -m 0750 -o "$agent_user" -g "$(id -gn "$agent_user")" "$projects_dir"
    fi
    # shellcheck disable=SC2016
    if ! runuser -u "$agent_user" -- sh -c 'test -d "$1" && test -w "$1" && test -x "$1"' sh "$projects_dir"; then
        die "Дай пользователю $agent_user права на запись и вход в $projects_dir."
    fi

    agent_home=$(getent passwd "$agent_user" | cut -d: -f6)
}

as_agent() {
    runuser -u "$agent_user" -- env -i HOME="$agent_home" USER="$agent_user" \
        LOGNAME="$agent_user" PATH="$agent_home/.local/bin:/usr/local/bin:/usr/bin:/bin" "$@" 9>&-
}

setup_hermes() (
    local installer
    if ! as_agent hermes config --help >/dev/null 2>&1; then
        installer=$(mktemp)
        trap 'rm -f -- "$installer"' EXIT
        curl -fsSL "https://raw.githubusercontent.com/NousResearch/hermes-agent/$hermes_ref/scripts/install.sh" -o "$installer"
        as_agent bash -s -- --commit "$hermes_ref" --non-interactive \
            --skip-browser --skip-computer-use <"$installer"
        as_agent hermes config --help >/dev/null
    fi

    if ! as_agent hermes config get mcp_servers.notion >/dev/null; then
        as_agent hermes config set mcp_servers.notion '{"url":"https://mcp.notion.com/mcp","auth":"oauth"}'
    fi
)

main() {
    if [[ $# == 1 && ( $1 == --help || $1 == -h ) ]]; then
        printf '%s\n' 'sudo bash setup-agent-vps.sh  # Установить Hermes Agent на управляющий VPS'
        return
    fi
    (( $# == 0 )) || die 'Использование — sudo bash setup-agent-vps.sh'
    (( EUID == 0 )) || die 'Запусти через sudo bash setup-agent-vps.sh.'
    # shellcheck disable=SC1091
    source /etc/os-release
    [[ ${ID:-} == ubuntu && ${VERSION_ID:-} =~ ^(22|24|26)\.04$ ]] \
        || die 'Поддерживается Ubuntu 22.04, 24.04 и 26.04.'
    cd /
    exec 9>/run/setup-agent-vps.lock
    flock 9
    export DEBIAN_FRONTEND=noninteractive

    install_packages
    setup_agent
    setup_hermes
    cat <<EOF
Hermes установлен. Войди через sudo -iu $agent_user.
Выбери OpenRouter и модель через hermes model, затем выполни hermes mcp login notion.
Для работы с проектом запусти hermes из его каталога в $projects_dir.
EOF
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
