#!/usr/bin/env bash
# Настройка VPS разработки для подключения к Open WebUI через Open Terminal.
set -euo pipefail

agent_user=agent
projects_dir=/srv/projects
config_dir=/etc/open-terminal
service=open-terminal.service
open_terminal_version=0.18.9

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

install_packages() {
    local -a apt=(apt-get -o DPkg::Lock::Timeout=300)
    "${apt[@]}" update
    "${apt[@]}" install -y --no-install-recommends \
        ca-certificates curl git jq openssh-client openssl ripgrep
    if ! gh auth setup-git --help >/dev/null 2>&1; then
        if [[ ! -f /etc/apt/sources.list.d/github-cli.list ]]; then
            install -d -m 0755 /etc/apt/keyrings
            curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg \
                -o /etc/apt/keyrings/githubcli-archive-keyring.gpg
            chmod 0644 /etc/apt/keyrings/githubcli-archive-keyring.gpg
            printf 'deb [arch=%s signed-by=/etc/apt/keyrings/githubcli-archive-keyring.gpg] https://cli.github.com/packages stable main\n' \
                "$(dpkg --print-architecture)" >/etc/apt/sources.list.d/github-cli.list
            "${apt[@]}" update
        fi
        "${apt[@]}" install -y gh
    fi
}

setup_agent() {
    if ! id "$agent_user" >/dev/null 2>&1; then
        useradd --create-home --user-group --shell /bin/bash "$agent_user"
    fi
    [[ $(id -u "$agent_user") != 0 ]] || die 'Open Terminal требует непривилегированного пользователя.'
    if [[ ! -e $projects_dir ]]; then
        install -d -m 0750 -o "$agent_user" -g "$(id -gn "$agent_user")" "$projects_dir"
    fi
    # shellcheck disable=SC2016
    if ! runuser -u "$agent_user" -- sh -c 'test -d "$1" && test -w "$1" && test -x "$1"' sh "$projects_dir"; then
        die "Дай пользователю $agent_user права на запись и вход в $projects_dir."
    fi

    agent_home=$(getent passwd "$agent_user" | cut -d: -f6)
    local uv=$agent_home/.local/bin/uv
    if ! runuser -u "$agent_user" -- test -x "$uv"; then
        # shellcheck disable=SC2016
        runuser -u "$agent_user" -- bash -c '
            set -eo pipefail
            cd "$HOME"
            curl -fsSL https://astral.sh/uv/install.sh | env UV_NO_MODIFY_PATH=1 sh
        ' 9>&-
    fi
    runuser -u "$agent_user" -- "$uv" tool install --managed-python --python 3.12 \
        "open-terminal==$open_terminal_version" 9>&-
    runuser -u "$agent_user" -- test -x "$agent_home/.local/bin/open-terminal"
}

# Сначала записываем файл рядом с назначением, затем заменяем его целиком.
write_file() (
    local path=$1 mode=$2 tmp
    tmp=$(mktemp "$path.XXXXXX")
    trap 'rm -f -- "$tmp"' EXIT
    cat >"$tmp"
    chmod "$mode" "$tmp"
    mv -T -- "$tmp" "$path"
)

setup_terminal() {
    install -d -m 0755 -o root -g root "$config_dir"
    if [[ ! -e $config_dir/agent-vps.key ]]; then
        openssl rand -hex 32 | write_file "$config_dir/agent-vps.key" 0600
    fi
    if [[ ! -e $config_dir/agent-vps.env ]]; then
        printf 'TERMINAL_BIND=127.0.0.1\n' | write_file "$config_dir/agent-vps.env" 0644
    fi
    local unit=/etc/systemd/system/$service previous=""
    if [[ -f $unit ]]; then previous=$(sha256sum "$unit"); fi
    write_file "$unit" 0644 <<EOF
[Unit]
Description=Open Terminal for agent development
Wants=network-online.target
After=network-online.target

[Service]
Type=exec
User=$agent_user
WorkingDirectory=$projects_dir
Environment="PATH=$agent_home/.local/bin:/usr/local/bin:/usr/bin:/bin"
Environment=OPEN_TERMINAL_FILE_BROWSER_ROOT=$projects_dir
Environment=OPEN_TERMINAL_ENABLE_BROWSER=false
Environment=OPEN_TERMINAL_ENABLE_DESKTOP=false
Environment=OPEN_TERMINAL_ENABLE_NOTEBOOKS=false
Environment=OPEN_TERMINAL_ENABLE_SYSTEM_PROMPT=false
EnvironmentFile=$config_dir/agent-vps.env
LoadCredential=api-key:$config_dir/agent-vps.key
Environment=OPEN_TERMINAL_API_KEY_FILE=%d/api-key
NoNewPrivileges=yes
ExecStart="$agent_home/.local/bin/open-terminal" run --isolated --host \${TERMINAL_BIND} --port 8000
ExecStartPost=/usr/bin/curl --noproxy "*" --fail --silent --show-error --retry 10 --retry-connrefused --retry-max-time 30 --max-time 3 --output /dev/null http://\${TERMINAL_BIND}:8000/health
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable "$service"
    if [[ -n $previous && $previous != "$(sha256sum "$unit")" ]] && systemctl is-active --quiet "$service"; then
        systemctl restart "$service"
    else
        systemctl start "$service"
    fi
    systemctl is-active --quiet "$service"
}

main() {
    if [[ $# == 1 && ( $1 == --help || $1 == -h ) ]]; then
        printf '%s\n' 'sudo bash setup-agent-vps.sh  # Установить Open Terminal на VPS разработки'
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
    setup_terminal
    cat <<EOF
Open Terminal запущен под $agent_user. Рабочие копии лежат в $projects_dir.
Подключение с Open WebUI на другом VPS описано в README.md.
Ключ Bearer можно прочитать командой sudo cat $config_dir/agent-vps.key.
EOF
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
