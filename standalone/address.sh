# The address: ./koma address. The same steps whether a person types them or the server
# helper starts them for the page; each step goes into try.json, which the page reads.
# How often and how long we wait: counted, not timed.
RECORD_TRIES=180 # every 10 s: half an hour for the DNS record
CERT_TRIES=36    # every 5 s: three minutes for a certificate
REACH_TRIES=90   # every 10 s: a quarter of an hour for the owner
ADDRESS_PID=/run/koma-address.pid

address() {
    local what=${1:-show}
    [ $# -eq 0 ] || shift
    [ -f standalone.yml ] && [ -f front/address ] ||
        die "this Koma has no address yet: ./koma setup --standalone"
    case $what in
        show) [ $# -eq 0 ] || usage; address_show ;;
        ip) [ $# -le 1 ] || usage; address_ip "${1:-}" ;;
        name) [ $# -eq 1 ] || usage; address_name "$1" terminal ;;
        try)
            [ $# -eq 1 ] || usage
            if is_ip "$1"; then address_ip "$1"; else address_name "$1" page; fi
            ;;
        certificate)
            case $# in
                1) address_uploaded "$1" ;;
                2 | 3) address_certificate "$@" ;;
                *) usage ;;
            esac
            ;;
        http) [ $# -eq 0 ] || usage; address_http ;;
        back) [ $# -eq 0 ] || usage; address_back ;;
        retry) [ $# -eq 0 ] || usage; address_retry ;;
        watch) [ $# -eq 1 ] || usage; address_watch "$1" ;;
        *) usage ;;
    esac
}

days_left() {
    local url port host sni end
    url=$(kv front/address URL)
    case $url in https://*) ;; *) return 1 ;; esac
    port=$(url_port "$url") host=$(url_host "$url")
    sni="-servername $host"
    ! is_ip "$host" || sni=-noservername
    # shellcheck disable=SC2086
    end=$(openssl s_client -connect "127.0.0.1:$port" $sni </dev/null 2>/dev/null |
        openssl x509 -noout -enddate 2>/dev/null | sed -n 's/^notAfter=//p')
    [ -n "$end" ] || return 1
    echo $((($(date -d "$end" +%s) - $(date +%s)) / 86400))
}

address_show() {
    local kind url left
    kind=$(kv front/address KIND) url=$(kv front/address URL)
    case $kind in
        http) say "address: $url  (not protected: no HTTPS)" ;;
        *)
            if left=$(days_left); then
                say "address: $url  (protected; the certificate is good for $left more days, renewed by itself)"
                [ "$kind" != uploaded ] || say "         your own certificate: a new one before it ends, ./koma address certificate"
            else
                say "address: $url  (no certificate answers: ./koma logs front)"
            fi
            ;;
    esac
}

# ---------- the steps the page shows ----------

TRY_NAME= TRY_RECORD= TRY_RANDOM= TRY_URL=

# $1: record, certificate, reach, switching, done, failed; $2: the problem
try_step() {
    [ -n "$TRY_NAME" ] || return 0
    local json="\"name\":\"$TRY_NAME\",\"step\":\"$1\""
    [ -z "$TRY_RECORD" ] || json="$json,\"record\":$TRY_RECORD"
    [ -z "${2:-}" ] || json="$json,\"problem\":\"$(json_text "$2")\""
    # the whole new address, its port too: the page links to it
    [ -z "$TRY_URL" ] || json="$json,\"url\":\"$TRY_URL\""
    [ "$1" != reach ] || json="$json,\"random\":\"$TRY_RANDOM\""
    put "$VAR/try.json" "{$json}"
}

give_up() {
    # the sentence is said even when the disk has no room for the page's copy
    try_step failed "$1" || true
    TRY_NAME=
    die "$1"
}

