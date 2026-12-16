#!/usr/bin/env bash
# Управляющий VPS Hermes Agent, Ubuntu 22.04 / 24.04 / 26.04.
set -euo pipefail

hermes_ref=a6d60eda2aa6d0bf59189a79647ca8e35600a141  # v0.23.6
node_ref=2ab8f93d34196297e0d772f7f6935832b886f887
projects=/srv/projects
usage='sudo bash setup-agent-vps.sh [--with-node-plugin]'

die() { echo "$*" >&2; exit 1; }

setup_live_ssh_key() {
    as_agent bash -s <<'BASH'
    set -euo pipefail
    key="$HOME/.ssh/id_ed25519"
    install -d -m 0700 "$HOME/.ssh"
    umask 077
    if [[ ! -e $key ]]; then
        if [[ -e $key.pub ]]; then
            echo "Найден $key.pub без приватного ключа $key." >&2
            exit 1
        fi
        ssh-keygen -q -t ed25519 -N '' -C agent@dev-vps -f "$key"
    elif [[ ! -s $key.pub ]]; then
        public=$(ssh-keygen -y -P '' -f "$key") || {
            echo "Восстанови публичный ключ командой ssh-keygen -y -f $key." >&2
            exit 1
        }
        printf '%s\n' "$public" > "$key.pub"
    fi
BASH
    printf 'Публичный ключ агента для доступа к live VPS: sudo -iu agent cat %s/.ssh/id_ed25519.pub\n' "$agent_home"
}

setup_swap() (
    local swap=/swapfile tmp

    # Не добавляем второй файл подкачки на ранее настроенных VPS.
    if [[ -e /swap-hermes && ! -e $swap ]]; then
        swap=/swap-hermes
    fi

    if [[ -L $swap || ( -e $swap && ! -f $swap ) ]]; then
        die "Ожидался обычный файл подкачки: $swap"
    fi
    if ! swapon --noheadings --show=NAME | grep -Fxq "$swap"; then
        if [[ ! -e $swap ]]; then
            tmp=$(mktemp "$swap.XXXXXX")
            trap 'rm -f -- "$tmp"' EXIT
            dd if=/dev/zero of="$tmp" bs=1M count=2048 status=none
            mkswap "$tmp"
            mv -T -- "$tmp" "$swap"
        fi
        chmod 0600 "$swap"
        swapon "$swap"
    fi
    if ! awk -v swap="$swap" '$1 == swap && $3 == "swap" { found = 1 } END { exit !found }' /etc/fstab; then
        printf '\n%s none swap sw 0 0\n' "$swap" >> /etc/fstab
    fi
)

as_agent() {
    local -a runuser_options=()
    if [[ $1 == --pty ]]; then
        runuser_options=(--pty)
        shift
    fi
    runuser -u agent "${runuser_options[@]}" -- env -i HOME="$agent_home" USER=agent LOGNAME=agent \
        PATH="$agent_home/.local/bin:/usr/local/bin:/usr/bin:/bin" "$@" 9>&-
}

setup_docker() {
    local -a apt=(apt-get -o DPkg::Lock::Timeout=300)

    if dpkg-query -W -f='${Status}' docker-ce-cli 2>/dev/null | grep -qx 'install ok installed'; then
        "${apt[@]}" install -y --no-remove --no-upgrade docker-ce docker-compose-plugin docker-buildx-plugin
    else
        "${apt[@]}" install -y --no-remove --no-upgrade docker.io docker-compose-v2
    fi
    systemctl enable --now docker
    usermod -aG docker agent
    as_agent docker --host unix:///var/run/docker.sock info >/dev/null ||
        die 'Пользователь agent не может подключиться к локальному Docker.'
    as_agent docker compose version || die 'Пользователю agent недоступен Docker Compose.'
}

