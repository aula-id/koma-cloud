# ./koma setup --standalone, login, identity and the two commands of a partner's image.

IMAGE_MARK=/etc/koma/image-checked

# ---------- the machine ----------

check_system() {
    local id="" like="" release="" security kind
    [ "$(uname -s)" = Linux ] || die "a Koma of your own runs on Linux"
    [ -d /run/systemd/system ] || die "a Koma of your own needs a server with systemd"
    if [ -r /etc/os-release ]; then
        id=$(sed -n 's/^ID=//p' /etc/os-release | tr -d '"')
        like=$(sed -n 's/^ID_LIKE=//p' /etc/os-release | tr -d '"')
        release=$(sed -n 's/^VERSION_ID=//p' /etc/os-release | tr -d '"')
    fi
    case $id in
        ubuntu) ! newer 22.04 "${release:-0}" || die "Ubuntu $release is too old: 22.04 or newer is needed" ;;
        debian) ! newer 12 "${release:-99}" || die "Debian $release is too old: 12 or newer is needed" ;;
        *) case " $like " in
            *" debian "* | *" ubuntu "*) say "note: tested on Ubuntu and Debian only, and this is $id" ;;
            *) die "a Koma of your own needs Ubuntu 22.04 or newer, or Debian 12 or newer" ;;
        esac ;;
    esac
    if command -v systemd-detect-virt >/dev/null 2>&1; then
        kind=$(systemd-detect-virt --container 2>/dev/null || true)
        case $kind in
            lxc* | openvz) die "this server is a container ($kind): a Koma of your own needs a real or virtual machine" ;;
        esac
    fi
    command -v docker >/dev/null 2>&1 || die "Docker is not installed"
    case $(readlink -f "$(command -v docker)") in
        /snap/*) die "Docker from snap does not work: install Docker's own packages" ;;
    esac
    security=$(docker info -f '{{.SecurityOptions}}' 2>/dev/null || true)
    case $security in
        *rootless* | *userns*) die "rootless Docker and user namespace remapping do not work with a Koma of your own" ;;
    esac
}

check_compose() {
    local version
    version=$(docker compose version --short) || die "Docker Compose is missing"
    version=${version#v}
    [ "$version" = 2.24.4 ] || newer "$version" 2.24.4 ||
        die "Docker Compose $version is too old: 2.24.4 or newer is needed"
}

# The system's own programs that setup and the helper use.
need_programs() {
    local program packages=""
    for program in curl:curl openssl:openssl nft:nftables ss:iproute2 ip:iproute2; do
        command -v "${program%:*}" >/dev/null 2>&1 || packages="$packages ${program#*:}"
    done
    [ -n "$packages" ] || return 0
    command -v apt-get >/dev/null 2>&1 || die "install these first:$packages"
    confirm "Koma needs these system packages:$packages. They are installed now."
    DEBIAN_FRONTEND=noninteractive apt-get update -q >/dev/null ||
        die "the lists of packages cannot be fetched (no network?): try again, or install these first:$packages"
    # shellcheck disable=SC2086
    DEBIAN_FRONTEND=noninteractive apt-get install -y -q --no-install-recommends $packages >/dev/null ||
        die "these packages could not be installed:$packages"
}

# A folder that was made for a Koma with a sign-in service is not turned into this kind.
refuse_other_kind() {
    # .standalone: written before the secrets, so that a stopped setup stays this kind
    [ ! -f standalone.yml ] && [ ! -f .standalone ] || return 0
    if [ -n "$(docker volume ls -q -f name='^koma_data$')" ] || [ -f secrets/main_keys ]; then
        die "a Koma of the other kind is installed here and holds data; it is not turned into this one.
      Nothing was changed"
    fi
    if [ -n "$(setting_get KOMA_PUBLIC_URL)$(setting_get KOMA_OIDC_ISSUER)" ]; then
        die "docker.yml is filled in for a Koma with a sign-in service; take the delivered docker.yml.
      Nothing was changed"
    fi
}

# The folder and all that is read from it become root's. A link is never followed.
own_folder() {
    local file
    for file in $READ_HERE; do
        [ ! -L "$file" ] || die "$PWD/$file is a link: put the file itself there"
    done
    chown root:root .
    chmod go-w .
    for file in $READ_HERE; do
        [ -e "$file" ] || continue
        # backups holds what the database wrote: the folder is ours, its files stay
        if [ "$file" = backups ]; then
            chown root:root backups
            chmod go-w backups
        else
            chown -R -h root:root "$file"
            chmod -R go-w "$file"
        fi
    done
}

# ---------- the address at the first start ----------

# The address this server sends from: no outside service is asked.
machine_ip() {
    ip -4 route get 1.1.1.1 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p' | head -n 1
}

# The partner's word, else the machine's own if it is public, else nothing.
# The provider's own word for the public address of a server behind address translation: a
# service on a link-local address, which never leaves the provider's network.
provider_ip() {
    local place said
    for place in 169.254.169.254/latest/meta-data/public-ipv4 169.254.0.23/latest/meta-data/public-ipv4 \
        169.254.169.254/computeMetadata/v1/instance/network-interfaces/0/access-configs/0/external-ip; do
        said=$(curl -s -f --noproxy '*' --max-time 2 --max-filesize 64 -H 'Metadata-Flavor: Google' "http://$place" 2>/dev/null) || continue
        if public_ip "$said"; then
            printf '%s' "$said"
            return 0
        fi
    done
}
find_ip() {
    local found
    found=$(partner_get address)
    if ! public_ip "${found:-}"; then found=$(machine_ip); fi
    if ! public_ip "${found:-}"; then found=$(provider_ip); fi
    ! public_ip "${found:-}" || printf '%s' "$found"
}

first_port() {
    local port
    port=$(sed -n 's/.*"port"[[:space:]]*:[[:space:]]*"\{0,1\}\([0-9]\{1,5\}\).*/\1/p' /etc/koma/partner.json 2>/dev/null | head -n 1)
    for port in ${port:-443} 443 5443 8443; do
        [ "$port" != 80 ] && [ $((10#$port)) -ge 1 ] && [ $((10#$port)) -le 65535 ] || continue
        if port_free "$port"; then
            echo "$port"
            return 0
        fi
    done
    die "no port is free for Koma (443, 5443 and 8443 are used by other programs)"
}

# standalone.yml, the front file and the front proxy from front/address.
publish_address() {
    write_address_json
    write_override "$(kv front/address URL)" $(front_ports front/address)
    set_compose_files
    render_now
    open_ports front/address
    rules_again
    dc up -d --no-deps front || die "the front proxy does not start: ./koma logs front"
    front_to web:8080
}

set_compose_files() {
    local files=docker.yml:standalone.yml
    case ":$(env_get COMPOSE_FILE):" in *:koma-authority.yaml:*) files=$files:koma-authority.yaml ;; esac
    [ "$(env_get COMPOSE_FILE)" = "$files" ] || env_set COMPOSE_FILE "$files"
}

# https on the IP address if a certificate comes within two minutes, else http with a warning.
# $1: the address of a setup that was stopped, if any.
first_address() {
    local ip port way why="" answer
    ip=$(find_ip)
    if [ -z "$ip" ] && public_ip "${1:-}"; then ip=$1; fi
    if [ -z "$ip" ] && [ -z "${YES:-}" ] && [ -t 0 ]; then
        say "This server does not have a public address of its own."
        while :; do
            printf 'Its public IP address, if it has one (else press Enter): '
            read -r answer || answer=
            [ -n "$answer" ] && ! public_ip "$answer" || break
            say "That is no public IP address."
        done
        ip=$answer
    fi
    port=$(first_port)
    if [ -z "$ip" ]; then
        why="this server's public address is not known"
        ip=$(machine_ip)
        is_ip "$ip" || die "this server has no IPv4 address"
    elif ! way=$(challenge_way); then
        why="ports 80 and 443 are both used by other programs"
    else
        new_address ip "$(make_url https "$ip" "$port")" "$ip" "" "" "$way"
        mv front/new front/address
        say "getting a certificate for $ip (up to two minutes)..."
        publish_address
        ! wait_certificate front/address "" 24 || return 0
        why=$(certificate_problem front/address)
    fi
    if [ "$port" = 443 ]; then
        port=5443
        ! port_free 80 || port=80
    fi
    new_address http "$(make_url http "$ip" "$port")" "$ip"
    mv front/new front/address
    publish_address
    say ""
    say "No HTTPS yet: $why."
    if public_ip "$ip"; then
        say "Koma starts without protection. Try again: ./koma address retry"
    else
        say "Koma starts without protection, and opens only at $ip. Tell it the public
address of this server: cd $KOMA_DIR && sudo ./koma address ip <address>"
    fi
}

# Setup sees the server from inside: only the person can see that a provider's firewall
# is closed.
say_ports() {
    local port ports="" how
    for port in $(front_ports front/address | tr -d '"'); do ports="$ports ${port%%:*}"; done
    ports=${ports# }
    case $ports in
        *" "*) ports="ports ${ports/ / and }" ;;
        *) ports="port $ports" ;;
    esac
    how=$(partner_link firewallUrl)
    say "If the page does not open from your computer, open $ports in your provider's firewall${how:+ ($how)}."
}