# A second change takes the place of one that still waits for its DNS record.
one_waiting() {
    local pid
    pid=$(cat "$ADDRESS_PID" 2>/dev/null || true)
    if [ -n "$pid" ] && kill -0 "$pid" 2>/dev/null && grep -qa address "/proc/$pid/cmdline" 2>/dev/null; then
        kill "$pid" 2>/dev/null || true
        while kill -0 "$pid" 2>/dev/null; do sleep 1; done
    fi
    echo $$ >"$ADDRESS_PID"
}

# ---------- a domain's record ----------

# The record's name at the provider: what stands before the registered domain.
record_label() {
    printf '%s\n' "$1" | awk -F. '{
        keep = 2
        if (NF > 2 && length($NF) == 2 && $(NF-1) ~ /^(co|com|net|org|ac|or|go|gov|edu|web|my|sch|biz)$/) keep = 3
        label = ""
        for (i = 1; i <= NF - keep; i++) label = label (i > 1 ? "." : "") $i
        print label == "" ? "@" : label
    }'
}

# What is wrong with the DNS records of $1, which must lead to $2. Nothing if nothing is.
record_problem() {
    local four six
    four=$(addresses_of "$1" | tr '\n' ' ')
    four=${four% }
    # a name with only an IPv4 record answers here with that address in another dress
    six=$(getent ahostsv6 "$1" 2>/dev/null | awk '$1 !~ /^::ffff:/ {print $1}' | sort -u | head -n 1)
    if [ -z "$four" ]; then
        echo "there is no record for this domain yet"
    elif [ "$four" != "$2" ]; then
        echo "the domain leads to $four, not to this server (a proxy in between, such as Cloudflare, does not work)"
    elif [ -n "$six" ]; then
        echo "the domain also has an IPv6 record (AAAA) that leads elsewhere: remove it"
    fi
}

wait_record() {
    local name=$1 ip=$2 problem="" said="" i
    TRY_RECORD="{\"type\":\"A\",\"name\":\"$(record_label "$name")\",\"value\":\"$ip\"}"
    for ((i = 0; i < RECORD_TRIES; i++)); do
        problem=$(record_problem "$name" "$ip")
        [ -n "$problem" ] || return 0
        try_step record "$problem"
        if [ "$problem" != "$said" ]; then
            say "At the company where you got your domain, make this record:"
            say "  type A    name $(record_label "$name")    value $ip"
            say "Waiting for it ($problem). Ctrl+C stops; nothing is changed yet."
            said=$problem
        fi
        sleep 10
    done
    give_up "the record did not appear: $problem"
}

# ---------- the certificate, and the owner's own browser ----------

front_id() { dc ps -q front; }

# The front with the ports of standalone.yml, reading front/Caddyfile.
front_up() {
    dc up -d --no-deps front || die "the front proxy does not start: ./koma logs front"
    front_to web:8080
}

# The certificate, tried for real through the front. $1: the address file, $2: the word the
# front answers with, or nothing for "any answer".
certificate_there() {
    local url host port trust=() said
    url=$(kv "$1" URL)
    host=$(url_host "$url") port=$(url_port "$url")
    [ ! -f front/acme-roots.pem ] || trust=(--cacert front/acme-roots.pem)
    # your own certificate was checked when you gave it
    [ "$(kv "$1" KIND)" != uploaded ] || trust=(-k)
    if [ -n "${2:-}" ]; then
        said=$(curl -sS --max-time 10 ${trust[@]+"${trust[@]}"} --connect-to "::127.0.0.1:" \
            "https://$host:$port/.well-known/koma/check-$2" 2>/dev/null) && [ "$said" = "koma-$2" ]
    else
        curl -sS -o /dev/null --max-time 10 ${trust[@]+"${trust[@]}"} --connect-to "::127.0.0.1:" \
            "https://$host:$port/.well-known/koma/check" 2>/dev/null
    fi
}

wait_certificate() {
    local i
    for ((i = 0; i < ${3:-$CERT_TRIES}; i++)); do
        ! certificate_there "$1" "$2" || return 0
        sleep 5
    done
    return 1
}