github_cli_ready() {
    local version
    version=$(as_agent gh --version 2>/dev/null) || return 1
    # GitHub CLI documents API breakage in distro builds of 2.45.x and 2.46.x.
    case "$version" in
        'gh version 2.45.'*|'gh version 2.46.'*) return 1 ;;
    esac
    as_agent gh auth login --help 2>/dev/null | grep -F -- '--git-protocol' >/dev/null &&
        as_agent gh auth setup-git --help >/dev/null 2>&1
}

ensure_github_cli() (
    local -a apt=(apt-get -o DPkg::Lock::Timeout=300)
    local source=/etc/apt/sources.list.d/github-cli.list
    local keyring=/etc/apt/keyrings/githubcli-archive-keyring.gpg
    local key_download

    if github_cli_ready; then
        return
    fi

    echo 'Обновляю GitHub CLI из официального репозитория GitHub.'
    if [[ ! -s $source ]]; then
        key_download=$(mktemp)
        trap 'rm -f -- "$key_download"' EXIT
        curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o "$key_download"
        install -d -m 0755 /etc/apt/keyrings
        install -m 0644 "$key_download" "$keyring"
        printf 'deb [arch=%s signed-by=%s] https://cli.github.com/packages stable main\n' \
            "$(dpkg --print-architecture)" "$keyring" > "$source"
    fi
    "${apt[@]}" update
    "${apt[@]}" install -y --no-install-recommends gh
    github_cli_ready || die 'Пользователю agent недоступна совместимая версия GitHub CLI. Проверь sudo -iu agent gh --version и путь к gh.'
)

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

confirm() {
    local answer
    read -r -p "$1 [Y/n] " answer &&
        [[ ${answer,,} =~ ^(y|yes|д|да)?$ ]]
}

ensure_caddy() (
    local -a apt=(apt-get -o DPkg::Lock::Timeout=300)
    local repo=https://dl.cloudsmith.io/public/caddy/stable
    local keyring=/usr/share/keyrings/caddy-stable-archive-keyring.gpg
    local source=/etc/apt/sources.list.d/caddy-stable.list
    local tmp_dir

    if ! apt-cache policy caddy | awk '$1 == "Candidate:" && $2 != "(none)" { found = 1 } END { exit !found }'; then
        if [[ ! -s $source || ! -s $keyring ]]; then
            "${apt[@]}" install -y --no-install-recommends gpg
            tmp_dir=$(mktemp -d)
            trap 'rm -rf -- "$tmp_dir"' EXIT
            curl -fsSL "$repo/gpg.key" -o "$tmp_dir/caddy.asc"
            gpg --batch --dearmor -o "$tmp_dir/caddy.gpg" "$tmp_dir/caddy.asc"
            install -m 0644 "$tmp_dir/caddy.gpg" "$keyring"
            printf 'deb [signed-by=%s] %s/deb/debian any-version main\n' "$keyring" "$repo" > "$source"
        fi
        "${apt[@]}" update
    fi
    "${apt[@]}" install -y --no-install-recommends caddy
)

setup_web_proxy() (
    local domain=$1 config=/etc/caddy/Caddyfile marker='# setup-agent-vps: Hermes Webapp'
    local candidate

    ensure_caddy
    [[ -f $config ]] || die 'Не найден Caddyfile.'

    if grep -Fq "$marker " "$config"; then
        grep -Fxq "$marker $domain" "$config" ||
            die 'В Caddy уже настроен другой домен Hermes.'
        systemctl enable --now caddy
        return
    fi

    candidate=$(mktemp /etc/caddy/.hermes-webapp.XXXXXX)
    trap 'rm -f -- "$candidate" "$candidate.previous"' EXIT
    cp -p -- "$config" "$candidate.previous"
    cp -p -- "$config" "$candidate"
    cat >> "$candidate" <<EOF

$marker $domain
$domain {
    reverse_proxy 127.0.0.1:9120
}
EOF
    caddy validate --config "$candidate" --adapter caddyfile
    mv -T -- "$candidate" "$config"
    if ! systemctl reload-or-restart caddy; then
        mv -T -- "$candidate.previous" "$config"
        die 'Caddy не применил конфигурацию. Предыдущий Caddyfile восстановлен.'
    fi
    systemctl enable caddy
)

