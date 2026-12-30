# The images of a release, the host files and the server helper. A Koma on your own server
# takes its three images from our registry only, and checks them before anything of them is
# run or put in place: from the internet against the checksum file of the version on our
# GitHub, from a folder against its SHA256SUMS. A release's set is in the helper's image
# (helper.Dockerfile): host-files (the version and a SHA-256 for every file), the script,
# docker.yml, firewall.sh, the seccomp profile, standalone/, and the program of that
# processor. The image is never started: the set is copied out, checked, and only then put
# in place.

UNITS=/etc/systemd/system
HELPER_UNITS="koma-helper-term.socket koma-helper.service koma-helper-root.service koma-newest.timer
koma-firewall-early.service"

OURS=ghcr.io/aula-id
CHECKSUMS=https://raw.githubusercontent.com/aula-id/koma-cloud/main/checksums

helper_repository() { echo "$OURS/koma-helper"; }

# ---------- only ours ----------

another_place() {
    die "a Koma of your own takes its images only from our GitHub ($OURS): take $1; nothing was changed"
}

# Nothing may name another place for one of the three images.
check_images() {
    local pair name image file
    file=$(env_file)
    for pair in KOMA_IMAGE:koma-cloud KOMA_RUNNER_IMAGE:koma-code-executor KOMA_HELPER_IMAGE:koma-helper; do
        name=${pair%:*} image=$OURS/${pair#*:}
        [ -z "${!name:-}" ] || [ "${!name}" = "$image" ] || another_place "$name out of the environment"
        [ -n "$file" ] || continue
        ! grep -E "^[[:space:]]*(export[[:space:]]+)?$name[[:space:]]*[=:]" "$file" | grep -qvxF "$name=$image" ||
            another_place "$name out of $file"
    done
    check_composed "$file"
}

# Compose itself says which images it would start, however a file writes them. Those of the
# database and the front proxy may be anything. $1: the file of settings, or empty.
check_composed() {
    local files="" name profiles composed="" wrong
    if [ -n "$1" ]; then
        for name in $(sed -n 's/^COMPOSE_FILE=//p' "$1" | tail -n 1 | tr : ' '); do
            [ ! -f "$name" ] || files=$files${files:+:}$name
        done
    fi
    files=${files:-docker.yml}
    # services of a profile are left out unless it is named
    set --
    if profiles=$(KOMA_VERSION=0.0.0 COMPOSE_FILE=$files docker compose config --profiles); then
        for name in $profiles; do set -- "$@" --profile "$name"; done
        composed=$(KOMA_VERSION=0.0.0 COMPOSE_FILE=$files docker compose "$@" config) || composed=
    fi
    [ -n "$composed" ] || die "Docker Compose cannot read docker.yml and the files beside it (above); nothing was changed"
    wrong=$(printf '%s\n' "$composed" | awk -v cloud="$OURS/koma-cloud:0.0.0" \
        -v runner="$OURS/koma-code-executor:0.0.0" '
        function judge() {
            if (name != "" && name !~ /^(front|folder|postgres)$/ && image != (name == "runner" ? runner : cloud)) print name
            name = ""
        }
        /^[^ ]/ { judge(); inside = ($0 == "services:"); next }
        inside && /^  [^ ]/ { judge(); name = $1; sub(/:$/, "", name); image = ""; next }
        inside && /^    image: / { image = $2 }
        END { judge() }')
    [ -z "$wrong" ] || another_place "your own image of $(echo $wrong) out of docker.yml and the files beside it"
}

is_version() {
    case $1 in *-own) return 1 ;; esac
    printf '%s' "$1" | grep -qxE '[0-9]+\.[0-9]+\.[0-9]+(-[A-Za-z0-9.]+)?' && [ "$(printf '%s\n' "$1" | wc -l)" -eq 1 ]
}

need_our_version() {
    is_version "$1" || die "$1 is no version that we publish; nothing was changed"
}

# Before an update to $1: an older version is refused, but for one step back.
refuse_older() {
    local current
    # the script of the version before asked already
    ! host_pending "$1" || return 0
    need_our_version "$1"
    current=$(version_now)
    [ "$1" = "$current" ] || newer "$1" "$current" ||
        { [ -n "${BACK:-}" ] && [ "$1" = "$(env_get KOMA_PREVIOUS)" ]; } ||
        die "$1 is older than $current, and an older version is refused (./koma back goes one
      version back); nothing was changed"
}