# Why no certificate came, in one sentence, from what the front wrote.
certificate_problem() {
    local said port=80 until
    [ "$(kv "$1" CHALLENGE)" != alpn ] || port=443
    said=$(docker logs --since 10m "$(front_id)" 2>&1 | tail -n 300 || true)
    case $said in
        *rateLimited* | *"too many certificates"* | *"too many failed"*)
            until=$(grep -oE 'retry after [0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}' <<<"$said" | tail -n 1 || true)
            until=${until#retry after }
            echo "the certificate authority's limit is reached: try again $([ -n "$until" ] && echo "after $until UTC" || echo later)" ;;
        # these two never reach the authority, and no port is at fault
        *"dial tcp: lookup"*) echo "this server cannot look up names: look at its DNS settings" ;;
        *"not yet valid"*) echo "the clock of this server is wrong: set it (timedatectl), then try again" ;;
        *"Timeout during connect"* | *"Connection refused"* | *"rror getting validation data"* | *"urn:ietf:params:acme:error:connection"*)
            echo "port $port does not reach this server from the internet: open it at your provider" ;;
        *) echo "no certificate came; port $port must be reachable from the internet (./koma logs front)" ;;
    esac
}

# Only the owner's own browser proves that the way from outside is open.
wait_reach() {
    local url since i
    url="$(kv front/new URL)/.well-known/koma/reach/$TRY_RANDOM"
    since=$(date +%s)
    try_step reach
    say ""
    say "Open this once in a browser on your own computer, so that we know it works:"
    # shown to a person; the log of the machine does not need it
    if [ -t 1 ]; then say "  $url"; else say "  (the address is on the page that asked)"; fi
    say "Waiting..."
    rm -f "${VAR:?}/seen"
    for ((i = 0; i < REACH_TRIES; i++)); do
        # Koma's web part tells the helper; without one, the front's log says it
        [ "$(cat "$VAR/seen" 2>/dev/null)" != "$TRY_RANDOM" ] || return 0
        if docker logs --since "$since" "$(front_id)" 2>&1 |
            grep -q "\"uri\":\"/.well-known/koma/reach/$TRY_RANDOM\""; then
            return 0
        fi
        sleep 10
    done
    give_up "port $(url_port "$url") does not arrive: look at your provider's firewall; nothing was switched"
}

# ---------- switching ----------

new_address() {
    put front/new "KIND=$1
URL=$2
IP=$3
NAME=${4:-}
CERT=${5:-}
CHALLENGE=${6:-}"
}

# What the helper reads of the address in use.
write_address_json() {
    local name json
    name=$(kv front/address NAME)
    json="{\"kind\":\"$(kv front/address KIND)\",\"url\":\"$(kv front/address URL)\",\"ip\":\"$(kv front/address IP)\""
    [ -z "$name" ] || json="$json,\"name\":\"$name\""
    put "$VAR/address.json" "$json,\"since\":$(date +%s)}"
}

# A change of the address cannot take people's files along when they are only in browsers.
storage_allows() {
    [ "$(setting_get KOMA_STORAGE)" != browser ] ||
        give_up "files are kept only in people's browsers (KOMA_STORAGE: browser), and they belong to the
      old address: the address cannot be changed while that is set"
}

# Where the firewall is on, the new ports are opened in it too, marked as Koma's.
open_ports() {
    local port
    command -v ufw >/dev/null 2>&1 || return 0
    ufw status 2>/dev/null | grep -q '^Status: active' || return 0
    for port in $(front_ports "$@" | tr -d '"' | tr ' ' '\n' | cut -d: -f1); do
        ufw allow "$port/tcp" comment koma >/dev/null 2>&1 || true
    done
}

# Koma's own table: the helper writes it, with the ports the address needs.
rules_again() {
    [ ! -x "$HELPER" ] || "$HELPER" boot rules >/dev/null 2>&1 || true
}