setup_web_chat() {
    local domain url previous dashboard_client uid runtime_dir
    local -a gateway_env

    echo 'Укажи домен, направленный на VPS. Для сертификата Caddy нужны доступные порты 80 и 443.'
    while read -r -p 'Домен веб-чата (Enter — пропустить): ' domain && [[ -n $domain ]]; do
        domain=${domain,,}
        if [[ $domain =~ ^([a-z0-9]([a-z0-9-]*[a-z0-9])?\.)+[a-z]([a-z0-9-]*[a-z0-9])?$ ]]; then
            break
        fi
        echo 'Введи полное доменное имя без https://, порта и пути.'
    done
    [[ -n ${domain:-} ]] || return 0
    url="https://$domain"
    previous=$(as_agent hermes config get webapp.public_url 2>/dev/null || true)
    if [[ -n $previous && $previous != "$url" ]]; then
        die 'В Hermes уже настроен другой адрес веб-чата.'
    fi

    dashboard_client=$(as_agent hermes config get HERMES_DASHBOARD_OAUTH_CLIENT_ID 2>/dev/null || true)
    if [[ $previous != "$url" || -z $dashboard_client ]]; then
        if ! as_agent hermes dashboard register --redirect-uri "$url/auth/callback"; then
            echo 'Войди в Nous Portal для доступа к веб-чату.'
            as_agent --pty hermes auth add nous --no-browser
            as_agent hermes dashboard register --redirect-uri "$url/auth/callback"
        fi
    fi

    as_agent hermes config set webapp.host 127.0.0.1
    as_agent hermes config set webapp.port 9120
    as_agent hermes config set webapp.public_url "$url"
    as_agent hermes config set webapp.enabled true
    as_agent hermes webapp --build-only

    uid=$(id -u agent)
    runtime_dir="/run/user/$uid"
    gateway_env=(env "XDG_RUNTIME_DIR=$runtime_dir" "DBUS_SESSION_BUS_ADDRESS=unix:path=$runtime_dir/bus")
    loginctl enable-linger agent
    systemctl start "user@$uid.service"
    as_agent "${gateway_env[@]}" hermes gateway install --if-missing --start-on-login --no-start-now
    as_agent "${gateway_env[@]}" hermes gateway restart

    setup_web_proxy "$domain"
    if curl --noproxy '*' --resolve "$domain:443:127.0.0.1" --fail --silent \
        --output /dev/null --max-time 5 --retry 4 --retry-all-errors --retry-max-time 20 "$url/"; then
        printf 'Веб-чат открыт. Войди через Nous Portal: %s\n' "$url"
    else
        printf 'Адрес веб-чата: %s\nHTTPS пока не отвечает. Проверь DNS и доступность портов 80 и 443.\n' "$url"
    fi
}

setup_soul() {
    as_agent bash -s <<'BASH'
    set -euo pipefail
    umask 077
    config=$(hermes config path)
    soul="${config%/*}/SOUL.md"
    if [[ -f $soul ]] && grep -Fxq '## Память' "$soul"; then
        exit 0
    fi
    if [[ -s $soul ]]; then
        printf '\n\n' >> "$soul"
    fi
    cat >> "$soul" <<'SOUL'
## Память

Начинай каждую сессию с оглавления Strata. Найди страницу по точному названию через `mcp__notion__notion_search`, открой через `mcp__notion__notion_fetch`. Если точных совпадений нет или их несколько, попроси ссылку. Не используй `connectors__notion__*`. Переходи только по ссылкам, нужным для задачи.

Разработка — «Работа и разработка» → проект. Стиль кода — Code Style Practices. Серверы — «Инфраструктура». Команды и правила сверяй с репозиторием.

Если MCP недоступен, сообщи об этом и продолжай по доступным источникам. Локальные навыки Hermes не создавай и не обновляй.
SOUL
BASH
}

