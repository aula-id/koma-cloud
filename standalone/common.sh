# Koma on one person's own server (deploy/STANDALONE.md): what ./koma does only there.
# ./koma reads these files when standalone.yml is beside it, or for a command of this kind.

# State, root's: what the script and the server helper tell each other.
VAR=/var/lib/koma-helper
# the helper's program, and the checked copies of the releases
LIBEXEC=/usr/local/libexec/koma
HELPER=$LIBEXEC/koma-helper
# the one folder the helper starts ./koma from
KOMA_DIR=/opt/koma
ID_FILE=/run/koma-server-id/id

helper_there() { [ -x "$HELPER" ] && [ -f /etc/systemd/system/koma-helper-root.service ]; }

need_root() {
    [ "$(id -u)" = 0 ] || die "this Koma is a server of your own: run it with sudo"
}

# Started by the helper there is no environment at all, and nothing of a caller's may
# choose what Compose or Docker do.
clean_environment() {
    PATH=$PATH:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
    export PATH HOME="${HOME:-/root}"
    # shellcheck disable=SC2086
    unset ${!COMPOSE_@} ${!DOCKER_@}
    export COMPOSE_PROGRESS=quiet
}

# ---------- the folder: whoever may write here is root ----------

# $1: a file or folder that must be root's, writable by nobody else, and no link.
roots() {
    local owner mode
    [ ! -L "$1" ] || die "$PWD/$1 is a link: put the file itself there"
    [ -e "$1" ] || return 0
    read -r owner mode <<<"$(stat -c '%u %a' "$1")"
    [ "$owner" = 0 ] || die "$1 does not belong to root (sudo chown root:root $1)"
    [ $((8#$mode & 022)) -eq 0 ] || die "$1 can be written by others than root (sudo chmod go-w $1)"
}

# Everything the script or Compose reads. What is in backups/ is data: it is never run.
READ_HERE="koma docker.yml standalone.yml .env .env.example koma-authority.yaml ca-bundle.pem
seccomp-runner.json firewall.sh front images SHA256SUMS standalone backups .applied .update .host"

check_folder() {
    local dir=$PWD file found
    while :; do
        roots "$dir"
        [ "$dir" != / ] || break
        dir=$(dirname "$dir")
    done
    for file in $READ_HERE; do
        case $file in images | front | standalone) [ ! -d "$file" ] || [ -L "$file" ] || continue ;; esac
        roots "$file"
    done
    for dir in front images standalone; do
        [ -d "$dir" ] || continue
        found=$(find "$dir" \( -type l -o ! -user root -o -perm /022 \) -print | head -n 1)
        [ -z "$found" ] || die "$found must be root's, no link, and writable by root only (sudo chown -R root:root $dir; sudo chmod -R go-w $dir)"
    done
}

# The settings Compose will run with: .env, or before the first setup the file it is made of.
env_file() {
    if [ -f .env ]; then
        echo .env
    elif [ -f .env.example ]; then
        echo .env.example
    fi
}

# .env may name only our own files for Compose, and no other setting of Compose or Docker.
check_env_file() {
    local line file from
    from=$(env_file)
    [ -n "$from" ] || return 0
    while IFS= read -r line || [ -n "$line" ]; do
        case $line in
            COMPOSE_FILE=*)
                for file in $(printf '%s' "${line#*=}" | tr : ' '); do
                    case $file in
                        docker.yml | standalone.yml | koma-authority.yaml) ;;
                        *) die "$from: COMPOSE_FILE may name docker.yml, standalone.yml and koma-authority.yaml, not $file" ;;
                    esac
                done
                ;;
            *)
                if printf '%s' "$line" | grep -qE '^[[:space:]]*(export[[:space:]]+)?(COMPOSE|DOCKER)_'; then
                    die "$from: take out the line that begins with ${line%%=*}"
                fi
                ;;
        esac
    done <"$from"
}