# Kept while a change is made, so that it can be undone at any moment.
save_before() {
    local file
    rm -rf front/before front/before.new
    mkdir -p front/before.new
    for file in front/address front/redirect standalone.yml "$VAR/address.json"; do
        [ ! -f "$file" ] || cp -p "$file" "front/before.new/${file##*/}"
    done
    mv front/before.new front/before
}

# shellcheck disable=SC2329 # undone by name, and by repair
undo_address() {
    local part
    [ -d front/before ] || return 0
    copy front/before/address front/address
    rm -f front/redirect front/new
    [ ! -f front/before/redirect ] || copy front/before/redirect front/redirect
    copy front/before/standalone.yml standalone.yml
    [ ! -f front/before/address.json ] || copy front/before/address.json "$VAR/address.json"
    render_now
    for part in $PARTS; do
        if [ "$(ids "$part" | grep -c .)" -gt 1 ]; then
            remove_new
            break
        fi
    done
    if running front; then front_up; fi
    rm -rf front/before.gone
    mv front/before front/before.gone
    rm -rf front/before.gone
    drop_unused_certificates
    [ -z "$TRY_NAME" ] || try_step failed "${PROBLEM:-it was stopped}"
    say "the address is as before: $(kv front/address URL)"
}

commit_address() {
    rm -rf front/last
    mv front/before front/last
    drop_unused_certificates
}