# ---------- setup ----------

setup_secrets() {
    mkdir -p secrets
    dc run --rm -T --no-deps folder 'chown 65532:65532 /secrets && chmod 700 /secrets' >/dev/null
    dc run --rm -T --no-deps tool new-secrets /secrets >/dev/null ||
        die "the secrets could not be made (above)"
    if has runner; then
        dc run --rm -T --no-deps tool runner new-secrets /secrets >/dev/null ||
            die "the runner's secrets could not be made (above)"
    fi
    # docker.yml asks for the file: empty, there is no sign-in client
    if [ ! -f secrets/oidc_client_secret ]; then
        printf '\n' | write_client_secret
    fi
    [ -s secrets/koma_id_key ] || new_install_key
    # data is encrypted with these: on disk before anything is written with them
    sync
}

new_install_key() {
    rm -f secrets/koma_id_key.new
    (umask 077 && openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out secrets/koma_id_key.new 2>/dev/null) ||
        die "the server's key could not be made"
    chown 65532:65532 secrets/koma_id_key.new
    chmod 400 secrets/koma_id_key.new
    mv -f secrets/koma_id_key.new secrets/koma_id_key
}

# This server's id, as the helper's boot part finds it now.
boot_id() {
    "$HELPER" boot id >/dev/null || say "note: the helper could not make this server's id"
    [ -s "$ID_FILE" ] || die "the server helper did not make this server's id"
}

