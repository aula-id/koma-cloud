# The front proxy and standalone.yml, written from the address (deploy/STANDALONE.md).
#
# front/address        the address in use: KIND, URL, IP, NAME, CERT (an uploaded one)
# front/redirect       the address before it, which sends pages on
# front/last/          the last address that worked, for `address back`

ACME_DIRECTORY=https://acme-v02.api.letsencrypt.org/directory

# The parts of an address given as a URL.
url_scheme() { printf '%s' "${1%%://*}"; }
url_host() {
    local rest=${1#*://}
    printf '%s' "${rest%%:*}"
}
url_port() {
    local rest=${1#*://}
    case $rest in
        *:*) printf '%s' "${rest##*:}" ;;
        *) case $1 in https://*) printf 443 ;; *) printf 80 ;; esac ;;
    esac
}
# $1: scheme, $2: host, $3: port
make_url() {
    case $1:$3 in
        https:443 | http:80) printf '%s://%s' "$1" "$2" ;;
        *) printf '%s://%s:%s' "$1" "$2" "$3" ;;
    esac
}

# Whether another program listens there: what our own front publishes is ours.
port_free() {
    listening "$1" || return 0
    local id
    id=$(dc ps -q front 2>/dev/null || true)
    [ -n "$id" ] || return 1
    docker port "$id" 2>/dev/null | grep -q -- "-> .*:$1\$"
}

# Which check of the certificate authority can arrive: it comes on port 80, else on 443.
challenge_way() {
    if port_free 80; then
        echo http
    elif port_free 443; then
        echo alpn
    else
        return 1
    fi
}

# A site of the front. $1: the address file, $2: full, wellknown, redirect <url>, $3: a word
site() {
    local file=$1 body=$2 extra=${3:-} url kind cert host
    url=$(kv "$file" URL) kind=$(kv "$file" KIND) cert=$(kv "$file" CERT)
    host=$(url_host "$url")
    printf '\n%s://%s:%s {\n' "$(url_scheme "$url")" "$host" "$(url_port "$url")"
    case $kind in
        http) ;;
        uploaded) printf '\ttls /etc/koma/%s.pem /etc/koma/%s.key\n' "$cert" "$cert" ;;
        *)
            printf '\ttls {\n\t\tissuer acme {\n\t\t\tdir %s\n' "$(acme_directory)"
            [ "$kind" != ip ] || printf '\t\t\tprofile shortlived\n'
            case $(kv "$file" CHALLENGE) in
                alpn) printf '\t\t\tdisable_http_challenge\n' ;;
                *) printf '\t\t\tdisable_tlsalpn_challenge\n' ;;
            esac
            [ ! -f front/acme-roots.pem ] || printf '\t\t\ttrusted_roots /etc/koma/acme-roots.pem\n'
            printf '\t\t}\n\t}\n'
            ;;
    esac
    printf '\timport watched\n\timport down\n'
    case $body in
        full) printf '\timport koma\n' ;;
        wellknown)
            printf '\thandle /.well-known/koma/check-%s {\n\t\trespond "koma-%s" 200\n\t}\n' "$extra" "$extra"
            printf '\thandle /.well-known/koma/* {\n\t\timport proxy\n\t}\n'
            printf '\thandle {\n\t\theader Refresh 5\n\t\theader Cache-Control no-store\n'
            printf '\t\trespond "Koma is moving here. This page opens by itself." 503\n\t}\n'
            ;;
        redirect)
            printf '\thandle /.well-known/koma/* {\n\t\timport proxy\n\t}\n'
            printf '\t@api path /api/*\n\thandle @api {\n\t\trespond 404\n\t}\n'
            printf '\thandle {\n\t\tredir %s{uri} 302\n\t}\n' "$extra"
            ;;
    esac
    printf '}\n'
}

acme_directory() {
    env_get KOMA_ACME_DIRECTORY | grep . || printf '%s\n' "$ACME_DIRECTORY"
}

# Two sites that one server cannot hold: the same address and port, or one port spoken
# to with and without TLS.
sites_clash() {
    local one two
    one=$(kv "$1" URL) two=$(kv "$2" URL)
    [ "$(url_port "$one")" = "$(url_port "$two")" ] || return 1
    [ "$(url_scheme "$one")" != "$(url_scheme "$two")" ] || [ "$(url_host "$one")" = "$(url_host "$two")" ]
}

# What stands in the global block for one HTTPS port: somebody who types http:// there is
# sent on. Never for port 80, where the certificate authority knocks: it would be sent on too.
https_port_block() {
    printf '\tservers :%s {\n\t\tprotocols h1 h2\n' "$1"
    printf '\t\tlistener_wrappers {\n\t\t\thttp_redirect\n\t\t\ttls\n\t\t}\n\t}\n'
}

# A server that does not know its public address is opened by one that is not its site: it
# would answer with an empty page. $1: the port.
unknown_address_site() {
    printf '\nhttp://:%s {\n\trespond "Koma does not know the public address of this server yet. On the server, run: cd %s && sudo ./koma address ip <its public IP address>" 200\n}\n' \
        "$1" "$KOMA_DIR"
}