# Uploaded certificates that no address names any more.
drop_unused_certificates() {
    local file name
    for file in front/own-*.pem; do
        [ -e "$file" ] || continue
        name=${file#front/}
        grep -qs "^CERT=${name%.pem}\$" front/address front/redirect front/last/address ||
            rm -f "$file" "${file%.pem}.key"
    done
}

# What an interrupted change left: it is committed if Koma runs with the new address,
# else undone.
address_repair() {
    local id
    [ -d front/before ] || return 0
    id=$(ids web | head -n 1)
    if [ -n "$id" ] && docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$id" |
        grep -qx "KOMA_PUBLIC_URL=$(kv front/address URL)" &&
        ! grep -qx "URL=$(kv front/address URL)" front/before/address; then
        commit_address
    else
        say "a change of the address was interrupted: putting the old one back"
        # it is not what the command at hand does: the page is not told that this failed
        TRY_NAME= undo_address
    fi
}

every_part_runs() {
    local part
    for part in $PARTS; do
        [ "$(ids "$part" | grep -c .)" -eq 1 ] && running "$part" || return 1
    done
}

# Makes front/new the address: the parts of Koma are replaced beside the running ones.
switch_address() {
    local url version
    url=$(kv front/new URL)
    # nothing sends people on to http: without a certificate https cannot do that
    if [ "$(url_scheme "$url")" = http ] || sites_clash front/address front/new; then
        rm -f front/redirect
    else
        copy front/address front/redirect
    fi
    mv -f front/new front/address
    write_override "$url" $(front_ports front/address front/redirect)
    write_address_json
    version=$(version_now)
    if every_part_runs; then
        check_settings "$version"
        local mark
        mark=$(fingerprint) || die "the secrets cannot be looked at (above)"
        # the front changes once the new parts are ready
        BEFORE_SWITCH=render_now
        swap_parts "$version" "$version"
        BEFORE_SWITCH=
        printf '%s\n' "$mark" >.applied
    else
        render_now
        [ -z "$(ids web)" ] || dc up -d --no-deps $PARTS
    fi
    # from here on the new address stays
    UNDO=
    commit_address
    if running front; then front_up; fi
}

# The new address in front/new: checked beside the old one, then switched to.
# $1: "reach" when the owner's browser must show that it arrives, $2: "watch" to go back
# by itself when nobody signs in there.
change_address() {
    local reach=${1:-} watch=${2:-}
    # whoever wrote front/new holds the lock since before: nothing else writes it meanwhile
    [ -f front/new ] || die "nothing to change to"
    TRY_URL=$(kv front/new URL)
    save_before
    UNDO=undo_address
    stop_watch
    open_ports front/address front/new
    if [ "$(kv front/new KIND)" != http ]; then
        try_step certificate
        TRY_RANDOM=$(random_word)
        say "getting the certificate..."
        write_override "$(kv front/address URL)" $(front_ports front/address front/new)
        if sites_clash front/address front/new; then
            render_front front/new "wellknown $TRY_RANDOM"
        else
            render_front front/address full front/new "wellknown $TRY_RANDOM"
        fi
        rules_again
        front_up
        wait_certificate front/new "$TRY_RANDOM" || give_up "$(certificate_problem front/new)"
        [ "$reach" != reach ] || wait_reach
    fi
    try_step switching
    switch_address
    rules_again
    try_step done
    say "Koma is now at $(kv front/address URL). Everybody signs in again."
    if [ "$watch" = watch ]; then watch_new; fi
}

# A watch of an earlier change would undo this one.
stop_watch() { systemctl stop koma-address-watch.service >/dev/null 2>&1 || true; }

# The second net: nobody signed in at the new address within a quarter of an hour, then it
# goes back. In a unit of its own, so that it outlives this terminal.
watch_new() {
    if command -v systemd-run >/dev/null 2>&1 &&
        systemd-run --unit=koma-address-watch --collect "$KOMA_DIR/koma" address watch "$(date +%s)" >/dev/null 2>&1; then
        say "Sign in there within 15 minutes, else Koma goes back to the address before."
    fi
}

signed_in_since() {
    local host
    host=$(url_host "$(kv front/address URL)")
    docker logs --since "$1" "$(front_id)" 2>&1 |
        grep "\"host\":\"$host[\":]" |
        grep -qE '"uri":"/api/me".*"status":200|"uri":"/api/standalone/login(/code)?".*"status":204'
}

address_watch() {
    local since=$1 url i
    case $since in "" | *[!0-9]*) usage ;; esac
    url=$(kv front/address URL)
    for ((i = 0; i < REACH_TRIES; i++)); do
        [ "$(kv front/address URL)" = "$url" ] || return 0
        ! signed_in_since "$since" || return 0
        sleep 10
    done
    # a backup or another command at work is waited for, not given up on
    while at_work >/dev/null; do sleep 10; done
    [ "$(kv front/address URL)" = "$url" ] || return 0
    ! signed_in_since "$since" || return 0
    say "nobody signed in at the new address within 15 minutes: going back"
    WATCHING=1
    address_back
}

# ---------- the commands ----------

# 443 if it is free, else the one in use, else another of ours. A page builds the link to the
# new address on the port Koma has now, so what a page started keeps that port.
https_port() {
    local port now first=443
    now=$(url_port "$(kv front/address URL)")
    if [ "$PAGE_JOB" = address ] && [ "$(url_scheme "$(kv front/address URL)")" = https ]; then first=$now; fi
    for port in "$first" 443 "$now" 5443 8443; do
        [ "$port" != 80 ] || continue
        if port_free "$port"; then
            echo "$port"
            return 0
        fi
    done
    return 1
}

address_name() {
    local name from=$2 ip port way
    name=$(printf '%s' "$1" | tr 'A-Z' 'a-z')
    name=${name%.}
    valid_name "$name" || die "that is no domain name, such as koma.example.com"
    ip=$(kv front/address IP)
    public_ip "$ip" || die "this server's public address is not known: ./koma address ip <address> first"
    storage_allows
    if [ "$from" = terminal ]; then
        say ""
        say "    $(printf '%s' "$name" | tr 'a-z' 'A-Z' | sed 's/./& /g')"
        say ""
        confirm "Koma moves to this domain: $name. Everybody signs in again."
    fi
    one_waiting
    TRY_NAME=$name
    wait_record "$name" "$ip"
    rm -f "$ADDRESS_PID"
    lock
    repair
    ip=$(kv front/address IP)
    way=$(challenge_way) || give_up "ports 80 and 443 are both used by another program: free one of them"
    port=$(https_port) || give_up "no port is free for HTTPS"
    new_address name "$(make_url https "$name" "$port")" "$ip" "$name" "" "$way"
    change_address reach watch
}