# The version of .env, or the newest: without it there is nothing to check.
standalone_version() {
    if [ ! -f .env ] && [ -f .env.example ]; then cp .env.example .env; fi
    [ -f .env ] || : >.env
    chown root:root .env
    chmod go-w .env
    choose_version "${1:-}"
}

prepare() {
    need_root
    check_system
    [ "$PWD" = "$KOMA_DIR" ] ||
        die "put this folder at $KOMA_DIR and run it there: the server helper starts Koma from there"
    clean_environment
    need_docker
    refuse_other_kind
    own_folder
    check_folder
    check_env_file
    check_compose
    check_images
    lock
    check_server 4
    need_programs
    standalone_version "${1:-}"
    mkdir -p backups secrets front
    chmod 755 front
    fetch_images "$VERSION"
    place_files "$VERSION"
}

setup_standalone() {
    local version="" finished="" kind
    while [ $# -gt 0 ]; do
        case $1 in
            --standalone) ;;
            --yes) YES=1 ;;
            -*) usage ;;
            *) [ -z "$version" ] || usage; version=$1 ;;
        esac
        shift
    done
    if [ -f standalone.yml ]; then
        not_in_koma_terminal
    fi
    prepare "$version"
    [ ! -f "$VAR/first-done" ] || finished=1
    install_helper "$VERSION" first
    : >.standalone
    # a power cut can leave a secret without content, which would be kept for ever
    [ -n "$finished" ] || [ ! -d secrets ] || find secrets -type f -size 0 -exec rm -f {} +
    setup_secrets
    boot_id
    # an image nobody checked may hold the same password on every server
    if [ -n "${KOMA_FIRST:-}" ] && [ ! -f "$IMAGE_MARK" ]; then
        put "$VAR/passwords" off
        say "note: this image was not checked (./koma image-check): the server password does not sign
      in; one-time codes do (./koma login)"
    fi
    if [ -f front/address ]; then repair; fi
    kind=$(kv front/address KIND) || kind=
    # a setup that was stopped asks for the certificate again; a domain somebody chose stays
    case $kind:$finished in
        name:* | uploaded:* | ip:1 | http:1) publish_address ;;
        *) first_address "$(kv front/address IP)" ;;
    esac
    start_helper
    check_settings "$VERSION"
    start_parts
    # parts that ran already may still have the address or the version of before
    # shellcheck disable=SC2086
    dc up -d --no-deps $PARTS
    # shellcheck disable=SC2086
    all_healthy $PARTS || die "Koma did not start (./koma logs)"
    systemctl start koma-rules.service || say "note: the firewall rules of Koma's parts are not in place: ./koma logs helper"
    systemctl start --no-block koma-newest.service || true
    put "$VAR/first-done" "$VERSION"
    systemctl disable -q koma-first.service >/dev/null 2>&1 || true
    say ""
    say "Koma runs: $(kv front/address URL)"
    say_ports
    [ "$(kv front/address KIND)" != http ] ||
        say "It is not protected yet. Make it safe first: ./koma address retry, or ./koma address name <your domain>"
    [ -n "$finished" ] || {
        say "Now keep a copy of ./secrets somewhere safe, apart from the backups. Without it the data is lost:"
        say "  sudo tar -czf koma-secrets.tar.gz secrets .env standalone.yml front"
    }
    if [ -t 1 ] && [ -z "${YES:-}" ]; then
        say ""
        "$HELPER" code login || say "To sign in once: ./koma login"
    else
        if [ "$(cat "$VAR/passwords" 2>/dev/null)" = off ]; then
            say "To sign in: sudo ./koma login"
        else
            say "To sign in: the server's user and password, or once: sudo ./koma login"
        fi
    fi
}