# ---------- the checksum file of our GitHub ----------

is_sum() {
    [ ${#1} -eq 64 ] || return 1
    case $1 in *[!0-9a-f]*) return 1 ;; esac
}

# Fetches the checksum file of version $1 into $2 and sets LIST_CLOUD, LIST_RUNNER,
# LIST_HELPER (digests) and LIST_FILES (of host-files). If not, PROBLEM says why.
read_list() {
    local version=$1 file=$2 code status=0 one="" two="" three="" four="" five="" more="" size
    # -q: no settings file of curl; a redirect is not followed and is not a 200
    code=$(curl -q -sS --proto '=https' --max-redirs 0 --connect-timeout 10 --max-time 30 --max-filesize 4096 \
        -o "$file" -w '%{http_code}' "$CHECKSUMS/$version.txt" 2>/dev/null) || status=$?
    size=0
    [ ! -f "$file" ] || size=$(wc -c <"$file" | tr -d ' ')
    if [ "$status" -eq 63 ] || [ "$size" -gt 4096 ]; then
        PROBLEM="the checksum file of $version is too large: refused, nothing was changed"
        return 1
    fi
    if [ "$status" -ne 0 ] || [ "$code" != 200 ]; then
        PROBLEM="cannot fetch the checksum file of $version from our GitHub (no network, or it is not published); nothing was changed"
        return 1
    fi
    PROBLEM="the checksum file of $version is not as it should be: refused, nothing was changed"
    {
        IFS= read -r one && IFS= read -r two && IFS= read -r three && IFS= read -r four && IFS= read -r five
    } <"$file" || return 1
    LIST_CLOUD=${two#koma-cloud sha256:} LIST_RUNNER=${three#koma-code-executor sha256:}
    LIST_HELPER=${four#koma-helper sha256:} LIST_FILES=${five#host-files }
    [ "$two" = "koma-cloud sha256:$LIST_CLOUD" ] && [ "$three" = "koma-code-executor sha256:$LIST_RUNNER" ] &&
        [ "$four" = "koma-helper sha256:$LIST_HELPER" ] && [ "$five" = "host-files $LIST_FILES" ] &&
        is_sum "$LIST_CLOUD" && is_sum "$LIST_RUNNER" && is_sum "$LIST_HELPER" && is_sum "$LIST_FILES" || return 1
    # these five lines and not a byte more
    more=$(printf '%s\n' "$one" "$two" "$three" "$four" "$five" | wc -c | tr -d ' ')
    [ "$size" = "$more" ] || return 1
    if [ "$one" != "version $version" ]; then
        case $one in
            "version "*) PROBLEM="the checksum file of $version names another version: refused, nothing was changed" ;;
        esac
        return 1
    fi
    PROBLEM=
}

sum_of() { sha256sum "$1" | cut -d' ' -f1; }

# ---------- the set of files ----------

# Every file of the set is the one host-files names, and there is no other. $1: the folder.
check_hashes() {
    local set=$1 sum file listed=" "
    [ -z "$(find "$set" -type l)" ] || die "the release holds a link: refused, nothing was changed"
    [ -f "$set/host-files" ] || die "the release has no list of its files: refused, nothing was changed"
    while read -r sum file; do
        case $sum in version | security | notes) continue ;; esac
        case $file in
            *..* | *[!A-Za-z0-9._@/-]*) die "the release names a strange file: refused, nothing was changed" ;;
            koma | docker.yml | firewall.sh | seccomp-runner.json | standalone/* | bin/*/koma-helper) ;;
            *) die "the release names a file that is not one of ours ($file): refused, nothing was changed" ;;
        esac
        listed="$listed$file "
        # the other processor's program is not in this image
        case $file in
            bin/"$(arch)"/koma-helper) ;;
            bin/*) [ -e "$set/$file" ] || continue ;;
        esac
        [ -f "$set/$file" ] && [ "$(sum_of "$set/$file")" = "$sum" ] ||
            die "$file of the release is missing or differs from host-files: refused, nothing was changed"
    done <"$set/host-files"
    for file in koma docker.yml firewall.sh seccomp-runner.json standalone/host.sh "bin/$(arch)/koma-helper"; do
        case $listed in
            *" $file "*) ;;
            *) die "the release is not for this server ($file is not in it): refused, nothing was changed" ;;
        esac
    done
    while IFS= read -r file; do
        [ "$file" != host-files ] || continue
        case $listed in
            *" $file "*) ;;
            *) die "the release holds a file that host-files does not name ($file): refused, nothing was changed" ;;
        esac
    done < <(cd "$set" && find . -type f | sed 's|^\./||')
}

# A file of the image, stopped before it is taken: $1: the container, $2: its path there,
# $3: where it goes.
take() { docker cp "$1:/$2" "$3" >/dev/null 2>&1; }

# Only what host-files names is taken out of the image: the list first, checked, then each
# file it names, and the program of this processor. $1: the container, $2: the folder,
# $3: the version, $4: what host-files must hash to, or empty (a folder's SHA256SUMS
# checked the whole image).
take_set() {
    local id=$1 new=$2 version=$3 want=$4 sum file from
    take "$id" host-files "$new/host-files" && [ ! -L "$new/host-files" ] || {
        PROBLEM="the release of $version has no list of its files: refused, nothing was changed"
        return 1
    }
    [ -z "$want" ] || [ "$(sum_of "$new/host-files")" = "$want" ] || {
        PROBLEM="host-files of $version is not the one our GitHub names: refused, nothing was changed"
        return 1
    }
    [ "$(sed -n 's/^version //p' "$new/host-files")" = "$version" ] || {
        PROBLEM="what came as $version is another version: refused, nothing was changed"
        return 1
    }
    PROBLEM="a file of the release of $version is missing: refused, nothing was changed"
    while read -r sum file; do
        case $sum in version | security | notes) continue ;; esac
        case $file in
            bin/"$(arch)"/koma-helper) from=koma-helper ;;
            bin/*) continue ;;
            *..* | /* | *[!A-Za-z0-9._@/-]*) return 1 ;;
            *) from=$file ;;
        esac
        mkdir -p "$new/$(dirname "$file")"
        take "$id" "$from" "$new/$file" || return 1
    done <"$new/host-files"
    PROBLEM=
}

# ---------- the images of a version ----------

# The images of version $1 that this server needs.
own_names() {
    echo koma-cloud
    if has runner; then echo koma-code-executor; fi
    echo koma-helper
}

# A file of ./images is what SHA256SUMS of the folder says it is.
check_listed() {
    local sum
    sum=$(awk -v a="$1" -v b="./$1" '$2 == a || $2 == b { print $1 }' SHA256SUMS 2>/dev/null) || sum=
    [ -n "$sum" ] ||
        die "$1 is not in SHA256SUMS of this folder: refused, nothing was changed"
    [ "$(sum_of "$1")" = "$sum" ] ||
        die "$1 does not match SHA256SUMS of this folder: refused, nothing was changed"
}

# From ./images, when the folder brings them: all of them, each as SHA256SUMS says, and only
# then loaded. $1: the version.
load_folder() {
    local version=$1 name packed
    for name in $(own_names); do
        packed="images/$name-$version-$(arch).tar.gz"
        [ -f "$packed" ] ||
            die "./images holds only a part of $version ($packed is missing); nothing was changed"
        check_listed "$packed"
    done
    for name in $(own_names); do
        packed="images/$name-$version-$(arch).tar.gz"
        say "loading $packed"
        docker load -q -i "$packed" >/dev/null && docker image inspect "$OURS/$name:$version" >/dev/null 2>&1 ||
            die "$packed does not hold $OURS/$name:$version; nothing was changed"
    done
}

# By the digest the checksum file names, so that nothing else can come. $1: the name,
# $2: the digest.
pull_checked() {
    local image="$OURS/$1@sha256:$2"
    docker image inspect "$image" >/dev/null 2>&1 && return 0
    docker pull -q "$image" >/dev/null 2>&1 && docker image inspect "$image" >/dev/null 2>&1 ||
        die "cannot fetch $1 as our GitHub names it (no network, or the registry has another image); nothing was changed"
}

digest_of() {
    case $1 in
        koma-cloud) echo "$LIST_CLOUD" ;;
        koma-code-executor) echo "$LIST_RUNNER" ;;
        *) echo "$LIST_HELPER" ;;
    esac
}

# The images of version $1 and the checked copy of its files, in $LIBEXEC/releases. A
# version that is kept already was checked when it came, and needs no network.
own_fetch() {
    local version=$1 kept new name image id want="" folder="" here=1
    need_our_version "$version"
    kept="$LIBEXEC/releases/$version"
    for name in $(own_names); do
        [ ! -f "images/$name-$version-$(arch).tar.gz" ] || folder=1
        [ "$name" = koma-helper ] || docker image inspect "$OURS/$name:$version" >/dev/null 2>&1 || here=
    done
    # the version that is installed starts without its copy: the images are all it needs
    if [ -n "$STARTING" ] && [ -n "$here" ] && [ ! -f .host ] && [ "$version" = "$(version_now)" ] &&
        ! (check_hashes "$kept") >/dev/null 2>&1; then
        say "note: the kept copy of $version is missing or damaged; its images are here, so it starts.
      To fetch the copy again: sudo ./koma setup --standalone"
        return 0
    fi
    if [ -d "$kept" ]; then
        if (check_hashes "$kept") 2>/dev/null; then
            [ -z "$here" ] || return 0
        else
            # after a power cut, say: it is fetched again
            say "the kept copy of $version is damaged: fetching it again"
        fi
    fi
    mkdir -p "$LIBEXEC/releases"
    chmod 755 "$LIBEXEC" "$LIBEXEC/releases"
    new="$LIBEXEC/releases/.new"
    rm -rf "${new:?}"
    mkdir -m 700 "$new"
    if [ -n "$folder" ]; then
        load_folder "$version"
        image="$OURS/koma-helper:$version"
    else
        read_list "$version" "$new/list" || die "$PROBLEM"
        rm -f "$new/list"
        for name in $(own_names); do
            pull_checked "$name" "$(digest_of "$name")"
        done
        image="$OURS/koma-helper@sha256:$LIST_HELPER" want=$LIST_FILES
    fi
    id=$(docker create --pull never --network none "$image" /never-started) || die "cannot read $image"
    take_set "$id" "$new" "$version" "$want" || { docker rm "$id" >/dev/null; die "$PROBLEM"; }
    docker rm "$id" >/dev/null
    chown -R -h root:root "$new"
    chmod -R go-w,a+rX "$new"
    check_hashes "$new"
    # docker.yml asks for them by the version: these are the ones that were checked
    if [ -z "$folder" ]; then
        for name in $(own_names); do
            docker tag "$OURS/$name@sha256:$(digest_of "$name")" "$OURS/$name:$version"
        done
    fi
    sync
    rm -rf "${kept:?}"
    mv "$new" "$kept"
}

# ---------- which version is the newest ----------

# The version that the helper's image tagged "latest" says, if our GitHub names that image
# and its host-files. Nothing of it is run. Leaves host-files and the checksum file, list, in
# the folder $1 and sets NEWEST. If not, PROBLEM says why.
own_newest() {
    local work=$1 image id version
    NEWEST=
    image="$(helper_repository):latest"
    PROBLEM="cannot fetch $image (no network?), so the newest version is not known; nothing was changed"
    docker pull -q "$image" >/dev/null 2>&1 || return 1
    id=$(docker create --pull never --network none "$image" /never-started) || return 1
    PROBLEM="$image holds no release of ours; nothing was changed"
    take "$id" host-files "$work/host-files" || { docker rm "$id" >/dev/null; return 1; }
    docker rm "$id" >/dev/null
    [ ! -L "$work/host-files" ] || return 1
    version=$(sed -n 's/^version //p' "$work/host-files")
    is_version "$version" || return 1
    read_list "$version" "$work/list" || return 1
    [ "$(sum_of "$work/host-files")" = "$LIST_FILES" ] &&
        docker image inspect "$(helper_repository)@sha256:$LIST_HELPER" >/dev/null 2>&1 || {
        PROBLEM="the newest release of the registry is not the one our GitHub names: refused, nothing was changed"
        return 1
    }
    PROBLEM=
    NEWEST=$version
}

# $1: what the person can do instead.
own_find_newest() {
    local work good=""
    work=$(mktemp -d)
    ! own_newest "$work" || good=1
    rm -rf "${work:?}"
    [ -n "$good" ] || die "$PROBLEM. $1"
}

# The files of a kept copy into the Koma folder. Each is replaced whole.
place_files() {
    local set="$LIBEXEC/releases/$1" file
    check_hashes "$set"
    # in this kind of install your own settings are not in docker.yml: what is, is kept aside
    if [ -f docker.yml ] && [ -f "$set/docker.yml" ] && ! cmp -s docker.yml "$set/docker.yml"; then
        cp docker.yml docker.yml.old
    fi
    for file in docker.yml firewall.sh seccomp-runner.json koma; do
        cp "$set/$file" "$file.new"
        chmod 644 "$file.new"
        [ "$file" != koma ] && [ "$file" != firewall.sh ] || chmod 755 "$file.new"
        mv -f "$file.new" "$file"
    done
    rm -rf standalone.new standalone.old
    cp -R "$set/standalone" standalone.new
    chmod -R go-w,a+rX standalone.new
    [ ! -d standalone ] || mv standalone standalone.old
    mv standalone.new standalone
    rm -rf standalone.old
}

# ---------- an update ----------

# .host: "target previous", while the files of another version are in the folder and Koma
# does not run it yet. $1: the version asked for.
host_pending() {
    local target previous
    [ -f .host ] && read -r target previous <.host && [ "$target" = "$1" ]
}

# Before an update to $1: the checked files of that version are put in place, and the script
# of that version goes on. $2...: what to start it with.
host_update() {
    local version=$1 current
    shift
    current=$(version_now)
    if host_pending "$version"; then
        HOST_TARGET=$version
        return 0
    fi
    [ "$version" != "$current" ] || return 0
    page_step fetching
    fetch_images "$version"
    put .host "$version $current"
    HOST_TARGET=$version
    place_files "$version"
    # the lock stays with this process: the same number goes on
    exec bash "$PWD/koma" update "$version" "$@"
}

# The update did not happen: the files of the version that runs come back.
host_undo() {
    local target previous
    [ -f .host ] && read -r target previous <.host || return 0
    [ ! -f "$STATE" ] || return 0
    [ "$(env_get KOMA_VERSION)" != "$target" ] || return 0
    place_files "$previous"
    rm -f .host
}

# The new version runs: its helper, last.
host_finish() {
    local target previous
    [ -f .host ] && read -r target previous <.host || return 0
    [ "$(env_get KOMA_VERSION)" = "$target" ] || return 0
    install_helper "$target"
    if helper_there; then start_helper; fi
    rm -f .host
    prune_releases
    prune_images
}

# Every version takes most of a gigabyte. Only our own images of a version go, never the one that
# runs or the one before it; Docker itself keeps an image that a container uses.
prune_images() {
    local name tag now previous digests
    now=$(version_now) previous=$(env_get KOMA_PREVIOUS)
    for name in "$(repository)" "$(runner_repository)" "$(helper_repository)"; do
        docker image ls --format '{{.Tag}}' "$name" 2>/dev/null | while read -r tag; do
            case $tag in
                "$now" | "$previous") ;;
                [0-9]*.[0-9]*.[0-9]*)
                    # pulled by digest, it goes by that name too
                    digests=$(docker image inspect -f '{{range .RepoDigests}}{{println .}}{{end}}' "$name:$tag" 2>/dev/null) || digests=
                    # shellcheck disable=SC2086
                    docker image rm "$name:$tag" $digests >/dev/null 2>&1 || true
                    ;;
            esac
        done
    done
    return 0
}

# Which version is the newest, for the update page: host-files of the newest release, checked
# against our GitHub. The helper checks it once more and keeps what it says. Nothing is
# installed.
newest_check() {
    local work good=""
    [ -f standalone.yml ] && helper_there || die "there is no server helper here"
    work=$(mktemp -d)
    ! own_newest "$work" || ! "$HELPER" newest "$work/host-files" "$work/list" || good=1
    rm -rf "${work:?}"
    [ -n "$good" ] || die "${PROBLEM:-the server helper does not take the newest release}"
}

# What an interrupted update left.
host_sync() {
    local target previous
    [ -f .host ] && read -r target previous <.host || return 0
    [ "$target" != "${HOST_TARGET:-}" ] || return 0
    if [ "$(env_get KOMA_VERSION)" = "$target" ]; then
        say "finishing the update of the server helper"
        host_finish
    else
        say "putting the files of $previous back"
        host_undo
    fi
}

# The running version and the one before stay.
prune_releases() {
    local folder version
    for folder in "$LIBEXEC"/releases/*; do
        [ -d "$folder" ] || continue
        version=${folder##*/}
        case $version in
            "$(version_now)" | "$(env_get KOMA_PREVIOUS)") ;;
            *) rm -rf "${folder:?}" ;;
        esac
    done
}