notion_connected() {
    local token_file=$1
    # MCP discovery can succeed anonymously, and Hermes 0.23.6 can exit 0 on login failure.
    as_agent jq -e '.access_token | strings | length > 0' "$token_file" >/dev/null 2>&1 &&
        as_agent hermes mcp test notion </dev/null >/dev/null 2>&1
}

setup_notion() {
    local config_path token_file
    config_path=$(as_agent hermes config path)
    token_file="${config_path%/*}/mcp-tokens/notion.json"
    if notion_connected "$token_file"; then
        return
    fi

    echo 'Открой ссылку Hermes в браузере на своём компьютере и подтверди доступ.'
    echo 'Скопируй полный адрес после перенаправления на localhost из браузера в запрос Hermes и нажми Enter.'
    until as_agent --pty env SSH_TTY="$(tty)" hermes mcp login notion &&
        notion_connected "$token_file"; do
        confirm 'Повторить вход в Notion?' || die 'Подключение Notion не завершено.'
    done
}

github_scopes_granted() {
    local headers
    headers=$(as_agent gh api --hostname github.com --include --silent user) ||
        die 'Не удалось проверить права токена GitHub.'
    awk '
        tolower($0) ~ /^x-oauth-scopes:/ {
            sub(/^[^:]*:/, "")
            if ($0 ~ /(^|,)[[:space:]]*project[[:space:]]*(,|$)/) projects = 1
            if ($0 ~ /(^|,)[[:space:]]*(read|write):packages[[:space:]]*(,|$)/) packages = 1
        }
        END { exit !(projects && packages) }
    ' <<< "$headers"
}