# A partner's image, before it is taken: the images, the program and the units, all off.
image_prepare() {
    local version=""
    while [ $# -gt 0 ]; do
        case $1 in
            --yes) YES=1 ;;
            -*) usage ;;
            *) [ -z "$version" ] || usage; version=$1 ;;
        esac
        shift
    done
    [ ! -f standalone.yml ] || die "Koma is set up here already: an image is made from a server where it is not"
    prepare "$version"
    dc pull -q postgres front >/dev/null 2>&1 || docker image inspect "$(env_get KOMA_POSTGRES_IMAGE)" >/dev/null 2>&1 ||
        die "the images of the database and the front proxy cannot be fetched"
    install_program "$VERSION"
    cp "$LIBEXEC/releases/$VERSION/standalone/units/koma-first.service" "$UNITS/"
    chmod 644 "$UNITS/koma-first.service"
    systemctl daemon-reload
    systemctl enable -q koma-first.service
    say ""
    say "Prepared. Koma sets itself up at the next start of this server, or of a copy of it."
    say "Now clean the server (deploy guide, \"For a partner\") and end with: ./koma image-check"
}

# ---------- one-time codes ----------

login() {
    local what=${1:-login}
    [ -f standalone.yml ] || die "this is for a Koma on your own server (./koma setup --standalone)"
    if [ "$what" = passwords ]; then
        [ $# -eq 2 ] || usage
        case $2 in on | off | ssh) ;; *) usage ;; esac
        put "$VAR/passwords" "$2"
        case $2 in
            on) say "The server password signs in, whatever SSH allows." ;;
            off) say "Only one-time codes sign in." ;;
            ssh) say "The server password signs in where SSH would let it in." ;;
        esac
        return 0
    fi
    case $what in
        login | terminal | firewall | account | update | models | mail) [ $# -le 1 ] || usage ;;
        address)
            [ $# -eq 2 ] || die "say the domain: ./koma login address koma.example.com"
            valid_name "$2" || die "that is no domain name"
            ;;
        *) usage ;;
    esac
    [ -t 1 ] || die "a code is shown only in a terminal: none was made"
    helper_there || die "the server helper is not installed: ./koma setup --standalone"
    [ "$what" != terminal ] ||
        say "This code opens a terminal as ${SUDO_USER:-root}. Type it only where you want one."
    exec "$HELPER" code "$what" ${2:+"$2"}
}

