#!/usr/bin/env bash
# Подготовка agent.vps для Claude Code, Open WebUI и OIKB.
set -euo pipefail

agent_user=agent
projects_dir=/srv/projects
stack_dir=/opt/agent-vps

usage() {
    cat <<'EOF'
sudo bash setup-agent-vps.sh               # Установить инструменты и запустить Open WebUI
sudo bash setup-agent-vps.sh --start-oikb  # Проверить настройки и запустить синхронизацию OIKB
EOF
}

die() {
    printf '%s\n' "$*" >&2
    exit 1
}

install_packages() {
    local -a apt=(apt-get -o DPkg::Lock::Timeout=300)
    "${apt[@]}" update
    "${apt[@]}" install -y --no-install-recommends \
        ca-certificates curl git openssh-client openssl tmux openjdk-21-jdk-headless maven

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

    if ! command -v docker >/dev/null; then
        "${apt[@]}" install -y --no-install-recommends docker.io
    fi
    if ! docker compose version >/dev/null 2>&1; then
        if dpkg-query -W -f='${Status}' docker-ce-cli 2>/dev/null | grep -qx 'install ok installed'; then
            "${apt[@]}" install -y docker-compose-plugin
        else
            "${apt[@]}" install -y docker-compose-v2
        fi
    fi
    systemctl enable --now docker
    docker info >/dev/null
}

setup_agent() {
    if ! id "$agent_user" >/dev/null 2>&1; then
        useradd --create-home --user-group --shell /bin/bash "$agent_user"
    fi
    [[ $(id -u "$agent_user") != 0 ]] || die "Пользователь $agent_user должен иметь UID, отличный от 0."
    if [[ ! -e $projects_dir ]]; then
        install -d -m 0750 -o "$agent_user" -g "$(id -gn "$agent_user")" "$projects_dir"
    fi
    if ! runuser -u "$agent_user" -- test -d "$projects_dir" ||
        ! runuser -u "$agent_user" -- test -w "$projects_dir" ||
        ! runuser -u "$agent_user" -- test -x "$projects_dir"; then
        die "Дай пользователю $agent_user права на запись и вход в $projects_dir."
    fi

    local home_dir claude
    home_dir=$(getent passwd "$agent_user" | cut -d: -f6)
    claude="$home_dir/.local/bin/claude"
    if ! runuser -u "$agent_user" -- test -x "$claude"; then
        # shellcheck disable=SC2016
        runuser -u "$agent_user" -- bash -c '
            set -eo pipefail
            cd "$HOME"
            curl -fsSL https://claude.ai/install.sh | bash
        ' 9>&-
    fi
    runuser -u "$agent_user" -- "$claude" --version
}

# Пишем файл целиком до публикации и сохраняем настройки при повторном запуске.
write_config() (
    local file=$stack_dir/$1 mode=$2 group=$3 tmp
    [[ ! -e $file ]] || return 0
    tmp=$(mktemp "$stack_dir/.${1}.XXXXXX")
    trap 'rm -f -- "$tmp"' EXIT
    cat >"$tmp"
    chmod "$mode" "$tmp"
    chgrp "$group" "$tmp"
    mv -T -- "$tmp" "$file"
)

