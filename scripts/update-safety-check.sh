#!/usr/bin/env bash
# update-safety-check.sh: do today's Arch + felineOS updates still work?
#
# Arch is a rolling release: sometimes a library is published before the
# programs rebuilt for it, or two packages start to conflict. This installs
# exactly what felineOS users get (Arch + the published [felineos] repo) in a
# fresh Arch container and checks that it still works, so felineos-update can
# warn people BEFORE they update into the problem. Run by
# .github/workflows/update-safety.yml every few hours; runs the same in any
# fresh archlinux:latest container (as root; it refuses to run outside one):
#   docker run --rm -v "$PWD:/repo:ro" -w /tmp archlinux:latest /repo/scripts/update-safety-check.sh
#
# It tests a fresh install of today's packages only, not the upgrade itself: a
# problem that only shows when an older system is updated isn't found here.
#
# Usage: update-safety-check.sh [ATTEMPT] [OUT]
#   ATTEMPT  1 (default) or 2: which mirror is tried first. A red result only
#            counts when a second attempt on another mirror finds it too.
#   OUT      where to write status.json (default: ./status.json)
#
# Exit status (status.json is only written for green and red):
#    0  green: everything installed and started
#   20  red: a real problem with today's updates, or with the published
#       felineOS repo itself (status.json says which)
#   75  infra: couldn't test (mirror, network, keyring or container trouble).
#       That says nothing about the updates; the workflow publishes "unknown".
set -uo pipefail
export LC_ALL=C.UTF-8   # ${s:0:200} counts characters, not bytes

ATTEMPT=${1:-1}
OUT=${2:-$PWD/status.json}
REPO=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
TESTUSER=felineos-ci

# Time limits, in seconds. Everything that can hang has one, and none starts
# without enough of the total left: a hang must end here, as infra, before the
# workflow's timeout-minutes (75) kills the job.
TOTAL=3600
PACMAN_LIMIT=1500   # one pacman run (a full install takes about 5 minutes)
KEY_LIMIT=300       # one pacman-key run
LIBS_LIMIT=300      # felineos-check-libs
START_LIMIT=60      # one program of the smoke tests

# Everything temporary lives in WORK. Made by setup() once it knows this is a
# container: nothing at the top level may write or delete anything.
WORK=''
SWAY_PID=''   # the desktop of smoke_shells, while it runs
NO_DESKTOP=0  # 1: smoke_shells had none, so our windows weren't fully checked

# What users install: the installer's own list (see read_packages), so the two
# can't drift apart. Its kernels' post-transaction hook builds the boot images
# (mkinitcpio); see run_pacman for why a failure there is only noted.
INSTALLER=$REPO/archiso/airootfs/usr/local/bin/felineos-install
PACKAGES=()
# Versions recorded in status.json (what was tested).
REPORTED=(felineos-desktop felineos-gaming felineos-keyring hyprland quickshell waybar fuzzel mesa steam glibc pacman linux-zen linux-lts)

# Arch's own CDNs and a big third-party mirror. Each attempt starts with a
# different one; pacman falls back to the next on a download error.
# shellcheck disable=SC2016  # $repo and $arch are pacman's, not ours
MIRRORS=(
    'https://geo.mirror.pkgbuild.com/$repo/os/$arch'
    'https://mirror.rackspace.com/archlinux/$repo/os/$arch'
    'https://fastly.mirror.pkgbuild.com/$repo/os/$arch'
)

# Where pacman keeps its databases and downloaded packages.
SYNC_DIR=/var/lib/pacman/sync
CACHE_DIR=/var/cache/pacman/pkg

log() { printf '\n==> %s\n' "$*"; }

# Reasons go to people's terminals and the bar: one line, no escape sequences
# or other control characters (also the 8-bit ones), valid UTF-8, at most 200
# characters.
clean() {
    local s
    s=$(printf '%s' "$1" | sed 's/\x1b\[[0-9;?]*[ -/]*[@-~]//g' | tr '\n\t' '  ' \
        | tr -d '\000-\037\177' | iconv -c -f UTF-8 -t UTF-8 2>/dev/null)
    s=$(sed 's/[[:cntrl:]]//g; s/  */ /g; s/^ //; s/ $//' <<<"$s")
    printf '%s' "${s:0:200}"
}

# Something maintainers should know that doesn't make the result red.
note() {
    if [[ ${GITHUB_ACTIONS:-} == true ]]; then
        printf '::warning::%s\n' "$(clean "$*")"
    else
        printf 'note: %s\n' "$*"
    fi
}