# $1: the public address, or nothing for this machine's own
address_ip() {
    local ip=${1:-} port way
    [ -n "$ip" ] || ip=$(find_ip)
    [ -n "$ip" ] || ip=$(kv front/address IP)
    public_ip "$ip" || die "HTTPS needs a public address, and $ip is not one: ./koma address ip <public address>"
    storage_allows
    TRY_NAME=$ip TRY_RECORD=
    lock
    repair
    way=$(challenge_way) || give_up "ports 80 and 443 are both used by another program: free one of them"
    port=$(https_port) || give_up "no port is free for HTTPS"
    new_address ip "$(make_url https "$ip" "$port")" "$ip" "" "" "$way"
    change_address reach watch
}

address_http() {
    local ip port
    ip=$(kv front/address IP)
    is_ip "$ip" || die "this server's address is not known: ./koma address ip <address>"
    storage_allows
    confirm "Without HTTPS, others on the way can read what you type and see. Terminal and firewall
stay locked. Koma goes to http."
    lock
    repair
    port=$(url_port "$(kv front/address URL)")
    if [ "$port" = 443 ]; then
        port=5443
        ! port_free 80 || port=80
    fi
    new_address http "$(make_url http "$ip" "$port")" "$ip"
    change_address
}

address_back() {
    [ -f front/last/address ] || die "there is no address before this one"
    lock
    repair
    [ -f front/last/address ] || die "there is no address before this one"
    cp front/last/address front/new
    storage_allows
    save_before
    UNDO=undo_address
    [ -n "$WATCHING" ] || stop_watch
    open_ports front/address front/new
    if [ "$(kv front/new KIND)" != http ] && running front; then
        write_override "$(kv front/address URL)" $(front_ports front/address front/new)
        if sites_clash front/address front/new; then
            render_front front/new "wellknown $(random_word)"
        else
            render_front front/address full front/new "wellknown $(random_word)"
        fi
        front_up
    fi
    switch_address
    rules_again
    say "Koma is at $(kv front/address URL) again. Everybody signs in again."
}

# Once more the certificate for the IP address; with a certificate, once more a renewal.
address_retry() {
    local ip port way
    case $(kv front/address KIND) in
        http)
            ip=$(kv front/address IP)
            # the machine or the partner's file may know a public one by now
            public_ip "$ip" || ip=$(find_ip)
            # set first: the page's "Try again" is told why nothing happens
            TRY_NAME=${ip:-$(kv front/address IP)} TRY_RECORD=
            public_ip "$ip" || give_up "HTTPS needs a public address: ./koma address ip <address>"
            storage_allows
            lock
            repair
            way=$(challenge_way) || give_up "ports 80 and 443 are both used by another program: free one of them"
            port=$(https_port) || give_up "no port is free for HTTPS"
            new_address ip "$(make_url https "$ip" "$port")" "$ip" "" "" "$way"
            change_address "" watch
            ;;
        *)
            lock
            repair
            dc restart front >/dev/null || die "the front proxy does not start: ./koma logs front"
            front_to web:8080
            wait_certificate front/address "" || die "$(certificate_problem front/address)"
            say "the certificate answers"
            ;;
    esac
}