# ---------- the helper on this machine ----------

# The program, always: its boot part notices a copied server, with or without the rest.
install_program() {
    local set="$LIBEXEC/releases/$1"
    check_hashes "$set"
    mkdir -p "$LIBEXEC"
    chmod 755 "$LIBEXEC"
    cp "$set/bin/$(arch)/koma-helper" "$HELPER.new"
    chmod 755 "$HELPER.new"
    mv -f "$HELPER.new" "$HELPER"
    cp "$set/standalone/units/koma-boot.service" "$UNITS/"
    mkdir -p /etc/tmpfiles.d
    cp "$set/standalone/tmpfiles.conf" /etc/tmpfiles.d/koma.conf
    chmod 644 "$UNITS/koma-boot.service" /etc/tmpfiles.d/koma.conf
}

# $1: the version. $2: "first" installs all of it even where it was removed.
install_helper() {
    local set="$LIBEXEC/releases/$1" unit
    if [ "${2:-}" != first ] && ! helper_there; then
        install_program "$1"
        systemctl daemon-reload
        return 0
    fi
    install_program "$1"
    if ! id koma-helper >/dev/null 2>&1; then
        # a useradd that was cut off may have left the group
        local group=--user-group
        ! getent group koma-helper >/dev/null 2>&1 || group=--gid=koma-helper
        useradd --system "$group" --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin koma-helper
    fi
    for unit in "$set"/standalone/units/*; do
        cp "$unit" "$UNITS/"
        chmod 644 "$UNITS/${unit##*/}"
    done
    cp "$set/standalone/pam" /etc/pam.d/koma
    chmod 644 /etc/pam.d/koma
    cp "$set/standalone/helper-tmpfiles.conf" /etc/tmpfiles.d/koma-helper.conf
    chmod 644 /etc/tmpfiles.d/koma-helper.conf
    systemd-tmpfiles --create /etc/tmpfiles.d/koma.conf /etc/tmpfiles.d/koma-helper.conf
    systemctl daemon-reload
}