json_str() {
    local s=$1
    s=${s//\\/\\\\}
    s=${s//\"/\\\"}
    printf '"%s"' "$s"
}

# run_url is only for local runs and logs: the workflow's publish job replaces
# it with the URL of its own run.
write_status() {
    local state=$1 reason=$2 run_url="" tested="" name ver
    if [[ -n ${GITHUB_RUN_ID:-} && -n ${GITHUB_REPOSITORY:-} ]]; then
        run_url=${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/actions/runs/$GITHUB_RUN_ID
    fi
    # Installed version, else the repo's (when the install itself failed).
    for name in "${REPORTED[@]}"; do
        ver=$(pacman -Q "$name" 2>/dev/null | awk '{print $2}')
        [[ -n $ver ]] || ver=$(pacman -Sddp --print-format '%v' "$name" 2>/dev/null | tail -n 1)
        [[ $ver =~ ^[A-Za-z0-9.:+_~-]{1,64}$ ]] || continue
        tested+="${tested:+,}$(json_str "$name"):$(json_str "$ver")"
    done
    printf '{"schema":1,"state":%s,"checked_at":%s,"reason":%s,"run_url":%s,"tested":{%s}}\n' \
        "$(json_str "$state")" "$(json_str "$(date -u +%Y-%m-%dT%H:%M:%SZ)")" \
        "$(json_str "$reason")" "$(json_str "$(clean "$run_url")")" "$tested" >"$OUT.tmp" \
        && mv "$OUT.tmp" "$OUT"
}

green() {
    write_status green "" || infra "can't write $OUT"
    log "GREEN: today's updates install and start"
    cat "$OUT"
    exit 0
}

# disk_full: hardly any space or files left on a disk we write to.
disk_full() {
    local avail files free
    while read -r avail files free; do
        [[ $avail =~ ^[0-9]+$ ]] && (( avail < 100 )) && return 0
        # (btrfs has no fixed number of files: 0)
        [[ $files =~ ^[1-9][0-9]*$ && $free =~ ^[0-9]+$ ]] && (( free < 1000 )) && return 0
    done < <(df -BM --output=avail,itotal,iavail / "$WORK" "$CACHE_DIR" 2>/dev/null | tail -n +2 | sed 's/M / /')
    return 1
}

red() {
    local reason
    reason=$(clean "$1")
    # A full disk makes pacman and programs fail in any way (e.g. "could not
    # extract ... (Write failed)"): nothing found then says anything.
    disk_full && infra "this machine's disk is full (found: $reason)"
    write_status red "$reason" || infra "can't write $OUT"
    log "RED: $reason"
    cat "$OUT"
    exit 20
}

infra() {
    log "INFRA (couldn't test, publishes \"unknown\"): $*"
    exit 75
}

# need SECONDS: infra unless that much of the total time is left. Not in
# $(...): infra has to end the whole script.
need() { (( SECONDS + $1 <= TOTAL )) || infra "out of time (over $(( TOTAL / 60 )) minutes in total)"; }

# limit SECONDS CMD...: exit 124 or 137 (killed) when CMD takes longer.
limit() { local t=$1; shift; timeout -k 10 "$t" "$@"; }

# stopped RC: the command was killed by a limit, or from outside (out of memory).
stopped() { (( $1 == 124 || $1 == 137 )); }

# crashed RC: ended by a signal (128 + its number). Not simply > 128: qs exits
# 255 when it can't load a file.
crashed() { (( $1 > 128 && $1 <= 128 + 64 )); }

# keys ARGS...: pacman-key, which must work.
keys() {
    local rc=0
    need "$KEY_LIMIT"
    limit "$KEY_LIMIT" pacman-key "$@" >/dev/null || rc=$?
    (( rc == 0 )) || infra "pacman-key $* failed (exit $rc)"
}

# ---- pacman, with retries ----
#
# Every grep on a log uses -a: one NUL or invalid UTF-8 byte (a scriptlet's
# output, a mirror's error page) would otherwise make grep call the log
# "binary" and print nothing, turning a mirror hiccup into a false red.
#
# pacman's error: lines are judged one by one, on the message alone (the
# patterns follow libalpm's message texts, so a package named e.g. gnutls,
# gnome-keyring or libconnect can't make a real error look like mirror
# trouble). In this order:
#   1. pacman's summary lines ("failed to commit transaction (...)"): they
#      repeat a line above; only judged when nothing else was printed.
#   2. it names felineOS (a felineos-* package or database, a path under
#      felineos/, or the felineOS server): red, it's our repo; only trouble
#      reaching that server is infra (GitHub having a bad hour or limiting
#      this runner, 403/429, isn't a broken repo; a 404 is: a file missing
#      from the release).
#      A damaged file or bad signature is only red when it's still there on the
#      last try, and not when that server answers with a web page instead of
#      the file (see felineos_page). Red without a felineOS name in the line: a
#      missing key that signed one of our packages (pacman only prints its ID).
#   3. download, mirror, signature/keyring, lock or disk trouble: infra.
#   4. anything else: red, whatever other lines say (a mirror error pacman
#      recovered from mustn't hide a real one).
# None of this is judged when a downloaded file turns out to be a web page (see
# drop_bad_files): every error can follow from that, also "target not found".

# Filled in by setup(): the felineOS server host names, as an ERE alternation.
FELINEOS_HOSTS_RE=''
# ... and the servers themselves, as in felineos-mirrorlist.
FELINEOS_SERVERS=()

DOWNLOAD_RE="^(failed retrieving file '[^']*' from [^ ]+ : |too many errors from )"
# The server answered: the file isn't there (or not what the database says).
OURS_FILE_RE='returned error: (404|410)$|expected download size exceeded'
# What a damaged file, or a web page with status 200 instead of it, ends up as.
OURS_BAD_RE='signature|corrupted|is not valid|expected download size exceeded|GPGME error'
KEY_RE='^key "([0-9A-Fa-f]{16,40})" could not be (looked up remotely|imported)$'
SUMMARY_RE='^(failed to (commit|prepare|init) transaction|failed to synchronize all databases|failed to update [^ ]+)( \(.*\))?$|^failed to retrieve some files$'
SUMMARY_INFRA_RE='failed to retrieve some files|download library error|unable to lock database|not enough free disk space|invalid or corrupted (package|database)'
INFRA_RE="^(failed retrieving file '[^']*' from [^ ]+ : |too many errors from |GPGME error: |keyring is not writable$|key \".*\" could not be (looked up remotely|imported)$|required key missing from keyring$|[^ ]+: (signature from \".*\" is (marginal trust|unknown trust|invalid|expired)|signature from \".*\" should never be trusted|key \".*\" is (unknown|disabled)|missing required signature|signature format error|unsupported signature format)$|database '[^']*' is not valid \(invalid or corrupted database|database file for '[^']*' does not exist|could not open file|could not lock database|unable to lock database|not enough free disk space|Partition .* (too full|is mounted read only)|could not determine .*mount point|:: File .* is corrupted \()"

is_ours() {
    local re='(^|[^A-Za-z0-9_+.-])felineos([^A-Za-z0-9_+]|$)'
    [[ -n $FELINEOS_HOSTS_RE ]] && re+="|(^|[^A-Za-z0-9.-])($FELINEOS_HOSTS_RE)([^A-Za-z0-9.-]|$)"
    [[ $1 =~ $re ]]
}

# The file names of the packages in the published [felineos] database.
felineos_files() {
    bsdtar -xOf "$SYNC_DIR/felineos.db" '*/desc' 2>/dev/null \
        | awk '/^%FILENAME%$/ { getline; print }' | grep -aE '^[A-Za-z0-9][A-Za-z0-9@._+:-]*$'
}

# felineos_key KEYID: did this key sign a package of [felineos]? The signatures
# are in the database or, without them there, next to the downloaded packages.
felineos_key() {
    local id=${1^^} f sig
    id=${id: -16}
    install -d -m 700 "$WORK/gnupg"
    {
        while IFS= read -r f; do
            [[ -f $CACHE_DIR/$f.sig ]] || continue
            gpg --homedir "$WORK/gnupg" --batch --list-packets "$CACHE_DIR/$f.sig"
        done < <(felineos_files)
        while IFS= read -r sig; do
            base64 -d <<<"$sig" | gpg --homedir "$WORK/gnupg" --batch --list-packets
        done < <(bsdtar -xOf "$SYNC_DIR/felineos.db" '*/desc' | awk '/^%PGPSIG%$/ { getline; print }')
    } 2>/dev/null | tr -d '\000' | grep -ac "^:signature packet:.* keyid $id\$" >"$WORK/sigs"
    [[ $(<"$WORK/sigs") != 0 ]]
}

# is_page FILE: is it a web page (HTML or XML)? pacman's databases, packages and
# signatures never start with a "<".
is_page() {
    local text=""
    IFS= read -r -N 512 text 2>/dev/null <"$1"
    [[ ${text#$'\uFEFF'} =~ ^[[:space:]]*\<[!?A-Za-z] ]]
}

# drop_bad_files [cache]: delete the databases (with "cache" also the
# downloaded packages) that aren't what they should be, because a mirror, proxy
# or login page answered with something else, so that the next try downloads them
# again: pacman keeps a bad database for as long as it's newer than the mirror's.
# 0 if there were any; BAD_FILE is the first.
# Our own database only counts when it's a web page: damaged in another way, it
# can be our mistake, and the signature check says so.
drop_bad_files() {
    local file
    local -a files=("$SYNC_DIR"/*)
    [[ ${1:-} == cache ]] && files+=("$CACHE_DIR"/*)
    BAD_FILE=""
    for file in "${files[@]}"; do
        [[ -f $file ]] || continue
        if ! is_page "$file"; then
            [[ $file == "$SYNC_DIR"/*.db && $file != */felineos.db ]] || continue
            bsdtar -tf "$file" >/dev/null 2>&1 && continue
        fi
        BAD_FILE=${BAD_FILE:-${file##*/}}
        rm -f "$file" "${file%.sig}" "${file%.sig}.sig"
    done
    [[ -n $BAD_FILE ]]
}

# felineos_named MESSAGE: the file names of our packages in pacman's MESSAGE.
felineos_named() {
    local msg=$1 f name
    while IFS= read -r f; do
        name=${f%-*-*-*}
        [[ " ${msg//[^A-Za-z0-9@._+-]/ } " == *" $name "* || $msg == *"$f"* ]] && printf '%s\n' "$f"
    done < <(felineos_files)
}

# felineos_page MESSAGE: does the felineOS server send a web page (a login or
# error page) for its database or the packages in pacman's MESSAGE? It has no
# such files, so that's trouble on the way to it. (pacman deletes most bad
# downloads itself, so there's no file left to look at.)
felineos_page() {
    local msg=$1 name server
    local -a names=(felineos.db felineos.db.sig)
    while IFS= read -r name; do names+=("$name" "$name.sig"); done < <(felineos_named "$msg")
    for server in "${FELINEOS_SERVERS[@]}"; do
        server=${server//\$repo/felineos}; server=${server//\$arch/x86_64}
        for name in "${names[@]}"; do
            # (curl fails when head has enough: a server may ignore -r)
            curl -sfL --max-time 20 -r 0-511 -- "$server/$name" 2>/dev/null | head -c 512 >"$WORK/page"
            is_page "$WORK/page" && return 0
        done
    done
    return 1
}

# The first error printed while a felineos-* package's install script or one
# of felineOS's own pacman hooks ran: red even when pacman exits 0 (a failed
# scriptlet or hook doesn't fail the transaction). Needs --noprogressbar, so
# pacman prints "installing NAME..." before each package's scriptlet output.
felineos_errors() {
    local plog=$1 hooks=$WORK/felineos-hooks f
    local -a pkgs
    mapfile -t pkgs < <(pacman -Qq 2>/dev/null | grep -a '^felineos-')
    : >"$hooks"
    if (( ${#pkgs[@]} )); then
        # pacman shows a hook by its Description, or its name without one.
        while IFS= read -r f; do
            [[ -f $f ]] || continue
            basename "$f" .hook
            basename "$f"
            sed -n 's/^[[:space:]]*Description[[:space:]]*=[[:space:]]*//p' "$f"
        done < <(pacman -Qlq "${pkgs[@]}" 2>/dev/null | grep -aE '^/(usr/share/libalpm|etc/pacman\.d)/hooks/[^/]+\.hook$') >"$hooks"
    fi
    awk -v hooksfile="$hooks" '
        BEGIN { while ((getline h < hooksfile) > 0) if (h != "") ours[h] = 1 }
        /^(installing|upgrading|reinstalling|downgrading|removing) [^ ]+\.\.\.$/ {
            name = $2; sub(/\.\.\.$/, "", name)
            ctx = (name ~ /^felineos(-|$)/) ? "felineOS package " name " (install script)" : ""
            next
        }
        /^:: / { inhooks = ($0 ~ /^:: Running (pre|post)-transaction hooks\.\.\.$/); ctx = ""; next }
        inhooks && /^\( *[0-9]+\/[0-9]+\) / {
            d = $0; sub(/^\( *[0-9]+\/[0-9]+\) /, "", d)
            ctx = (d in ours) ? "felineOS pacman hook \"" d "\"" : ""
            next
        }
        # Not an error: our own stdbuf (see run_pacman) in a 32-bit program.
        /^ERROR: ld\.so: object \x27[^\x27]*\/libstdbuf\.so\x27 from LD_PRELOAD cannot be preloaded .*: ignored\.$/ { next }
        ctx != "" && /^(error: |==> ERROR: |ERROR: )/ {
            line = $0; sub(/^(error: |==> ERROR: |ERROR: )/, "", line)
            print ctx ": " line
            exit
        }
    ' "$plog"
}

# The first line that says what's really wrong. Order matters: download
# warnings from a mirror that pacman then skipped can come before them.
red_reason() {
    local log=$1 line
    if grep -aq 'could not satisfy dependencies\|unable to satisfy dependency\|breaks dependency' "$log"; then
        line=$(grep -a -m 1 'unable to satisfy dependency\|breaks dependency' "$log")
        echo "pacman: could not satisfy dependencies: ${line#:: }"
    elif grep -aq 'conflicting files' "$log"; then
        line=$(grep -a -m 1 'exists in filesystem' "$log")
        echo "pacman: conflicting files: $line"
    elif grep -aq 'are in conflict\|unresolvable package conflicts' "$log"; then
        line=$(grep -a -m 1 'are in conflict' "$log")
        line=${line#:: }
        echo "pacman: ${line%%. Remove *}"
    elif grep -aq 'target not found' "$log"; then
        grep -a -m 1 'target not found' "$log" | sed 's/^error: /pacman: /'
    fi
}

# run_pacman ARGS...: 0 on success; red on a package or felineOS repo
# problem; infra after three failed tries with download or keyring trouble.
run_pacman() {
    local try rc left reason line msg ours unknown summary infra_line plog=$WORK/pacman.log
    local -a refresh=()
    for try in 1 2 3; do
        (( try == 1 )) || sleep $(( (try - 1) * 30 ))
        log "pacman $*${refresh[*]:+ ${refresh[*]}} (try $try)"
        # Line-buffered, so scriptlet output and pacman's errors (stderr) stay
        # in order with the "installing NAME..." lines.
        need 60
        left=$(( TOTAL - SECONDS ))
        limit $(( left < PACMAN_LIMIT ? left : PACMAN_LIMIT )) \
            stdbuf -oL -eL pacman --noprogressbar "$@" "${refresh[@]}" 2>&1 | tee "$plog"; rc=${PIPESTATUS[0]}
        # First what isn't about any package, but can make pacman or an install
        # script print any error: it was stopped, or this machine's disk is full.
        (( rc == 124 )) && infra "pacman $* took too long"
        crashed "$rc" && infra "pacman $* was killed (exit $rc)"
        grep -aq 'No space left on device' "$plog" && infra "pacman $*: no space left on this machine"
        reason=$(felineos_errors "$plog")
        [[ -z $reason ]] || red "$reason"
        # Also after a success: pacman only complains about a bad database once
        # it needs a package from it. (The packages were checked, then.)
        if drop_bad_files "$( (( rc == 0 )) || echo cache)"; then
            infra_line="a mirror sent something else instead of $BAD_FILE (a web page?)"
            note "$infra_line"
            # The deleted databases have to come back, from another mirror first.
            refresh=(-y)
            sed -i '1{h;d};${G}' /etc/pacman.d/mirrorlist
            continue
        fi
        if (( rc == 0 )); then
            # Other packages' scriptlets and hooks: not red. The container
            # isn't a PC (no boot, no hardware): e.g. a kernel's boot image
            # (mkinitcpio) built here reads the CI host's /sys, so its errors
            # say nothing about users' updates. Shown so a maintainer sees it.
            line=$(grep -a -m 1 '^error: ' "$plog")
            [[ -z $line ]] || note "pacman $1 worked but printed (not counted): ${line#error: }"
            return 0
        fi
        reason=$(red_reason "$plog")
        [[ -z $reason ]] || red "$reason"
        ours="" unknown="" summary="" infra_line=""
        while IFS= read -r line; do
            msg=${line#error: }
            if [[ $msg =~ $SUMMARY_RE ]]; then
                summary=${summary:-$msg}
            elif is_ours "$msg"; then
                if [[ $msg =~ $DOWNLOAD_RE && ! $msg =~ $OURS_FILE_RE ]]; then
                    infra_line=${infra_line:-$msg}
                else
                    ours=${ours:-$msg}
                fi
            elif [[ $msg =~ $KEY_RE ]] && felineos_key "${BASH_REMATCH[1]}"; then
                ours="a package is signed by a key that felineos-keyring doesn't have (${msg%% could not be *})"
            elif [[ $msg =~ $INFRA_RE ]]; then
                infra_line=${infra_line:-$msg}
            else
                unknown=${unknown:-$msg}
            fi
        done < <(grep -a -e '^error: ' -e '^:: File .* is corrupted (' "$plog" \
                 | tr -d '\000' | iconv -c -f UTF-8 -t UTF-8 2>/dev/null)
        if [[ $ours =~ $OURS_BAD_RE ]]; then
            if felineos_page "$ours"; then
                infra_line="the felineOS server sent a web page instead of its files ($ours)"
                ours="" unknown=""
            elif (( try < 3 )); then
                # Perhaps only this download went wrong: get the files again.
                note "damaged download? Trying again: $ours"
                while IFS= read -r line; do
                    rm -f "$CACHE_DIR/$line" "$CACHE_DIR/$line.sig"
                done < <(felineos_named "$ours")
                rm -f "$SYNC_DIR/felineos.db" "$SYNC_DIR/felineos.db.sig"
                refresh=(-y)
                continue
            fi
        fi
        [[ -z $ours ]] || red "felineOS repo: $ours"
        # A failure we don't know: count it (the second attempt confirms it).
        [[ -z $unknown ]] || red "pacman: $unknown"
        if [[ -z $infra_line ]]; then
            [[ -n $summary ]] || red "pacman: failed (exit $rc)"
            [[ $summary =~ $SUMMARY_INFRA_RE ]] || red "pacman: $summary"
            infra_line=$summary
        fi
        # CheckSpace can't work here: better without it than no test at all.
        if grep -aq '^error: could not determine .*mount point' "$plog"; then
            note "pacman's CheckSpace doesn't work in this container: turned off"
            sed -i '/^CheckSpace$/d' /etc/pacman.conf
        fi
    done
    infra "pacman $*: $infra_line"
}

# ---- set up the container like a felineOS PC ----

# The files Docker and Podman put in every container (also the ones of GitHub's
# `container:` jobs).
in_container() { [[ -e /.dockerenv || -e /run/.containerenv ]]; }

# PACKAGES from the installer's TARGET_PACKAGES=( ... ), read as text: names,
# with comments.
read_packages() {
    local list name
    list=$(awk '/^TARGET_PACKAGES=\($/ { on = 1; next } on && /^\)$/ { done = 1; exit }
                on { sub(/(^|[[:space:]])#.*/, ""); print } END { exit !done }' "$INSTALLER") \
        || infra "can't read TARGET_PACKAGES in $INSTALLER"
    read -r -d '' -a PACKAGES <<<"$list"
    for name in "${PACKAGES[@]}"; do
        [[ $name =~ ^[a-z0-9][a-z0-9@._+-]*$ ]] || infra "TARGET_PACKAGES in felineos-install: '$name' isn't a package name"
    done
    for name in felineos-keyring felineos-desktop felineos-gaming linux-zen; do
        [[ " ${PACKAGES[*]} " == *" $name "* ]] || infra "TARGET_PACKAGES in felineos-install: no $name in it"
    done
}

setup() {
    # First of all: the rest deletes an older status.json and replaces
    # pacman.conf and pacman's keyring.
    in_container || infra "not in a container: this would overwrite this PC's pacman setup (see the top of this script)"
    [[ $EUID -eq 0 ]] || infra "run as root, in a fresh Arch container"
    command -v pacman >/dev/null && [[ -f /etc/pacman.conf ]] || infra "no pacman here: not an Arch container"
    [[ $ATTEMPT =~ ^[12]$ ]] || infra "ATTEMPT must be 1 or 2, got '$ATTEMPT'"

    # WORK is removed on every way out (also when the runner stops us). Readable
    # by the test user: its runtime and config dirs are in here too.
    WORK=$(mktemp -d /tmp/update-safety.XXXXXX) || infra "mktemp failed"
    trap 'stop_desktop; rm -rf "$WORK"' EXIT
    trap 'exit 75' INT TERM HUP
    chmod 755 "$WORK"
    rm -f "$OUT"   # never leave an older result behind

    read_packages

    local servers host
    servers=$(sed -n 's/^[[:space:]]*Server[[:space:]]*=[[:space:]]*//p' "$REPO/packages/felineos-keyring/felineos-mirrorlist")
    [[ -n $servers ]] || infra "no Server in packages/felineos-keyring/felineos-mirrorlist"
    grep -aqv '^https://' <<<"$servers" && infra "felineos-mirrorlist has a non-HTTPS server"
    while IFS= read -r host; do
        host=${host#https://}; host=${host%%/*}; host=${host%%:*}
        [[ $host =~ ^[A-Za-z0-9.-]+$ ]] || infra "felineos-mirrorlist: can't read the host of a server"
        FELINEOS_HOSTS_RE+="${FELINEOS_HOSTS_RE:+|}${host//./\\.}"
    done <<<"$servers"
    mapfile -t FELINEOS_SERVERS <<<"$servers"

    log "pacman.conf: [multilib] and [felineos], mirrors for attempt $ATTEMPT"
    # Keep the image's [options] (sandbox settings etc.) but not its NoExtract
    # lines: the image leaves out docs and locales, felineOS PCs don't.
    # CheckSpace (off in the image) makes pacman say so before it fills the
    # disk; it needs / in the list of mounts.
    local repo server space=0
    awk '$2 == "/" { found = 1 } END { exit !found }' /etc/mtab 2>/dev/null && space=1
    {
        awk -v space="$space" '
            /^\[/ { opts = ($0 == "[options]") }
            opts && !/^[[:space:]]*(NoExtract|#?[[:space:]]*CheckSpace)/
            space && $0 == "[options]" { print "CheckSpace" }' /etc/pacman.conf
        for repo in core extra multilib; do
            printf '\n[%s]\nInclude = /etc/pacman.d/mirrorlist\n' "$repo"
        done
        # Inline, not felineos-keyring's /etc/pacman.d/felineos-mirrorlist: that
        # file would then conflict with the package installing it.
        printf '\n[felineos]\nSigLevel = Required\n'
        while IFS= read -r server; do printf 'Server = %s\n' "$server"; done <<<"$servers"
    } >"$WORK/pacman.conf" || infra "can't write pacman.conf"
    grep -aq '^\[options\]' "$WORK/pacman.conf" || infra "no [options] in the image's pacman.conf"
    cp "$WORK/pacman.conf" /etc/pacman.conf || infra "can't install pacman.conf"

    local i n=${#MIRRORS[@]}
    for (( i = 0; i < n; i++ )); do
        printf 'Server = %s\n' "${MIRRORS[(i + ATTEMPT - 1) % n]}"
    done >/etc/pacman.d/mirrorlist || infra "can't write the mirrorlist"
    cat /etc/pacman.conf /etc/pacman.d/mirrorlist
    df -h / "$WORK"

    log "pacman keys: Arch + the felineOS keys in felineos-keyring's _trusted (to get felineos-keyring)"
    keys --init
    keys --populate archlinux
    local f fpr
    for f in "$REPO"/keyring/*.asc; do
        [[ -f $f ]] || infra "no keys in keyring/"
        keys --add "$f"
    done
    # Only the fingerprints the team verified (the PKGBUILD's list) are trusted,
    # not every key that happens to be in keyring/.
    CHECKOUT_FPRS=$(awk '/^_trusted=\(/ { on = 1; next } on && /\)/ { on = 0 } on { print $1 }' \
           "$REPO/packages/felineos-keyring/PKGBUILD" | grep -aE '^[0-9A-F]{40}$' | sort)
    [[ -n $CHECKOUT_FPRS ]] || infra "no fingerprints in felineos-keyring's _trusted"
    for fpr in $CHECKOUT_FPRS; do
        keys --lsign-key "$fpr"
    done

    # An old image may not know the newest Arch packager keys yet.
    run_pacman -Sy --noconfirm --needed archlinux-keyring
}

# Users' PCs trust the keys of the PUBLISHED felineos-keyring, not this
# checkout's _trusted: after installing it, start over with exactly its keys,
# so a package signed by a key users don't have (or one it revokes) is red
# here too, like on their PCs.
trust_published_keyring() {
    log "felineos-keyring from the repo; from now on only its keys are trusted"
    run_pacman -S --noconfirm --needed felineos-keyring
    local published out rc
    published=$(cut -d: -f1 /usr/share/pacman/keyrings/felineos-trusted 2>/dev/null | grep -aE '^[0-9A-F]{40}$' | sort)
    if [[ $published != "$CHECKOUT_FPRS" ]]; then
        note "the published felineos-keyring trusts other keys than packages/felineos-keyring/PKGBUILD's _trusted (published: ${published//$'\n'/ }): publish felineos-keyring?"
    fi
    limit 30 gpgconf --homedir /etc/pacman.d/gnupg --kill all >/dev/null 2>&1
    rm -rf /etc/pacman.d/gnupg || infra "can't reset pacman's keyring"
    keys --init
    keys --populate archlinux
    need "$KEY_LIMIT"
    out=$(limit "$KEY_LIMIT" pacman-key --populate felineos 2>&1); rc=$?
    stopped "$rc" && infra "pacman-key --populate felineos took too long or was killed"
    (( rc == 0 )) \
        || red "felineOS keyring: pacman-key --populate felineos failed: $(grep -av '^[[:space:]]*$' <<<"$out" | tail -n 1)"
}

# ---- the checks ----

install_packages() {
    run_pacman -Syu --noconfirm --needed "${PACKAGES[@]}"
    # Test tools, after the real install so they can't hide a problem in it.
    run_pacman -S --noconfirm --needed lua jq
}

check_libs() {
    log "felineos-check-libs /"
    local out rc first count optional
    local -a opts=()
    # The published one may be older than this checkout.
    [[ $(limit 30 felineos-check-libs --help 2>/dev/null) == *--verbose* ]] && opts=(--verbose)
    need "$LIBS_LIMIT"
    out=$(limit "$LIBS_LIMIT" felineos-check-libs "${opts[@]}" / 2>&1); rc=$?
    printf '%s\n' "$out"
    # Programs missing a library that isn't installed in any version. Only
    # noted: packages often have one for an optional feature (bluez-utils'
    # btpclient), and pacman's database can't tell those from a forgotten
    # dependency. The programs felineOS needs are started below.
    optional=$(sed -nE 's|^  /usr/bin/([^ ]+) .*needs ([^ ]+) \(not installed\)$|\1 (\2)|p' <<<"$out" | paste -sd, | sed 's/,/, /g')
    [[ -z $optional ]] || note "programs missing an optional library (not counted): $optional"
    (( rc == 0 )) && return
    stopped "$rc" && infra "felineos-check-libs took too long or was killed"
    # "  /usr/bin/fuzzel (fuzzel) needs libresvg.so.0.50, but only /usr/lib/libresvg.so.0.51 is installed"
    first=$(grep -a -m 1 ' needs .*, but only ' <<<"$out")
    # Exit 1 without such a line is Python's own exit status for a crash.
    [[ -n $first ]] || red "felineos-check-libs crashed (exit $rc): $(tail -n 1 <<<"$out")"
    count=$(grep -ac ' needs .*, but only ' <<<"$out")
    first=$(sed -E 's|^ *([^ ]*/)?([^ /]+)( \(([^)]+)\))? needs ([^,]+), but only ([^ ]*/)?([^ /]+) is installed.*|\2: missing \5 (only \7 installed)|' <<<"$first")
    (( count > 1 )) && first+=" (+$(( count - 1 )) more)"
    red "$first"
}

# as_user CMD...: run a program the way a desktop user would, not as root
# (Hyprland refuses root), with no display, a private HOME and runtime dir.
# Callers check `need_start` before and `killed` after it: a program that hangs
# (exit 124) is a real problem, but SIGKILL (137) only comes from this machine
# running out of memory, or from us when it ignores the time limit.
need_start() { need $(( START_LIMIT + 10 )); }
killed() { (( $2 != 137 )) || infra "$1: killed (out of memory?)"; }
as_user() {
    runuser -u "$TESTUSER" -- env -i PATH=/usr/bin HOME="/home/$TESTUSER" LANG=C.UTF-8 \
        XDG_RUNTIME_DIR="$XDG_DIR" XDG_CONFIG_HOME="${CONFIG_HOME:-/home/$TESTUSER/.config}" \
        timeout -k 10 "$START_LIMIT" "$@" </dev/null
}

# smoke NAME CMD...: CMD must exit 0. (Each CMD was checked against its
# upstream source: --version / --help / -h print and exit 0 without a display.)
smoke() {
    local name=$1 out rc line
    shift
    need_start
    out=$(as_user "$@" 2>&1); rc=$?
    if (( rc != 0 )); then
        printf '%s\n' "$out"
        killed "$name" "$rc"
        (( rc == 124 )) && red "$name: '$*' hung (no answer in $START_LIMIT s)"
        line=$(grep -av '^[[:space:]]*$' <<<"$out" | tail -n 1)
        if [[ $line =~ error\ while\ loading\ shared\ libraries:\ ([^:]+): ]]; then
            red "$name: missing ${BASH_REMATCH[1]}"
        fi
        red "$name: '$*' failed (exit $rc)${line:+: $line}"
    fi
    echo "ok: $*"
}

# ---- Quickshell ----
#
# Whether a QML file loads is never read from quickshell's messages: their words
# change. A small loader of our own opens the file and says how it went, with
# quickshell's exit status and (should that stop working) a line in its output.
# Files that must work, loaded the same way, show that the loader itself works;
# without that, a silent file means nothing.
QML_LOADED=42
QML_ERROR=43

write_qml_tests() {
    mkdir -p "$WORK/qml" || infra "can't write the QML tests"
    # From a timer: Qt.exit() isn't connected yet while the loader itself loads.
    # The file has to run for 3 seconds, so a crash at the first frame counts.
    cat >"$WORK/qml/loader.qml" <<EOF || infra "can't write the QML tests"
import QtQuick
import Quickshell

ShellRoot {
    id: loader
    property var component
    property var object
    function fail() {
        console.log("felineos-qml-error: " + component.errorString().trim().replace(/\\s*\\n\\s*/g, " "))
        Qt.exit($QML_ERROR)
    }
    Timer {
        interval: 1
        running: true
        onTriggered: {
            loader.component = Qt.createComponent("file://" + Quickshell.env("FELINEOS_QML_FILE"))
            if (loader.component.status !== Component.Ready) return loader.fail()
            loader.object = loader.component.createObject(null)
            if (!loader.object) return loader.fail()
            loaded.start()
        }
    }
    Timer {
        id: loaded
        interval: 3000
        onTriggered: { console.log("felineos-qml-loaded"); Qt.exit($QML_LOADED) }
    }
}
EOF
    cat >"$WORK/qml/window.qml" <<'EOF' || infra "can't write the QML tests"
import QtQuick
import Quickshell

ShellRoot {
    FloatingWindow {
        implicitWidth: 200
        implicitHeight: 100
        Rectangle {
            anchors.fill: parent
            color: "#336633"
            Text { anchors.centerIn: parent; text: "felineOS" }
        }
    }
}
EOF
    cat >"$WORK/qml/panel.qml" <<'EOF' || infra "can't write the QML tests"
import QtQuick
import Quickshell

ShellRoot {
    PanelWindow { implicitHeight: 30 }
}
EOF
    chmod -R a+rX "$WORK/qml"
}

# Where load_qml shows windows: offscreen, or on the desktop of start_desktop.
OFFSCREEN=(QT_QPA_PLATFORM=offscreen)
QML_DISPLAY=("${OFFSCREEN[@]}")

# load_qml FILE: load it with quickshell (software rendering: no GPU here or
# needed), without its crash handler, which would restart a crashed qs and hide
# it. Sets QML_OUT, QML_RC, QML_REASON (why it didn't load, without places in
# the file) and QML_STATE:
#   loaded   it loaded and ran
#   error    Qt can't load it
#   failed   quickshell crashed or gave up
#   silent   no answer: it hangs, it quit, or the loader doesn't work anymore
load_qml() {
    need_start
    QML_OUT=$(as_user env "${QML_DISPLAY[@]}" QT_QUICK_BACKEND=software NO_COLOR=1 \
              QS_DISABLE_CRASH_HANDLER=1 FELINEOS_QML_FILE="$1" \
              timeout -k 10 30 qs -p "$WORK/qml/loader.qml" 2>&1); QML_RC=$?
    killed quickshell "$QML_RC"
    QML_REASON=$(sed -n 's/.*felineos-qml-error: //p' <<<"$QML_OUT" | head -n 1 \
                 | sed -E 's#file://[^ ]*:[0-9]+:[0-9]+: ##g')
    if (( QML_RC == QML_LOADED )); then QML_STATE=loaded
    elif (( QML_RC == QML_ERROR )); then QML_STATE=error
    elif (( QML_RC != 0 && QML_RC != 124 )); then QML_STATE=failed
    elif grep -aq 'felineos-qml-loaded' <<<"$QML_OUT"; then QML_STATE=loaded
    elif grep -aq 'felineos-qml-error: ' <<<"$QML_OUT"; then QML_STATE=error
    else QML_STATE=silent
    fi
}

# red_qml NAME: NAME didn't load. The words from quickshell's output are only
# for people to read.
red_qml() {
    local line
    printf '%s\n' "$QML_OUT"
    [[ $QML_STATE == error ]] && red "$1: quickshell can't load it${QML_REASON:+: $QML_REASON}"
    crashed "$QML_RC" && red "$1: quickshell crashed loading it (exit $QML_RC)"
    (( QML_RC == 124 )) && red "$1: hung (not loaded after 30 s)"
    (( QML_RC == 0 )) && red "$1: quickshell quit right after loading it"
    line=$(grep -a 'caused by' <<<"$QML_OUT" | tail -n 1)
    [[ -n $line ]] || line=$(grep -a -m 1 -e 'error while loading shared libraries' -e 'ERROR' <<<"$QML_OUT")
    [[ -n $line ]] || line=$(grep -av '^[[:space:]]*$' <<<"$QML_OUT" | tail -n 1)
    red "$1: quickshell can't load it (exit $QML_RC)${line:+: $line}"
}

# `qs --version` doesn't load Qt Quick: a quickshell built against another Qt
# only fails once it loads QML. So load a small Quickshell window.
smoke_quickshell_qml() {
    local line
    write_qml_tests
    load_qml "$WORK/qml/window.qml"
    if [[ $QML_STATE == silent ]]; then
        printf '%s\n' "$QML_OUT"
        infra "quickshell gives no answer for a Qt Quick test window (exit $QML_RC): it hangs, or write_qml_tests needs an update"
    fi
    [[ $QML_STATE == loaded ]] || red_qml "a Qt Quick test window"
    # qs's own warning when Arch updated Qt without rebuilding quickshell.
    # Not red: Arch often ships it like that for days and it usually
    # works; a real crash or load failure is caught right here.
    line=$(grep -a -m 1 'was built against Qt' <<<"$QML_OUT")
    [[ -z $line ]] || note "quickshell: $line"
    echo "ok: quickshell loads a Qt Quick window"
}

# start_desktop: a Wayland desktop without a screen or GPU, for windows that
# need one (Hyprland can't start without a GPU). sway is only a test tool, not
# something felineOS users have: trouble with it is never red. 0 if it runs and
# quickshell shows a window on it.
start_desktop() {
    local dir=$WORK/sway try socket=""
    for try in 1 2; do
        need 310
        limit 300 pacman --noprogressbar -S --noconfirm --needed sway && break
        (( try == 1 )) || return 1
        # A new list could bring newer libraries than what's being tested.
        ! drop_bad_files cache || return 1
    done
    # A copy: the installed file asks for a capability (cap_sys_nice) that
    # containers don't have, so it can't be started here.
    mkdir -p "$dir" && cp /usr/bin/sway "$dir/sway" && echo 'xwayland disable' >"$dir/config" || return 1
    chmod -R a+rX "$dir"
    START_LIMIT=$TOTAL as_user env WLR_BACKENDS=headless WLR_RENDERER=pixman WLR_LIBINPUT_NO_DEVICES=1 \
        "$dir/sway" -c "$dir/config" >"$dir/log" 2>&1 &
    SWAY_PID=$!
    for (( try = 0; try < 30; try++ )); do
        sleep 1
        desktop_runs || break
        socket=$(find "$XDG_DIR" -maxdepth 1 -type s -name 'wayland-*' -printf '%f\n' -quit)
        [[ -z $socket ]] || break
    done
    if [[ -n $socket ]]; then
        QML_DISPLAY=(QT_QPA_PLATFORM=wayland WAYLAND_DISPLAY="$socket")
        load_qml "$WORK/qml/window.qml"
        [[ $QML_STATE == loaded ]] && return 0
        printf '%s\n' "$QML_OUT"
    fi
    tail -n 20 "$dir/log"
    return 1
}
desktop_runs() { [[ -n $SWAY_PID ]] && kill -0 "$SWAY_PID" 2>/dev/null; }
stop_desktop() {
    QML_DISPLAY=("${OFFSCREEN[@]}")
    [[ -n $SWAY_PID ]] || return 0
    # By name: SWAY_PID is as_user's shell, and killing that would leave sway.
    pkill -KILL -u "$TESTUSER" -x sway && wait "$SWAY_PID" 2>/dev/null
    SWAY_PID=''
}

# felineOS's own Quickshell files. The island and the panel need a Wayland
# desktop for their PanelWindow: without one, Qt stops there and doesn't look at
# the rest of the file, so a wrong property name or type would go unseen.
# Run last: sway's packages mustn't hide a library another program is missing.
smoke_shells() {
    local -a files
    local name
    mapfile -t files < <(pacman -Qlq felineos-desktop 2>/dev/null | grep -aE '^/usr/share/felineos/[^/]+/shell\.qml$')
    for name in island panel welcome; do
        [[ " ${files[*]} " == *" /usr/share/felineos/$name/shell.qml "* ]] ||
            red "felineos-desktop: /usr/share/felineos/$name/shell.qml is missing"
    done
    log "felineOS's Quickshell files"
    if start_desktop; then
        shells_on_desktop "${files[@]}" && { stop_desktop; return; }
    fi
    stop_desktop
    NO_DESKTOP=1
    note "no test desktop (sway): the island and the panel are only checked up to their PanelWindow"
    shells_offscreen "${files[@]}"
}

# 1 if the desktop stopped working: then nothing it showed counts.
shells_on_desktop() {
    local file state rc out reason
    for file in "$WORK/qml/panel.qml" "$@"; do
        load_qml "$file"
        if [[ $QML_STATE == loaded ]]; then echo "ok: $file loads"; continue; fi
        # Is it the file? Then a plain window still works.
        state=$QML_STATE rc=$QML_RC out=$QML_OUT reason=$QML_REASON
        load_qml "$WORK/qml/window.qml"
        if [[ $QML_STATE != loaded ]] || ! desktop_runs; then
            printf '%s\n' "$out"
            return 1
        fi
        QML_STATE=$state QML_RC=$rc QML_OUT=$out QML_REASON=$reason
        [[ $file != "$WORK"/* ]] || file="a PanelWindow test"
        red_qml "$file"
    done
}

# Without a desktop, a good island or panel stops at its PanelWindow. What that
# looks like is learned from a PanelWindow of our own, not from fixed words.
shells_offscreen() {
    local file stop="" panel
    load_qml "$WORK/qml/panel.qml"
    panel=$QML_STATE
    [[ $panel == error ]] && stop=$QML_REASON
    for file in "$@"; do
        load_qml "$file"
        if [[ $QML_STATE == loaded ]]; then
            echo "ok: $file loads"
        elif [[ $panel == error && $QML_STATE == error && $QML_REASON == "$stop" ]]; then
            echo "ok: $file loads up to its PanelWindow"
        elif [[ $panel == silent || $panel == failed || ( $panel == error && -z $stop ) ]]; then
            note "$file not checked: quickshell doesn't say why a PanelWindow can't load here"
        else
            red_qml "$file"
        fi
    done
}

# Waybar can't be tested itself: it wants a Wayland desktop before it reads its
# files. So: its config must be JSON with comments (what waybar's parser takes;
# wrong option names aren't found), and its style sheets go through GTK 3's CSS
# parser, as waybar loads them, which needs no display.
check_waybar_config() {
    cat >"$WORK/jsonc.py" <<'EOF' || infra "can't write the waybar test"
import json, re, sys

text = open(sys.argv[1], encoding="utf-8").read()
# Strings stay as they are; comments, then commas before a closing bracket, go.
string = r'"(?:\\.|[^"\\])*"'
text = re.sub(string + r"|//[^\n]*|/\*.*?\*/", lambda m: m[0] if m[0][0] == '"' else " ", text, flags=re.S)
text = re.sub(string + r"|,(?=\s*[]}])", lambda m: m[0] if m[0][0] == '"' else "", text, flags=re.S)
try:
    bars = json.loads(text, strict=False)
except ValueError as e:
    sys.exit(f"not valid JSON: {e}")
if not all(isinstance(bar, dict) and bar for bar in (bars if isinstance(bars, list) else [bars])) or not bars:
    sys.exit("no bar in it")
EOF
    cat >"$WORK/css.py" <<'EOF' || infra "can't write the waybar test"
import sys

try:
    import gi
    gi.require_version("Gtk", "3.0")
    from gi.repository import GLib, Gtk
except Exception as e:
    print(f"GTK 3 doesn't load in Python: {e}")
    sys.exit(3)
try:
    Gtk.CssProvider().load_from_path(sys.argv[1])
except GLib.Error as e:
    sys.exit(e.message)
EOF
    chmod a+r "$WORK/jsonc.py" "$WORK/css.py"
    local file=/usr/share/felineos/config/waybar/config.jsonc out rc
    need_start
    out=$(as_user python3 -I "$WORK/jsonc.py" "$file" 2>&1); rc=$?
    killed "waybar config" "$rc"
    (( rc == 0 )) || red "waybar: $file: $(tail -n 1 <<<"$out")"
    echo "ok: $file"
    check_css /usr/share/felineos/config/waybar/style.css
}

check_css() {
    local out rc
    need_start
    out=$(as_user python3 -I "$WORK/css.py" "$1" 2>&1); rc=$?
    killed "waybar style" "$rc"
    # Exit 3: not about our file (python-gobject comes with blueman).
    if (( rc == 3 )); then note "$1 not checked: $(tail -n 1 <<<"$out")"; return; fi
    (( rc == 0 )) || red "waybar: $1: $(tail -n 1 <<<"$out")"
    echo "ok: $1"
}

# hyprland_verify FILE: Hyprland's own check of a config, into HYPR_OUT and
# HYPR_RC. It exits 0 for a good config and 1 for a bad one.
hyprland_verify() {
    need_start
    HYPR_OUT=$(as_user Hyprland --verify-config -c "$1" 2>&1); HYPR_RC=$?
    killed Hyprland "$HYPR_RC"
}

# hyprland_check_works: does the exit status of --verify-config still tell an
# empty config from a broken one? Should Hyprland change that, a config that
# "fails" says nothing. (A Hyprland that doesn't start at all is found before.)
hyprland_check_works() {
    : >"$WORK/good.lua" && echo 'this is not lua' >"$WORK/bad.lua" || infra "can't write the Hyprland test"
    chmod a+r "$WORK/good.lua" "$WORK/bad.lua"
    hyprland_verify "$WORK/good.lua"
    (( HYPR_RC == 0 )) || return 1
    hyprland_verify "$WORK/bad.lua"
    (( HYPR_RC != 0 ))
}

# verify_hyprland LABEL: check the default config (with the theme in
# $CONFIG_HOME, if any). The exit status decides. The words ("Config parsing
# result:", then "config ok" or the first error) are only for the reason.
verify_hyprland() {
    local label=$1 out rc result last
    hyprland_verify /etc/skel/.config/hypr/hyprland.lua
    out=$HYPR_OUT rc=$HYPR_RC
    result=$(sed -n '/Config parsing result/,${/Config parsing result/d;/^[[:space:]]*$/d;p}' <<<"$out" | head -n 1)
    if (( rc == 0 )) && [[ $result == 'config ok' ]]; then
        echo "ok: Hyprland --verify-config ($label)"
        return
    fi
    printf '%s\n' "$out"
    (( rc == 124 )) && red "Hyprland --verify-config ($label) hung (no answer in $START_LIMIT s)"
    crashed "$rc" && red "Hyprland --verify-config ($label) crashed (exit $rc)"
    hyprland_check_works || infra "Hyprland --verify-config no longer tells good from bad: update verify_hyprland"
    if (( rc == 0 )); then
        note "Hyprland --verify-config no longer prints 'config ok': update verify_hyprland"
        echo "ok: Hyprland --verify-config ($label)"
        return
    fi
    [[ -z $result ]] || red "Hyprland config ($label): $result"
    last=$(grep -av '^[[:space:]]*$' <<<"$out" | tail -n 1)
    red "Hyprland --verify-config ($label) failed (exit $rc)${last:+: $last}"
}

smoke_tests() {
    log "programs start (headless)"
    id "$TESTUSER" >/dev/null 2>&1 || useradd -m "$TESTUSER" || infra "useradd failed"
    if ! XDG_DIR=$(mktemp -d "$WORK/xdg.XXXXXX") || ! chown "$TESTUSER:" "$XDG_DIR"; then
        infra "can't make a runtime dir"
    fi
    smoke Hyprland Hyprland --version
    smoke quickshell qs --version
    smoke_quickshell_qml
    smoke waybar waybar --version
    check_waybar_config
    smoke fuzzel fuzzel --version
    smoke mako mako --help
    smoke kitty kitty --version
    smoke hyprlock hyprlock --version
    smoke hypridle hypridle --version
    smoke swaybg swaybg --version
    smoke grim grim -h
    smoke slurp slurp -h
    # Steam's launcher is a shell script that installs the rest on first start.
    [[ -x /usr/bin/steam ]] || red "steam: /usr/bin/steam is missing"
    if [[ $(head -n 1 /usr/bin/steam) == '#!'*sh* ]]; then
        bash -n /usr/bin/steam || red "steam: /usr/bin/steam has a syntax error"
    fi

    log "Hyprland config"
    local out
    out=$(luac -p /usr/share/felineos/config/hypr/hyprland.lua /usr/share/felineos/config/hypr/colors.lua \
                  /etc/skel/.config/hypr/hyprland.lua 2>&1) || red "Hyprland config: $(head -n 1 <<<"$out")"
    CONFIG_HOME="" verify_hyprland default

    log "themes"
    local palette name dir rc
    for palette in /usr/share/felineos/themes/*.palette; do
        [[ -f $palette ]] || red "felineos-desktop: no themes in /usr/share/felineos/themes"
        name=$(basename "$palette" .palette)
        if ! CONFIG_HOME=$(mktemp -d "$WORK/theme.XXXXXX") || ! chown "$TESTUSER:" "$CONFIG_HOME"; then
            infra "can't make a config dir"
        fi
        dir=$CONFIG_HOME/felineos/theme
        need_start
        out=$(as_user felineos-theme render "$palette" "$dir" 2>&1); rc=$?
        killed "felineos-theme render $name" "$rc"
        (( rc == 0 )) || red "felineos-theme render $name failed (exit $rc): $(tail -n 1 <<<"$out")"
        luac -p "$dir/hypr/colors.lua" || red "theme $name: hypr/colors.lua isn't valid Lua"
        jq -e . "$dir/island/colors.json" >/dev/null || red "theme $name: island/colors.json isn't valid JSON"
        check_css "$dir/waybar/style.css"
        if grep -arl '{{' "$dir"; then red "theme $name: unfilled {{placeholders}}"; fi
        verify_hyprland "theme $name"
        echo "ok: theme $name"
    done
    CONFIG_HOME=""

    smoke_shells
}

main() {
    setup
    trust_published_keyring
    install_packages
    check_libs
    smoke_tests
    # Everything else was fine, but a mistake in the island or the panel could
    # have gone unseen: that isn't an OK.
    (( ! NO_DESKTOP )) || infra "no test desktop (sway): felineOS's own windows weren't fully checked"
    green
}

# Only when run, not when sourced (to test the functions on their own).
if [[ ${BASH_SOURCE[0]} == "$0" ]]; then main; fi