# ---------- a copied server ----------

# The server's address may have changed with the copy: the old one is kept if it still leads
# here.
follow_address() {
    local now name
    now=$(find_ip)
    if [ -z "$now" ]; then
        # behind address translation the machine does not see its public address: the one
        # given before stays, with its domain and certificate
        if public_ip "$(kv front/address IP)"; then
            say "If the public address of this server is another now: ./koma address ip <address>"
            return 0
        fi
        now=$(machine_ip)
    fi
    [ -n "$now" ] && [ "$now" != "$(kv front/address IP)" ] || return 0
    name=$(kv front/address NAME)
    if [ -n "$name" ] && [ -z "$(record_problem "$name" "$now")" ]; then
        put front/address "$(sed "s/^IP=.*/IP=$now/" front/address)"
        rm -f front/redirect
        return 0
    fi
    say "this server has another address now ($now): the address is set up again"
    rm -rf front/redirect front/last
    first_address
}

identity() {
    local what=${1:-} forget="" answer part
    [ $# -eq 1 ] || usage
    case $what in keep | new) ;; *) usage ;; esac
    [ -f standalone.yml ] || die "this is for a Koma on your own server"
    not_in_koma_terminal
    if [ "$what" = keep ]; then
        confirm "This server takes the place of the one it was copied from. Everything goes on.
The old server must be off, or both will lose their sign-in."
    else
        confirm "This is a second server. All sign-ins and phones end, the model key is removed, and
the server gets a new key and certificate account. Data stays."
        say "Remove the saved Git keys and MCP sign-ins too?"
        [ ! -t 0 ] || printf 'Type yes to remove them: '
        IFS= read -r answer || answer=
        [ "$answer" != yes ] || forget=1
    fi
    lock
    repair
    if [ "$what" = new ]; then
        forget_identity "$forget"
    fi
    boot_id
    follow_address
    write_override "$(kv front/address URL)" $(front_ports front/address front/redirect)
    write_address_json
    render_now
    for part in front $PARTS; do
        dc up -d --no-deps "$part" || die "$part does not start: ./koma logs $part"
    done
    # shellcheck disable=SC2086
    all_healthy $PARTS || die "Koma does not start: ./koma logs"
    front_to web:8080
    if helper_there; then start_helper; fi
    say "Koma runs: $(kv front/address URL)"
}