# Starts it, or starts it again with a new program. Open terminals end.
start_helper() {
    # shellcheck disable=SC2086
    systemctl enable -q koma-boot.service koma-rules.service $HELPER_UNITS
    systemctl stop 'koma-helper-term@*.service' >/dev/null 2>&1 || true
    systemctl restart koma-helper-term.socket koma-helper-root.service koma-helper.service
    systemctl start koma-newest.timer
}

remove_helper() {
    local unit file
    [ -f standalone.yml ] || die "there is no server helper here"
    helper_there || die "the server helper is not installed"
    not_in_koma_terminal
    confirm "This takes the server helper away: the server password, one-time codes, the terminal,
the firewall page and the address page stop working, so nobody can sign in that way until it is
added again. Koma goes on."
    lock
    repair
    # the rules of the firewall page first: without the helper nobody could change them
    "$HELPER" boot remove >/dev/null || die "the helper could not take its firewall rules away"
    # what the early unit would load at the next start
    rm -f "${VAR:?}/firewall.nft"
    # shellcheck disable=SC2086
    systemctl disable -q --now $HELPER_UNITS >/dev/null 2>&1 || true
    systemctl stop 'koma-helper-term@*.service' >/dev/null 2>&1 || true
    for unit in $HELPER_UNITS koma-helper-term@.service koma-newest.service koma-first.service; do
        rm -f "${UNITS:?}/${unit:?}"
    done
    rm -f /etc/pam.d/koma /etc/tmpfiles.d/koma-helper.conf
    userdel koma-helper >/dev/null 2>&1 || true
    # the address stays: the script needs it
    for file in sessions upload limits.json firewall.json try.json update.json newest.json lookups.json seen passwords; do
        rm -rf "${VAR:?}/${file:?}"
    done
    systemctl daemon-reload
    say "Removed. The small parts that notice a copied server and keep Koma's own parts behind"
    say "the firewall after a restart stay. To add the helper again:"
    say "  ./koma setup --standalone"
}