# Before every command of an install of this kind.
guard() {
    need_root
    clean_environment
    check_folder
    check_env_file
    if [ -f standalone.yml ]; then
        case ":$(env_get COMPOSE_FILE):" in
            *:docker.yml:standalone.yml:*) ;;
            *) die ".env must hold the line COMPOSE_FILE=docker.yml:standalone.yml (sudo ./koma setup --standalone writes it)" ;;
        esac
    fi
}

# A web terminal ends when Koma's web part is replaced: such a command would cut itself off.
not_in_koma_terminal() {
    [ -x "$HELPER" ] || return 0
    if "$HELPER" in-terminal >/dev/null 2>&1; then
        die "this would end the terminal of Koma it runs in: use SSH (or your provider's console) for it"
    fi
}

# ---------- small files for the helper ----------

# A value on its own line in a file of "key=value" lines.
kv() { [ -f "$1" ] && sed -n "s/^$2=//p" "$1" | head -n 1; }

# A string of our own JSON: what would break it is left out.
json_text() { printf '%s' "$1" | tr '\n' ' ' | tr -d '"\\\000-\037'; }

# A string value of a small JSON object, or nothing.
json_get() {
    [ -f "$1" ] || return 0
    tr '\n' ' ' <"$1" | sed -n "s/.*\"$2\"[[:space:]]*:[[:space:]]*\"\\([^\"\\\\]*\\)\".*/\\1/p"
}

# Written whole or not at all. $1: the file, $2: its content.
put() {
    mkdir -p "$(dirname "$1")"
    # one chain: on a full disk an empty file must not take the old one's place
    printf '%s\n' "$2" >"$1.new" && chmod "${3:-600}" "$1.new" && mv -f "$1.new" "$1"
}

# A copy that is there whole or not at all. $1: from, $2: to.
copy() { cp -p "$1" "$2.new" && mv -f "$2.new" "$2"; }

# The update as the page shows it. $1: the step, $2: the problem.
page_step() {
    [ -n "${FROM_PAGE:-}" ] || return 0
    local problem=
    [ -z "${2:-}" ] || problem=",\"problem\":\"$(json_text "$2")\""
    put "$VAR/update.json" "{\"step\":\"$1\"$problem,\"at\":$(date +%s)}"
}

# $1: how the run ended. A change that a web page started and that did not say so itself has
# failed: the page is told why.
tell_page() {
    [ "$1" -ne 0 ] || return 0
    case $PAGE_JOB in
        update) page_step failed "${PROBLEM:-it did not work: ./koma logs helper}" ;;
        address)
            ! grep -qsE '"step":"(done|failed)"' "$VAR/try.json" || return 0
            put "$VAR/try.json" "{\"name\":\"$(json_text "$PAGE_NAME")\",\"step\":\"failed\",\"problem\":\"$(json_text "${PROBLEM:-it did not work}")\"}"
            ;;
    esac
}

valid_name() {
    [ "${#1}" -le 253 ] &&
        printf '%s' "$1" | grep -qE '^([a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?\.)+([a-z]{2,63}|xn--[a-z0-9-]{2,59})$'
}

is_ip() {
    local part
    printf '%s' "$1" | grep -qE '^([0-9]{1,3}\.){3}[0-9]{1,3}$' || return 1
    for part in $(printf '%s' "$1" | tr . ' '); do [ $((10#$part)) -le 255 ] || return 1; done
}

public_ip() {
    is_ip "$1" || return 1
    private_address "$1" && return 1
    case $1 in 0.* | 127.* | 169.254.* | 22[4-9].* | 2[3-5][0-9].*) return 1 ;; esac
}

# Sixteen random bytes as words of an address.
random_word() { openssl rand -hex 16; }

# Asks to type "yes"; --yes answers it. $1: what happens.
confirm() {
    local answer
    say "$1"
    [ -z "${YES:-}" ] || return 0
    [ ! -t 0 ] || printf 'Type yes to go on: '
    IFS= read -r answer || answer=
    [ "$answer" = yes ] || die "nothing was changed"
}