setup_github_git_identity() {
    local profile name email

    profile=$(as_agent gh api --hostname github.com user) ||
        die 'Не удалось получить профиль текущего аккаунта GitHub.'
    name=$(jq -er 'if (.name // "" | test("\\S")) then .name else .login end' <<< "$profile") ||
        die 'В профиле GitHub не найдено имя автора коммитов.'
    email=$(jq -er '
        if (.email // "" | length) > 0 then .email
        elif .id and .login then "\(.id)+\(.login)@users.noreply.github.com"
        else empty end
    ' <<< "$profile") || die 'Не удалось определить email автора коммитов для аккаунта GitHub.'

    as_agent git config --global -- user.name "$name"
    as_agent git config --global -- user.email "$email"
}

setup_wizard() {
    local repo_list repo project_dir work_dir=$projects
    local -a repos
    local PS3='Номер репозитория: '

    as_agent hermes config set approvals.mode off

    printf '\n[1/5] GitHub\n'
    if ! as_agent gh auth status --hostname github.com >/dev/null 2>&1; then
        echo 'Открой https://github.com/login/device на своём компьютере и введи код из терминала.'
        until as_agent env GH_BROWSER=/bin/true BROWSER=/bin/true \
            gh auth login --hostname github.com --git-protocol https --scopes project,read:packages --web </dev/null; do
            confirm 'Повторить вход в GitHub?' || die 'Вход в GitHub не завершён.'
        done
    fi
    if ! github_scopes_granted; then
        echo 'Нужны права на изменение GitHub Projects и чтение образов GHCR. Открой https://github.com/login/device и введи код из терминала.'
        until as_agent env GH_BROWSER=/bin/true BROWSER=/bin/true \
            gh auth refresh --hostname github.com --scopes project,read:packages </dev/null &&
            github_scopes_granted; do
            confirm 'Повторить запрос доступа к GitHub Projects и GHCR?' || die 'Не получены все необходимые права для GitHub Projects и GHCR.'
        done
    fi
    as_agent gh auth setup-git --hostname github.com
    setup_github_git_identity

    printf '\n[2/5] OpenRouter\n'
    if ! as_agent hermes auth status openrouter | grep -Fx 'openrouter: logged in' >/dev/null; then
        echo 'Введи API-ключ OpenRouter.'
        as_agent --pty hermes auth add openrouter --type api-key --label OpenRouter
    fi

    printf '\n[3/5] Notion\n'
    setup_notion

    printf '\n[4/5] Рабочий репозиторий\n'
    if repo_list=$(as_agent gh api --hostname github.com --paginate \
        'user/repos?per_page=100&sort=updated' --jq '.[].full_name') && [[ -n $repo_list ]]; then
        mapfile -t repos <<< "$repo_list"
        select repo in 'Пропустить клонирование' "${repos[@]}"; do
            case "$repo" in
                '') echo 'Выбери номер из списка.'; continue ;;
                'Пропустить клонирование') break ;;
            esac

            project_dir="$projects/${repo,,}"
            if as_agent test -e "$project_dir/.git" ||
                as_agent --pty gh repo clone "$repo" "$project_dir"; then
                work_dir=$project_dir
                break
            fi
            echo 'Клонирование не удалось. Выбери репозиторий снова или пропусти этот шаг.'
        done
    else
        echo 'Список репозиториев недоступен или пуст. Клонирование пропущено.'
    fi

    printf '\n[5/5] Веб-чат Hermes\n'
    setup_web_chat

    echo 'Настройка завершена. Модель и уровень рассуждений можно выбрать в чате Hermes.'
    if confirm "Открыть терминальный чат Hermes в $work_dir?"; then
        exec 9>&-
        # shellcheck disable=SC2016
        as_agent --pty sh -c 'cd -- "$1" && exec hermes' sh "$work_dir"
    fi
}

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
    setup_swap

    export DEBIAN_FRONTEND=noninteractive
    local -a apt=(apt-get -o DPkg::Lock::Timeout=300)
    "${apt[@]}" update
    "${apt[@]}" install -y --no-install-recommends ca-certificates curl git gh jq libatomic1 openssh-client openssh-server libpam-modules nano
    setup_ssh_password_lockout

    id agent >/dev/null 2>&1 || useradd --create-home --user-group --shell /bin/bash agent
    [[ $(id -u agent) != 0 ]] || die 'Пользователь agent должен быть непривилегированным.'
    agent_home=$(getent passwd agent | cut -d: -f6)
    setup_docker
    setup_live_ssh_key
    if [[ ! -e $projects ]]; then
        install -d -m 0750 -o agent -g "$(id -gn agent)" "$projects"
    fi
    # shellcheck disable=SC2016
    as_agent sh -c 'test -d "$1" && test -w "$1" && test -x "$1"' sh "$projects" ||
        die "Проверь права agent на $projects."
    ensure_github_cli

    if ! as_agent hermes config --help >/dev/null 2>&1; then
        curl -fsSL "https://raw.githubusercontent.com/NousResearch/hermes-agent/$hermes_ref/scripts/install.sh" |
            as_agent bash -s -- --commit "$hermes_ref" --non-interactive --skip-browser --skip-computer-use
    fi
    if ! as_agent hermes config get mcp_servers.notion >/dev/null 2>&1; then
        as_agent hermes config set mcp_servers.notion '{"url":"https://mcp.notion.com/mcp","auth":"oauth"}'
    fi
    setup_soul
    if "$node" && ! as_agent hermes node --help >/dev/null 2>&1; then
        if ! as_agent test -f "$agent_home/.hermes/plugins/hermes-node-plugin/plugin.yaml"; then
            as_agent hermes plugins install blaspat/hermes-node-plugin --ref "$node_ref" --yes-deps --enable
        else
            as_agent hermes plugins enable hermes-node-plugin
        fi
        as_agent hermes node --help >/dev/null
    fi

    if [[ -t 0 ]]; then
        setup_wizard
    else
        echo 'Установка завершена. Для мастера авторизации нужен запуск из SSH-терминала с TTY.'
    fi
}

if [[ ${BASH_SOURCE[0]} == "$0" ]]; then
    main "$@"
fi