# What names this server, or lets somebody in or spend on its behalf. The data keys stay.
forget_identity() {
    local image
    running postgres || dc up -d --no-deps postgres
    all_healthy postgres || die "the database does not start"
    front_to paused:8080
    # shellcheck disable=SC2086
    dc stop $PARTS
    identity_sql "$1" | admin_sql -d koma -f - >/dev/null || die "the database could not be changed (above)"
    new_install_key
    # the certificate authority's account and what it gave
    image=$(docker inspect -f '{{.Image}}' "$(front_id)" 2>/dev/null) || die "the front proxy is not there: ./koma start"
    dc stop front
    docker run --rm --network none -v koma_certificates:/data "$image" \
        sh -c 'rm -rf /data/caddy/acme /data/caddy/certificates' || die "the certificate account could not be removed"
    rm -rf "${VAR:?}/limits.json" "${VAR:?}/sessions"
}

# $1: set to remove Git keys and MCP sign-ins too.
identity_sql() {
    cat <<'SQL'
BEGIN;
DELETE FROM login_sessions;
DELETE FROM model_access;
SQL
    [ -z "$1" ] || cat <<'SQL'
UPDATE repos SET problem = 'removed' WHERE removed_at IS NULL
    AND connection_id IN (SELECT id FROM repo_connections);
UPDATE repo_origins SET problem = 'removed', updated_at = now()
    WHERE connection_id IN (SELECT id FROM repo_connections);
DELETE FROM repo_connections;
DELETE FROM git_host_keys;
DELETE FROM mcp_oauth_states;
DELETE FROM mcp_oauth;
UPDATE mcp_servers SET state = 'expired', failure = 'signedOut' WHERE auth = 'oauth';
SQL
    echo "COMMIT;"
}

# ---------- what a partner's image must not hold ----------

homes() {
    {
        echo /root
        getent passwd | cut -d: -f6
    } | sort -u | while IFS= read -r home; do
        case $home in / | "") continue ;; esac
        [ -d "$home" ] && printf '%s\n' "$home"
    done
}