setup_stack() {
    local uid gid daemon_key
    uid=$(id -u "$agent_user")
    gid=$(id -g "$agent_user")
    install -d -m 0700 -o root -g root "$stack_dir"
    install -d -m 0700 -o "$uid" -g "$gid" "$stack_dir/oikb-state"

    write_config compose.yaml 0600 root <<EOF
name: agent-vps
services:
  open-webui:
    image: ghcr.io/open-webui/open-webui:v0.13.5
    restart: unless-stopped
    ports:
      - "127.0.0.1:3000:8080"
    environment:
      WEBUI_AUTH: "true"
      WEBUI_SECRET_KEY_FILE: /app/backend/data/.webui_secret_key
      ENABLE_OLLAMA_API: "false"
      ENABLE_API_KEYS: "true"
    volumes:
      - webui-data:/app/backend/data

  oikb:
    image: ghcr.io/open-webui/oikb:0.6.1
    profiles: [oikb]
    restart: unless-stopped
    user: "$uid:$gid"
    env_file: [./oikb.env]
    environment:
      OPEN_WEBUI_URL: http://open-webui:8080
      OIKB_CONFIG_DIR: /state
      # Внутренний адрес Compose должен обходить HTTP-прокси.
      NO_PROXY: &no_proxy "open-webui,localhost,127.0.0.1,\${NO_PROXY:-},\${no_proxy:-}"
      no_proxy: *no_proxy
    volumes:
      - ./oikb.yaml:/config/oikb.yaml:ro
      - ./oikb-state:/state
      - $projects_dir:/projects:ro
    command: [daemon, --config, /config/oikb.yaml]
    depends_on:
      open-webui:
        condition: service_healthy
    healthcheck:
      test: ["CMD", "python", "-c", "import urllib.request; urllib.request.urlopen('http://127.0.0.1:8080/health/ready')"]
      interval: 10s
      timeout: 5s
      retries: 5

volumes:
  webui-data:
EOF

    write_config oikb.yaml 0640 "$gid" <<'EOF'
sources:
  - name: project-docs
    source: /projects/REPO/docs
    kb-id: REPLACE_WITH_KB_ID
    interval: 1h
EOF

    if [[ ! -e $stack_dir/oikb.env ]]; then
        daemon_key=$(openssl rand -hex 32)
        printf 'OPEN_WEBUI_API_KEY=\nOIKB_API_KEY=%s\n' "$daemon_key" | write_config oikb.env 0600 root
    fi
}

compose() {
    docker compose --project-directory "$stack_dir" -f "$stack_dir/compose.yaml" "$@"
}

main() {
    if (( $# > 1 )); then
        usage >&2
        exit 2
    fi
    local mode=${1:-}
    case "$mode" in
        -h|--help) usage; return ;;
        ''|--start-oikb) ;;
        *) usage >&2; exit 2 ;;
    esac

    (( EUID == 0 )) || die "Запусти через sudo bash setup-agent-vps.sh${mode:+ $mode}"
    # shellcheck disable=SC1091
    source /etc/os-release
    [[ ${ID:-} == ubuntu && ${VERSION_ID:-} =~ ^(22|24|26)\.04$ ]] \
        || die 'Поддерживается Ubuntu 22.04, 24.04 и 26.04.'
    cd /
    exec 9>/run/setup-agent-vps.lock
    flock 9

    if [[ $mode == --start-oikb ]]; then
        [[ -f $stack_dir/compose.yaml && -f $stack_dir/oikb.yaml && -f $stack_dir/oikb.env ]] \
            || die 'Сначала запусти sudo bash setup-agent-vps.sh.'
        compose up -d --wait --wait-timeout 300 open-webui
        compose run --rm --no-deps oikb validate --deep --config /config/oikb.yaml
        compose up -d --force-recreate --no-deps --wait --wait-timeout 120 oikb
        compose ps oikb
        return
    fi

    export DEBIAN_FRONTEND=noninteractive
    install_packages
    setup_agent
    setup_stack
    compose up -d --wait --wait-timeout 300 open-webui
    compose pull oikb
    cat <<EOF
Open WebUI работает на http://127.0.0.1:3000.
Для доступа открой SSH-туннель с рабочего компьютера, подставив логин и адрес VPS.
  ssh -N -L 3000:127.0.0.1:3000 ubuntu@agent.example.com
Для работы с Claude Code и проектами в $projects_dir выполни sudo -iu $agent_user.
Для синхронизации заполни $stack_dir/oikb.env и $stack_dir/oikb.yaml,
затем запусти sudo bash setup-agent-vps.sh --start-oikb.
EOF
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