# Writes front/Caddyfile from pairs of "address file" "body[ word]".
render_front() {
    local args=("$@") i file body url port sni="" ports=" " blocks="" unknown=""
    for ((i = 0; i < ${#args[@]}; i += 2)); do
        file=${args[i]}
        url=$(kv "$file" URL) port=$(url_port "$(kv "$file" URL)")
        if [ "$(url_scheme "$url")" = https ]; then
            case $ports in
                *" $port "*) ;;
                *) ports="$ports$port " blocks="$blocks$(https_port_block "$port")"$'\n' ;;
            esac
        elif [ "${args[i + 1]}" = full ] && ! public_ip "$(url_host "$url")"; then
            unknown=$port
        fi
        if [ "$(kv "$file" KIND)" = ip ]; then sni="default_sni $(url_host "$url")"; fi
    done
    mkdir -p front
    {
        BLOCKS=${blocks%$'\n'} awk -v sni="$sni" '
            /@default_sni@/ { if (sni != "") print "\t" sni; next }
            /@https_ports@/ { if (ENVIRON["BLOCKS"] != "") print ENVIRON["BLOCKS"]; next }
            { print }
        ' standalone/front.caddy
        for ((i = 0; i < ${#args[@]}; i += 2)); do
            body=${args[i + 1]}
            # shellcheck disable=SC2086
            site "${args[i]}" $body
        done
        [ -z "$unknown" ] || unknown_address_site "$unknown"
    } >front/Caddyfile.new &&
        chmod 600 front/Caddyfile.new &&
        mv -f front/Caddyfile.new front/Caddyfile
}

# The front as it is when nothing changes: the address, and the one before it sends on.
render_now() {
    if [ -f front/redirect ] && ! sites_clash front/address front/redirect; then
        render_front front/address full front/redirect "redirect $(kv front/address URL)"
    else
        render_front front/address full
    fi
}

# The ports the front publishes for these address files. A challenge port that another
# program has is not asked for: its certificate then comes another way.
front_ports() {
    local file url ports="" port
    for file in "$@"; do
        [ -f "$file" ] || continue
        url=$(kv "$file" URL)
        ports="$ports $(url_port "$url")"
        case $(kv "$file" KIND) in
            ip | name)
                if [ "$(kv "$file" CHALLENGE)" = alpn ]; then ports="$ports 443"; else ports="$ports 80"; fi
                ;;
        esac
    done
    for port in $(printf '%s\n' $ports | sort -n -u); do
        # quoted, or a YAML reader takes 80:80 for a number
        printf '"%s:%s" ' "$port" "$port"
    done
}

# standalone.yml: what differs from docker.yml. $1: the address people open, $2...: the ports.
write_override() {
    local url=$1 id ports partner="" port
    shift
    id=$(cat "$ID_FILE" 2>/dev/null) || die "this server's id is not there: ./koma setup --standalone"
    case $id in
        "" | *[!0-9a-f]*) die "$ID_FILE does not hold an id of this server" ;;
    esac
    for port in "$@"; do ports="${ports:+$ports, }$port"; done
    write_partner
    [ ! -f front/partner.json ] || partner="
      - ./front/partner.json:/etc/koma/partner.json:ro"
    cat >standalone.yml.new <<YML ||
# Written by ./koma: do not edit, the next change writes it anew. Your settings stay in
# docker.yml and .env.
x-standalone: &standalone
  KOMA_INSTALL: "standalone"
  KOMA_PUBLIC_URL: "$url"
  KOMA_SERVER_ID: "$id"
  # a Koma of your own has no sign-in provider
  KOMA_OIDC_ISSUER: ""
  KOMA_OIDC_CLIENT_ID: ""
  KOMA_OIDC_BUTTON_NAME: ""
  KOMA_OIDC_SCOPES: ""
  KOMA_ORGS_ENDPOINT: ""

x-id: &id /run/koma-server-id:/run/koma-server-id:ro

services:
  front:
    ports: !override [$ports]
    command: [caddy, run, --config, /etc/koma/Caddyfile, --adapter, caddyfile]
    volumes: ["./front:/etc/koma:ro"]
  web:
    environment:
      <<: *standalone
      KOMA_PARTNER_FILE: /etc/koma/partner.json
      KOMA_ID_KEY_FILE: /run/secrets/koma_id_key
    volumes:
      - *id
      # the server helper's socket: for this part alone
      - /run/koma-helper/web:/run/koma-helper/web$partner
    secrets: [koma_id_key]
  work:
    environment: *standalone
    volumes: [*id]
  git:
    environment: *standalone
    volumes: [*id]
  live:
    environment: *standalone
    volumes: [*id]
  migrate:
    environment: *standalone
    volumes: [*id]

secrets:
  koma_id_key: { file: ./secrets/koma_id_key }
YML
        die "standalone.yml cannot be written (is the disk full? df -h)"
    chmod 644 standalone.yml.new && mv -f standalone.yml.new standalone.yml
}

# What the partner who sells this server may say: a name and two links. Only those, and
# only https links, reach the web part.
partner_get() { json_get /etc/koma/partner.json "$1"; }

write_partner() {
    local name help firewall fields=""
    name=$(json_text "$(partner_get name)" | cut -c1-60)
    help=$(partner_link helpUrl)
    firewall=$(partner_link firewallUrl)
    [ -z "$name" ] || fields="\"name\":\"$name\""
    [ -z "$help" ] || fields="${fields:+$fields,}\"helpUrl\":\"$help\""
    [ -z "$firewall" ] || fields="${fields:+$fields,}\"firewallUrl\":\"$firewall\""
    mkdir -p front
    if [ -n "$fields" ]; then
        put front/partner.json "{$fields}" 644
    else
        rm -f front/partner.json
    fi
}

partner_link() {
    local link
    link=$(partner_get "$1")
    case $link in
        https://*[!A-Za-z0-9._~:/?#@%\&=+,\;-]*) ;;
        https://?*) printf '%s' "$link" ;;
    esac
}