image_check() {
    local problems=0 line home file name
    need_root
    clean_environment
    need_docker
    found() {
        problems=$((problems + 1))
        say "  not clean: $1"
    }
    [ -z "$(find secrets -type f 2>/dev/null | head -n 1)" ] || found "secrets/ holds files"
    [ ! -e standalone.yml ] && [ ! -e .standalone ] || found "standalone.yml is there: Koma was set up here"
    [ -z "$(find front -type f 2>/dev/null | head -n 1)" ] || found "front/ holds files"
    [ -z "$(find backups -type f 2>/dev/null | head -n 1)" ] || found "backups/ holds files"
    [ ! -e .host ] && [ ! -e .update ] || found "an update was interrupted (.host or .update)"
    if [ -f .env ]; then
        while IFS= read -r line || [ -n "$line" ]; do
            case $line in
                "" | "#"* | KOMA_VERSION=* | KOMA_IMAGE=* | KOMA_RUNNER_IMAGE=* | KOMA_HELPER_IMAGE=* | \
                    KOMA_POSTGRES_IMAGE=* | KOMA_FRONT_IMAGE=*) ;;
                *) found ".env holds more than the version and image names: ${line%%=*}" ;;
            esac
        done <.env
    fi
    [ -z "$(docker volume ls -q -f name='^koma_')" ] || found "Docker volumes of Koma are there (docker volume ls)"
    [ -z "$(docker ps -aq -f name='^koma-')" ] || found "containers of Koma are there (docker ps -a)"
    [ -z "$(find "$VAR" -mindepth 1 2>/dev/null | head -n 1)" ] || found "$VAR holds the helper's state"
    if [ -s /etc/machine-id ] && [ "$(cat /etc/machine-id)" != uninitialized ]; then
        found "/etc/machine-id is set (truncate -s 0 /etc/machine-id)"
    fi
    [ -z "$(find /etc/ssh -maxdepth 1 -name 'ssh_host_*key*' 2>/dev/null)" ] ||
        found "SSH host keys are there (rm /etc/ssh/ssh_host_*)"
    while IFS= read -r home; do
        for file in .ssh/authorized_keys .ssh/authorized_keys2; do
            [ ! -s "$home/$file" ] || found "$home/$file holds a key"
        done
        for file in .bash_history .sh_history .ash_history .zsh_history .history .python_history \
            .mysql_history .psql_history .lesshst .viminfo .wget-hsts; do
            [ ! -s "$home/$file" ] || found "$home/$file holds history"
        done
        if grep -qsE '"(auth|identitytoken|credsStore|credHelpers)"' "$home/.docker/config.json"; then
            found "$home/.docker/config.json holds a Docker login"
        fi
        for file in .git-credentials .netrc .config/gh/hosts.yml; do
            [ ! -s "$home/$file" ] || found "$home/$file holds a login"
        done
        while IFS= read -r file; do
            found "$file is a private key"
        done < <(find "$home/.ssh" -maxdepth 1 -type f -exec grep -lsE '^-----BEGIN .*PRIVATE KEY' {} + 2>/dev/null)
    done < <(homes)
    # a password hash begins with "$"; locked and no-password entries do not
    while IFS=: read -r name line _; do
        case $line in
            "") found "the account $name has no password at all (passwd -l $name)" ;;
            '!'* | '*'* | x) ;;
            *) found "the account $name has a usable password (passwd -l $name)" ;;
        esac
    done </etc/shadow
    for file in /var/lib/cloud/instance /var/lib/cloud/instances /var/lib/cloud/data/instance-id \
        /var/log/cloud-init.log /var/log/cloud-init-output.log; do
        if { [ -f "$file" ] && [ -s "$file" ]; } ||
            { [ -d "$file" ] && [ -n "$(find "$file/" -mindepth 1 2>/dev/null | head -n 1)" ]; }; then
            found "cloud-init data is left ($file): cloud-init clean --logs"
        fi
    done
    [ -z "$(find /var/log/journal -type f -name '*.journal*' 2>/dev/null | head -n 1)" ] ||
        found "the system journal is there (journalctl --rotate && journalctl --vacuum-time=1s; rm -rf /var/log/journal/*)"
    if [ "$problems" -ne 0 ]; then
        rm -f "$IMAGE_MARK"
        die "$problems things to clean before the image is taken"
    fi
    mkdir -p "$(dirname "$IMAGE_MARK")"
    put "$IMAGE_MARK" "checked $(env_get KOMA_VERSION) $(date -u +%Y-%m-%dT%H:%MZ)" 644
    say "Clean. Shut down now and take the image; do not start the server again before."
}

# ---------- status and logs ----------

# What the next command must be, when something is half done.
standalone_notes() {
    local id
    [ -f "$VAR/first-done" ] || say "setting up was not finished: sudo ./koma setup --standalone"
    id=$(cat "$ID_FILE" 2>/dev/null) || return 0
    grep -qF "KOMA_SERVER_ID: \"$id\"" standalone.yml ||
        say "this server was copied or moved: ./koma identity keep, or ./koma identity new"
}

status_standalone() {
    local unit state="" file
    address_show
    standalone_notes
    if helper_there; then
        for unit in koma-helper.service koma-helper-root.service; do
            state=$(systemctl is-active "$unit" 2>/dev/null || true)
            [ "$state" = active ] || say "  the server helper does not run ($unit is ${state:-unknown}): ./koma logs helper"
        done
        say "server helper: installed"
    else
        say "server helper: not installed"
    fi
    if grep -q '"ok":false' "$VAR/lookups.json" 2>/dev/null; then
        say "Name lookup is blocked for Koma's parts: ./koma logs helper"
    fi
    [ ! -f front/before/address ] ||
        say "a change of the address was interrupted (or still runs): ./koma start finishes or undoes it"
}

logs_helper() {
    exec journalctl -u koma-helper.service -u koma-helper-root.service -u 'koma-helper-term@*' \
        -u koma-boot.service -u koma-rules.service -u koma-first.service -u koma-newest.service \
        -u koma-address.service -u koma-address-watch.service -u koma-update.service \
        -n 200 "$@"
}