# Your own certificate: chain and key in PEM. $1: chain, $2: key, $3: the domain if the
# certificate names more than one.
check_certificate() {
    local chain=$1 key=$2 name=$3 work leaf
    [ -s "$chain" ] && [ "$(wc -c <"$chain")" -le 131072 ] || give_up "the certificate file is missing or too large"
    [ -s "$key" ] && [ "$(wc -c <"$key")" -le 131072 ] || give_up "the key file is missing or too large"
    leaf=$(openssl x509 -in "$chain" 2>/dev/null) || give_up "the certificate file holds no certificate in PEM form"
    work=$(openssl pkey -in "$key" -passin pass: -pubout 2>/dev/null) ||
        give_up "the key cannot be read (a key with a passphrase is not accepted)"
    [ "$(printf '%s\n' "$leaf" | openssl x509 -noout -pubkey)" = "$work" ] ||
        give_up "the key does not belong to the certificate"
    printf '%s\n' "$leaf" | openssl x509 -noout -ext subjectAltName 2>/dev/null | grep -q 'DNS:' ||
        give_up "the certificate names no domain"
    printf '%s\n' "$leaf" | openssl x509 -noout -checkhost "$name" | grep -q 'does match' ||
        give_up "the certificate is not for $name"
    printf '%s\n' "$leaf" | openssl x509 -noout -checkend 604800 >/dev/null ||
        give_up "the certificate ends within 7 days"
    printf '%s\n' "$leaf" | openssl verify -purpose sslserver -untrusted "$chain" >/dev/null 2>&1 ||
        give_up "the certificate is not valid now, or its chain is not complete"
}

certificate_name() {
    openssl x509 -in "$1" -noout -ext subjectAltName 2>/dev/null |
        tr ',' '\n' | sed -n 's/^ *DNS:\([^*]*\)$/\1/p' | head -n 1
}

# $1: chain, $2: key, $3: the domain
use_certificate() {
    local name ip stored port
    name=$(printf '%s' "$3" | tr 'A-Z' 'a-z')
    valid_name "$name" || give_up "that is no domain name"
    TRY_NAME=$name TRY_RECORD=
    check_certificate "$1" "$2" "$name"
    ip=$(kv front/address IP)
    public_ip "$ip" || give_up "this server's public address is not known: ./koma address ip <address> first"
    storage_allows
    one_waiting
    wait_record "$name" "$ip"
    rm -f "$ADDRESS_PID"
    lock
    repair
    ip=$(kv front/address IP)
    port=$(https_port) || give_up "no port is free for HTTPS"
    stored=own-$(random_word | cut -c1-8)
    mkdir -p front
    (umask 077 && cat "$1" >"front/$stored.pem" && cat "$2" >"front/$stored.key")
    # the upload's copy of the key goes now, not when we are done waiting
    [ -z "${CERT_WORK:-}" ] || rm -rf "$CERT_WORK"
    new_address uploaded "$(make_url https "$name" "$port")" "$ip" "$name" "$stored"
    change_address reach watch
}

address_certificate() {
    [ -f "$1" ] && [ -f "$2" ] || die "no such file (give the full path): $1 $2"
    local name=${3:-}
    [ -n "$name" ] || name=$(certificate_name "$1")
    [ -n "$name" ] || die "say the domain too: ./koma address certificate <chain> <key> <domain>"
    use_certificate "$1" "$2" "$name"
}

# From the page: the helper put chain and key into its upload folder. They do not stay there.
address_uploaded() {
    CERT_WORK=$(mktemp -d)
    trap 'rm -rf "$CERT_WORK"' EXIT
    if [ -f "$VAR/upload/chain.pem" ] && [ -f "$VAR/upload/key.pem" ]; then
        (umask 077 && cp "$VAR/upload/chain.pem" "$CERT_WORK/chain.pem" &&
            cp "$VAR/upload/key.pem" "$CERT_WORK/key.pem")
    fi
    rm -f "$VAR/upload/chain.pem" "$VAR/upload/key.pem"
    TRY_NAME=$(json_text "$1")
    [ -f "$CERT_WORK/key.pem" ] || give_up "the certificate did not arrive: send it again"
    use_certificate "$CERT_WORK/chain.pem" "$CERT_WORK/key.pem" "$1"
}
