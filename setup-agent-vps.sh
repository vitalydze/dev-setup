#!/usr/bin/env bash
# Управляющий VPS Hermes Agent, Ubuntu 22.04 / 24.04 / 26.04.
set -euo pipefail

hermes_ref=a6d60eda2aa6d0bf59189a79647ca8e35600a141  # v0.23.6
node_ref=2ab8f93d34196297e0d772f7f6935832b886f887
projects=/srv/projects
usage='sudo bash setup-agent-vps.sh [--with-node-plugin]'

die() { echo "$*" >&2; exit 1; }

as_agent() {
    runuser -u agent -- env -i HOME="$agent_home" USER=agent LOGNAME=agent \
        PATH="$agent_home/.local/bin:/usr/local/bin:/usr/bin:/bin" "$@" 9>&-
}

# Одна реализация SSH-политики для двух VPS. Отдельно скачанный bootstrap
# использует ту же проверенную копию. main из live-скрипта не вызывается.
setup_ssh() (
    local live="$tmp_dir/setup-live-vps.sh"
    local checksum=e9b2d9a1b9faccbd2edd00652c0d731ddfa90a692524278392fb0045b1f3bc75
    if ! cp -- "$script_dir/setup-live-vps.sh" "$live" 2>/dev/null ||
        ! echo "$checksum  $live" | sha256sum --check --status; then
        curl -fsSL 'https://raw.githubusercontent.com/vitalydze/dev-setup/fd1c9e8c7da6bed740647439149c16b62ca2b7c5/setup-live-vps.sh' -o "$live"
        echo "$checksum  $live" | sha256sum --check --status
    fi
    # shellcheck disable=SC1090
    source "$live"
    setup_ssh_password_lockout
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
    script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
    cd /
    exec 9>/run/setup-agent-vps.lock
    flock 9
    tmp_dir=$(mktemp -d)
    trap 'rm -rf -- "$tmp_dir"' EXIT

    export DEBIAN_FRONTEND=noninteractive
    local -a apt=(apt-get -o DPkg::Lock::Timeout=300)
    "${apt[@]}" update
    "${apt[@]}" install -y --no-install-recommends ca-certificates curl git libatomic1 openssh-server libpam-modules
    setup_ssh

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
        curl -fsSL "https://raw.githubusercontent.com/NousResearch/hermes-agent/$hermes_ref/scripts/install.sh" -o "$tmp_dir/install.sh"
        as_agent bash -s -- --commit "$hermes_ref" --non-interactive --skip-browser --skip-computer-use <"$tmp_dir/install.sh"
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

    cat <<'EOF'
Дальше под пользователем agent (sudo -iu agent):
  hermes model               — выбери OpenRouter и модель
  hermes mcp login notion    — авторизуй Notion, проверь: hermes mcp test notion
  git clone git@github.com:vitalydze/selvie.git /srv/projects/selvie  — с доступом к приватному Git
  cd /srv/projects/selvie && hermes  — TUI, локальный терминал и инструкции проекта
Каталоги скиллов из Git подключаются через skills.external_dirs, мессенджеры — hermes gateway setup.
Перенос профиля: hermes backup -o agent.zip на старом VPS, hermes import agent.zip на новом.
Для удалённого исполнения: --with-node-plugin на VPS, hermes node pair --name <узел>.
Через TLS-прокси опубликуй только /ws/nodes на 127.0.0.1:7000. На исполнительной машине
настрой права Hermes Node и выполни hermes-node pair --server wss://<домен> --token <токен> --name <узел>.
EOF
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
