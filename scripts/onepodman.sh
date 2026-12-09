#!/bin/bash
# BEGIN shared image_mirror.sh (keep in sync with scripts/image_mirror.sh)
#!/bin/sh
# Shared POSIX helpers for node-first image downloads.
# Existing callers pass their CDN and upstream URLs after the node candidate.

: "${DUFS_MIRROR_BASE:=${ONECLICKVIRT_IMAGE_MIRROR_URL:-https://www.spiritlhl.com}}"

image_mirror_system() {
    _mirror_name=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr '-' '_')
    for _mirror_os in rockylinux almalinux openwrt openeuler opensuse archlinux debian ubuntu alpine centos oracle fedora gentoo kali void freebsd devuan windows macos; do
        case "$_mirror_name" in
            *"$_mirror_os"*) printf '%s\n' "$_mirror_os"; return 0 ;;
        esac
    done
    printf '%s\n' misc
}

image_mirror_arch() {
    _mirror_name=$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')
    case "$_mirror_name" in
        *arm64*|*aarch64*) printf '%s\n' arm64 ;;
        *armv7*|*armhf*|*arm_*) printf '%s\n' arm ;;
        *) printf '%s\n' amd64 ;;
    esac
}

image_mirror_path_for_release() {
    _mirror_repo=$1
    _mirror_tag=$2
    _mirror_asset=$3
    case "$_mirror_repo" in
        template) printf 'pve/kvm/macos/amd64/%s\n' "$_mirror_asset"; return 0 ;;
        pve_kvm_images|kvm_images) _mirror_root=pve/kvm ;;
        pve_lxc_images|lxc_amd64_images|lxc_arm_images) _mirror_root=pve/lxc ;;
        incus_images|lxd_images)
            _mirror_kind=lxc
            case "$(printf '%s %s' "$_mirror_tag" "$_mirror_asset" | tr '[:upper:]' '[:lower:]')" in *kvm*) _mirror_kind=kvm ;; esac
            _mirror_root=${_mirror_repo%_images}/$_mirror_kind
            ;;
        docker|containerd|podman) _mirror_root=runtime/$_mirror_repo ;;
        *) return 1 ;;
    esac
    printf '%s/%s/%s/%s\n' "$_mirror_root" "$(image_mirror_system "$_mirror_asset")" "$(image_mirror_arch "$_mirror_asset")" "$_mirror_asset"
}

image_mirror_url() {
    [ "${ONECLICKVIRT_IMAGE_MIRROR_DISABLE:-false}" != true ] || return 0
    printf '%s/%s\n' "${DUFS_MIRROR_BASE%/}" "${1#/}"
}

# Print node URL, then every supplied CDN/upstream URL in the original order.
image_mirror_candidates_for_release() {
    _mirror_path=$(image_mirror_path_for_release "$1" "$2" "$3") || return 1
    image_mirror_url "$_mirror_path"
    shift 3
    for _mirror_url in "$@"; do
        [ -n "$_mirror_url" ] && printf '%s\n' "$_mirror_url"
    done
}

# Infer a release candidate list from an original URL.  CDN wrappers used by
# existing scripts often contain the GitHub URL after the CDN prefix; those
# wrappers are retained after the node candidate.
image_mirror_candidates_for_url() {
    _mirror_url=$1
    case "$_mirror_url" in
        *https://github.com/oneclickvirt/*/releases/download/*)
            _mirror_origin=${_mirror_url#*https://github.com/oneclickvirt/}
            _mirror_repo=${_mirror_origin%%/*}
            _mirror_release=${_mirror_origin#*/releases/download/}
            _mirror_tag=${_mirror_release%%/*}
            _mirror_asset=${_mirror_release#*/}
            if _mirror_path=$(image_mirror_path_for_release "$_mirror_repo" "$_mirror_tag" "$_mirror_asset"); then
                image_mirror_url "$_mirror_path"
            fi
            printf '%s\n' "$_mirror_url"
            _mirror_canonical="https://github.com/oneclickvirt/${_mirror_origin}"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *https://cnb.cool/oneclickvirt/template/-/git/raw/*/macos/*)
            _mirror_asset=${_mirror_url##*/}
            image_mirror_url "pve/kvm/macos/amd64/$_mirror_asset"
            printf '%s\n' "$_mirror_url"
            _mirror_canonical="https://cnb.cool/oneclickvirt/template/-/git/raw/${_mirror_url#*https://cnb.cool/oneclickvirt/template/-/git/raw/}"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *https://cnb.cool/oneclickvirt/template/-/lfs/*)
            _mirror_canonical="https://cnb.cool/oneclickvirt/template/-/lfs/${_mirror_url#*https://cnb.cool/oneclickvirt/template/-/lfs/}"
            image_mirror_url "__mirror/resolve?source=$_mirror_canonical"
            printf '%s\n' "$_mirror_url"
            [ "$_mirror_canonical" = "$_mirror_url" ] || printf '%s\n' "$_mirror_canonical"
            ;;
        *)
            printf '%s\n' "$_mirror_url"
            if [ -n "${cdn_success_url:-}" ]; then
                case "$_mirror_url" in
                    "$cdn_success_url"https://*) printf '%s\n' "${_mirror_url#"$cdn_success_url"}" ;;
                esac
            fi
            ;;
    esac
}

# Download with the node first.  The output is replaced only after a complete
# successful transfer; callers retain their historical fallback URLs.
image_mirror_download_release() (
    _mirror_output=$1
    _mirror_repo=$2
    _mirror_tag=$3
    _mirror_asset=$4
    shift 4
    image_mirror_download_candidates "$_mirror_output" <<EOF_CANDIDATES
$(image_mirror_candidates_for_release "$_mirror_repo" "$_mirror_tag" "$_mirror_asset" "$@")
EOF_CANDIDATES
)

image_mirror_download_url() (
    _mirror_output=$1
    _mirror_url=$2
    shift 2
    image_mirror_download_candidates "$_mirror_output" "$@" <<EOF_CANDIDATES
$(image_mirror_candidates_for_url "$_mirror_url")
EOF_CANDIDATES
)

# A subshell owns its temporary-file trap, leaving the caller's traps intact.
image_mirror_download_candidates() (
    _mirror_output=$1
    _mirror_attempts=${2:-4}
    _mirror_delay=1
    shift "$#"
    _mirror_seen='|'
    while IFS= read -r _mirror_candidate; do
        [ -n "$_mirror_candidate" ] || continue
        case "$_mirror_seen" in *"|$_mirror_candidate|"*) continue ;; esac
        _mirror_seen="$_mirror_seen$_mirror_candidate|"
        set -- "$@" "$_mirror_candidate"
    done

    _mirror_tmp=$(mktemp "${_mirror_output}.dufs.XXXXXX") || return 1
    trap 'rm -f -- "$_mirror_tmp"' 0
    trap 'exit 130' INT
    trap 'exit 143' TERM
    _mirror_unreachable=false
    while [ "$_mirror_attempts" -gt 0 ] && [ "$#" -gt 0 ]; do
        # Each candidate gets one attempt before any transient failures are retried.
        for _mirror_candidate do
            shift
            case "$_mirror_candidate" in
                "${DUFS_MIRROR_BASE%/}/"*)
                    [ "$_mirror_unreachable" = false ] || continue
                    _mirror_primary=true
                    _mirror_connect=${DUFS_MIRROR_CONNECT_TIMEOUT:-3}
                    _mirror_idle=${DUFS_MIRROR_IDLE_TIMEOUT:-10}
                    ;;
                *)
                    _mirror_primary=false
                    _mirror_connect=${DUFS_FALLBACK_CONNECT_TIMEOUT:-8}
                    _mirror_idle=${DUFS_FALLBACK_IDLE_TIMEOUT:-20}
                    ;;
            esac

            printf '[image-mirror] trying %s\n' "$_mirror_candidate" >&2
            if _mirror_http=$(curl -fL --retry 0 --connect-timeout "$_mirror_connect" \
                --speed-time "$_mirror_idle" --speed-limit 1024 \
                --max-time "${DUFS_DOWNLOAD_MAX_TIME:-86400}" -w '%{http_code}' \
                -o "$_mirror_tmp" -- "$_mirror_candidate"); then
                if [ -s "$_mirror_tmp" ] &&
                    ! LC_ALL=C head -c 512 "$_mirror_tmp" | LC_ALL=C grep -aEiq '<!doctype[[:space:]]+html|<html([[:space:]>]|$)'; then
                    mv -f -- "$_mirror_tmp" "$_mirror_output"
                    return $?
                fi
                printf '[image-mirror] empty or HTML response from %s\n' "$_mirror_candidate" >&2
            else
                _mirror_rc=$?
                if [ "$_mirror_primary" = true ]; then
                    case "$_mirror_rc" in
                        5|6|7|28|35|60) _mirror_unreachable=true ;;
                    esac
                else
                    case "$_mirror_rc:$_mirror_http" in
                        5:*|6:*|7:*|18:*|28:*|35:*|52:*|55:*|56:*|22:408|22:429|22:5??)
                            set -- "$@" "$_mirror_candidate"
                            ;;
                    esac
                fi
            fi
            rm -f -- "$_mirror_tmp"
        done
        _mirror_attempts=$((_mirror_attempts - 1))
        if [ "$_mirror_attempts" -gt 0 ] && [ "$#" -gt 0 ]; then
            sleep "$_mirror_delay"
            _mirror_delay=$((_mirror_delay * 2))
        fi
    done
    printf '[image-mirror] all candidates failed for %s\n' "$_mirror_output" >&2
    return 1
)
# END shared image_mirror.sh
# from
# https://github.com/oneclickvirt/podman
# 2026.08.30

# Usage:
# ./onepodman.sh <name> <cpu> <memory_mb> <password> <sshport> <startport> <endport> [independent_ipv6:y/n] [system] [disk_gb]
# Pass an empty password argument "" to auto-generate one while keeping later positional arguments.

_red()    { echo -e "\033[31m\033[01m$*\033[0m"; }
_green()  { echo -e "\033[32m\033[01m$*\033[0m"; }
_yellow() { echo -e "\033[33m\033[01m$*\033[0m"; }
_blue()   { echo -e "\033[36m\033[01m$*\033[0m"; }
PODMAN_STATE_DIR="${PODMAN_STATE_DIR:-/usr/local/bin}"
podman_state_file() {
    printf '%s/%s\n' "${PODMAN_STATE_DIR%/}" "$1"
}
is_truthy() {
    case "${1:-}" in
        [Tt][Rr][Uu][Ee]|1|[Yy][Ee][Ss]|[Yy]) return 0 ;;
        *) return 1 ;;
    esac
}
SUPPORTED_PODMAN_SYSTEMS="ubuntu/22.04, debian/12, alpine/latest, almalinux/9, rockylinux/9, openeuler/22.03"
normalize_podman_system() {
    local raw input compact
    raw="${1:-}"
    input=$(printf '%s' "$raw" | tr '[:upper:]' '[:lower:]' | tr -d '[:space:]')
    case "$input" in
        images:*|opsmaru:*|podman:*) input="${input#*:}" ;;
        ghcr.io/oneclickvirt/podman:*) input="${input#ghcr.io/oneclickvirt/podman:}" ;;
        localhost/spiritlhl/*) input="${input#localhost/spiritlhl/}" ;;
    esac
    compact="${input//\//}"
    compact="${compact//-/}"
    compact="${compact//_/}"
    compact="${compact//./}"
    compact="${compact//:/}"
    compact="${compact%amd64}"
    compact="${compact%arm64}"
    case "$compact" in
        ubuntu|ubuntu22|ubuntu2204) printf '%s\n' "ubuntu" ;;
        debian|debian12) printf '%s\n' "debian" ;;
        alpine|alpinelatest) printf '%s\n' "alpine" ;;
        alma|alma9|almalinux|almalinux9) printf '%s\n' "almalinux" ;;
        rocky|rocky9|rockylinux|rockylinux9) printf '%s\n' "rockylinux" ;;
        openeuler|openeuler22|openeuler2203) printf '%s\n' "openeuler" ;;
        *) return 1 ;;
    esac
}
generate_password() {
    local generated
    generated=$(LC_ALL=C tr -dc 'A-Za-z0-9' </dev/urandom 2>/dev/null | head -c 16 || true)
    if [[ -z "$generated" ]]; then
        generated=$(date +%s%N 2>/dev/null | md5sum 2>/dev/null | awk '{print substr($1,1,16)}' || true)
    fi
    [[ -n "$generated" ]] || generated="Podman$(date +%s)"
    printf '%s' "$generated"
}
export DEBIAN_FRONTEND=noninteractive

WITHOUT_CDN=false
if is_truthy "${WITHOUTCDN:-}"; then
    WITHOUT_CDN=true
fi

ROOTLESS_MODE=false
if [ "$(id -u)" != "0" ]; then
    if is_truthy "${PODMAN_ROOTLESS:-${PODMAN_ALLOW_ROOTLESS:-}}"; then
        ROOTLESS_MODE=true
        _yellow "PODMAN_ROOTLESS=true enabled, using rootless Podman mode"
    else
        _red "This script must be run as root, or set PODMAN_ROOTLESS=true for rootless Podman" 1>&2
        exit 1
    fi
fi

# ======== 参数 ========
name="${1:-test}"
cpu="${2:-1}"
memory="${3:-512}"
passwd="${4:-}"
if [[ -z "$passwd" ]]; then
    passwd="$(generate_password)"
fi
sshport="${5:-25000}"
startport="${6:-34975}"
endport="${7:-35000}"
independent_ipv6="${8:-N}"
system="${9:-debian}"
disk="${10:-0}"

used_host_ports=" "

validate_port() {
    local value="${1:-}"
    [[ "$value" =~ ^[0-9]+$ ]] && (( value >= 1 && value <= 65535 ))
}

build_publish_options() {
    local ssh_port="$1" start_port="$2" end_port="$3"
    local options="-p ${ssh_port}:22"
    if [[ "$start_port" == "$end_port" ]]; then
        options+=" -p ${start_port}:${end_port}"
    else
        options+=" -p ${start_port}-${end_port}:${start_port}-${end_port}"
    fi
    printf '%s\n' "$options"
}

mark_used_port_range() {
    local start="$1"
    local end="$2"
    local p
    [[ "$start" =~ ^[0-9]+$ && "$end" =~ ^[0-9]+$ ]] || return 0
    (( start >= 1 && end <= 65535 && start <= end )) || return 0
    for ((p = start; p <= end; p++)); do
        used_host_ports+="${p} "
    done
}

port_is_used() {
    [[ "$used_host_ports" == *" $1 "* ]]
}

mark_port_token() {
    local token="${1:-}"
    if [[ "$token" =~ ^([0-9]+)-([0-9]+)$ ]]; then
        mark_used_port_range "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    elif [[ "$token" =~ ^[0-9]+$ ]]; then
        mark_used_port_range "$token" "$token"
    fi
}

collect_used_host_ports() {
    local listen_port port_line mapping
    used_host_ports=" "
    if command -v ss >/dev/null 2>&1; then
        while IFS= read -r listen_port; do
            mark_port_token "$listen_port"
        done < <(ss -H -tuln 2>/dev/null | awk '{n=split($5,a,":"); p=a[n]; gsub(/[^0-9]/,"",p); if(p!="") print p}' || true)
    fi
    if command -v podman >/dev/null 2>&1; then
        while IFS= read -r port_line; do
            while IFS= read -r mapping; do
                [[ -n "$mapping" ]] && mark_port_token "${mapping%->}"
            done < <(printf '%s\n' "$port_line" | grep -oE '([0-9]{1,5})(-[0-9]{1,5})?->' || true)
        done < <(podman ps -a --format '{{.Ports}}' 2>/dev/null || true)
    fi
}

validate_inputs() {
    local requested_system normalized_system
    requested_system="$system"
    if ! normalized_system=$(normalize_podman_system "$requested_system"); then
        _red "Unsupported system: ${requested_system}"
        _red "Supported systems: ${SUPPORTED_PODMAN_SYSTEMS}"
        exit 1
    fi
    system="$normalized_system"
    if [[ "$requested_system" != "$system" ]]; then
        _yellow "Using normalized system '${system}' from input '${requested_system}'"
    fi
    if [[ ! "$name" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]]; then
        _red "Invalid container name: ${name}"
        exit 1
    fi
    if [[ ! "$cpu" =~ ^[0-9]+([.][0-9]+)?$ || "$cpu" == "0" || "$cpu" == "0.0" ]]; then
        _red "Invalid CPU value: ${cpu}"
        exit 1
    fi
    if [[ ! "$memory" =~ ^[1-9][0-9]*$ ]]; then
        _red "Invalid memory value: ${memory}"
        exit 1
    fi
    if [[ -z "$passwd" || "$passwd" =~ [[:space:]] ]]; then
        _red "Invalid password: password must be non-empty and must not contain whitespace"
        exit 1
    fi
    if ! validate_port "$sshport" || ! validate_port "$startport" || ! validate_port "$endport"; then
        _red "Invalid port value: ssh=${sshport}, range=${startport}-${endport}"
        exit 1
    fi
    if (( startport > endport )); then
        _red "Invalid port range: startport must be <= endport"
        exit 1
    fi
    if (( sshport >= startport && sshport <= endport )); then
        _red "Invalid port configuration: SSH host port ${sshport} overlaps public port range ${startport}-${endport}"
        exit 1
    fi
    if [[ "$ROOTLESS_MODE" == "true" ]] && (( sshport < 1024 || startport < 1024 || endport < 1024 )); then
        _yellow "Rootless Podman usually cannot bind host ports below 1024 without extra host sysctl configuration"
    fi
    if [[ ! "$disk" =~ ^[0-9]+$ ]]; then
        _red "Invalid disk value: ${disk}"
        exit 1
    fi
    if is_truthy "$independent_ipv6"; then
        independent_ipv6="y"
    else
        independent_ipv6="n"
    fi
}

validate_inputs

# ======== 系统检测 ========
REGEX=("debian" "ubuntu" "centos|red hat|kernel|oracle linux|alma|rocky" "'amazon linux'" "fedora" "arch" "alpine")
RELEASE=("Debian" "Ubuntu" "CentOS" "CentOS" "Fedora" "Arch" "Alpine")
CMD=(
    "$(grep -i pretty_name /etc/os-release 2>/dev/null | cut -d \" -f2)"
    "$(hostnamectl 2>/dev/null | grep -i system | cut -d : -f2)"
    "$(lsb_release -sd 2>/dev/null)"
    "$(grep -i description /etc/lsb-release 2>/dev/null | cut -d \" -f2)"
    "$(grep . /etc/redhat-release 2>/dev/null)"
    "$(grep . /etc/issue 2>/dev/null | cut -d \\ -f1 | sed '/^[ ]*$/d')"
    "$(grep . /etc/alpine-release 2>/dev/null)"
)
SYS="${CMD[0]}"
[[ -n $SYS ]] || SYS="${CMD[1]}"
[[ -n $SYS ]] || SYS="${CMD[2]}"
[[ -n $SYS ]] || SYS="${CMD[3]}"
[[ -n $SYS ]] || SYS="${CMD[4]}"
[[ -n $SYS ]] || SYS="${CMD[5]}"
[[ -n $SYS ]] || SYS="${CMD[6]}"
for ((int = 0; int < ${#REGEX[@]}; int++)); do
    if [[ $(echo "$SYS" | tr '[:upper:]' '[:lower:]') =~ ${REGEX[int]} ]]; then
        SYSTEM="${RELEASE[int]}"
        [[ -n $SYSTEM ]] && break
    fi
done

# ======== 架构 ========
ARCH_UNAME=$(uname -m)
case "$ARCH_UNAME" in
    x86_64)  ARCH_TYPE="amd64" ;;
    aarch64) ARCH_TYPE="arm64" ;;
    *)       ARCH_TYPE="amd64" ;;
esac
if [[ -f /usr/local/bin/podman_arch ]]; then
    ARCH_TYPE=$(cat /usr/local/bin/podman_arch)
fi

# ======== 存储驱动检测 ========
check_storage_driver() {
    podman_storage_driver="overlay"
    if [[ "$ROOTLESS_MODE" == "true" ]]; then
        btrfs_support="N"
        if [[ "$disk" != "0" ]]; then
            _yellow "Rootless mode does not support this script's btrfs disk limit path, ignoring disk parameter"
            disk="0"
        fi
        return 0
    fi
    if [[ -f /usr/local/bin/podman_storage_driver ]]; then
        podman_storage_driver=$(cat /usr/local/bin/podman_storage_driver)
    fi
    if [[ "$podman_storage_driver" == "btrfs" ]]; then
        btrfs_support="Y"
        _green "Detected btrfs storage driver, disk size limitation is supported"
        _green "检测到btrfs存储驱动，支持硬盘大小限制"
    else
        btrfs_support="N"
        if [[ "$disk" != "0" ]]; then
            _yellow "Current storage driver ($podman_storage_driver) does not support disk size limitation, ignoring disk parameter"
            _yellow "当前存储驱动($podman_storage_driver)不支持硬盘大小限制，忽略硬盘参数"
            disk="0"
        fi
    fi
}

check_storage_driver

# ======== 检查 Podman 与资源冲突 ========
if ! command -v podman >/dev/null 2>&1; then
    _red "podman not found. Please run podmaninstall.sh first."
    exit 1
fi

if ! is_truthy "${PODMAN_SKIP_RESOURCE_CHECK:-}"; then
    if podman container exists "$name" 2>/dev/null; then
        _red "Container ${name} already exists"
        exit 1
    fi

    should_check_host_ports=true
    if [[ -n "${PODMAN_POD_NAME:-}" ]] && is_truthy "${PODMAN_POD_JOIN_EXISTING:-}" && podman pod exists "$PODMAN_POD_NAME" 2>/dev/null; then
        should_check_host_ports=false
    fi
    if [[ "$should_check_host_ports" == "true" ]]; then
        collect_used_host_ports
        if port_is_used "$sshport"; then
            _red "SSH host port ${sshport} is already in use"
            exit 1
        fi
        for ((port = startport; port <= endport; port++)); do
            if port_is_used "$port"; then
                _red "Public host port ${port} is already in use"
                exit 1
            fi
        done
    fi
fi

# ======== CDN ========
cdn_urls=("https://cdn0.spiritlhl.top/" "http://cdn1.spiritlhl.net/" "http://cdn2.spiritlhl.net/" "http://cdn3.spiritlhl.net/" "http://cdn4.spiritlhl.net/")
cdn_success_url=""

emit_cdn_urls() {
    if command -v shuf >/dev/null 2>&1; then
        shuf -e "${cdn_urls[@]}"
    else
        printf '%s\n' "${cdn_urls[@]}"
    fi
}

check_cdn() {
    local o_url=$1
    local cdn_url
    while IFS= read -r cdn_url; do
        [[ -n "$cdn_url" ]] || continue
        if curl -4 -sL -k "${cdn_url}${o_url}" --max-time 6 | grep -q "success" >/dev/null 2>&1; then
            export cdn_success_url="$cdn_url"
            return
        fi
        sleep 0.5
    done < <(emit_cdn_urls)
    export cdn_success_url=""
}

check_cdn_file() {
    if [[ "$WITHOUT_CDN" == "true" ]]; then
        export cdn_success_url=""
        _yellow "WITHOUTCDN enabled, CDN acceleration disabled, using direct connection"
        return
    fi
    check_cdn "https://raw.githubusercontent.com/spiritLHLS/ecs/main/back/test"
    if [ -n "$cdn_success_url" ]; then
        _yellow "CDN available, using CDN: $cdn_success_url"
    else
        _yellow "No CDN available, using direct connection"
    fi
}

check_cdn_file

# ======== IPv6 条件检测（按网络模式决定是否需要 NDP responder）========
IPV6_ENABLED=false
IPV6_NETWORK_MODE="managed"
if [[ "$ROOTLESS_MODE" == "true" ]]; then
    if [[ "$independent_ipv6" == "y" ]]; then
        _yellow "Independent IPv6 network mode is not enabled for rootless Podman, falling back to rootless default network"
        independent_ipv6="n"
    fi
elif [[ -f "$(podman_state_file podman_ipv6_enabled)" ]] && \
     [[ "$(cat "$(podman_state_file podman_ipv6_enabled)")" == "true" ]]; then
    if podman network exists podman-ipv6 2>/dev/null; then
        if [[ -f "$(podman_state_file podman_check_ipv6)" ]] && \
           [[ -s "$(podman_state_file podman_check_ipv6)" ]]; then
            if [[ -f "$(podman_state_file podman_ipv6_network_mode)" ]]; then
                IPV6_NETWORK_MODE=$(tr -d '[:space:]' <"$(podman_state_file podman_ipv6_network_mode)" 2>/dev/null || true)
            fi
            case "$IPV6_NETWORK_MODE" in
                ""|managed)
                    IPV6_NETWORK_MODE="managed"
                    ;;
                nat)
                    ;;
                unmanaged)
                    if ! podman network exists podman-net 2>/dev/null; then
                        _yellow "Podman unmanaged IPv6 network is missing podman-net; falling back to IPv4"
                        IPV6_NETWORK_MODE=""
                    fi
                    ;;
                manual)
                    if ! podman network exists podman-net 2>/dev/null || \
                       [[ ! -x /usr/local/bin/podman-ipv6-attach.sh ]] || \
                       [[ ! -s "$(podman_state_file podman_ipv6_public_prefix)" ]]; then
                        _yellow "Podman manual IPv6 network is missing its IPv4 network or attach helper; falling back to IPv4"
                        IPV6_NETWORK_MODE=""
                    fi
                    ;;
                *)
                    _yellow "Unknown Podman IPv6 network mode; falling back to IPv4"
                    IPV6_NETWORK_MODE=""
                    ;;
            esac
            if [[ -n "$IPV6_NETWORK_MODE" ]]; then
                ndp_required="true"
                if [[ -s "$(podman_state_file podman_ipv6_ndp_required)" ]]; then
                    ndp_required=$(tr -d '[:space:]' <"$(podman_state_file podman_ipv6_ndp_required)" 2>/dev/null || true)
                fi
                if [[ "$IPV6_NETWORK_MODE" == "nat" || "$ndp_required" == "false" ]]; then
                    IPV6_ENABLED=true
                    if [[ "$ndp_required" == "false" && "$IPV6_NETWORK_MODE" != "nat" ]]; then
                        _green "Podman routed IPv6 uses a non-Ethernet uplink; NDP responder is not required"
                    fi
                else
                    ndp_status=$(podman inspect -f '{{.State.Status}}' ndpresponder 2>/dev/null || true)
                    ndp_ready_required=false
                    if [[ -s "$(podman_state_file podman_ipv6_ndp_ready_required)" ]]; then
                        ndp_ready_required=$(tr -d '[:space:]' <"$(podman_state_file podman_ipv6_ndp_ready_required)" 2>/dev/null || true)
                    fi
                    if [[ "$ndp_status" != "running" ]]; then
                        _yellow "Podman IPv6 requires a healthy NDP responder on its Ethernet uplink; falling back to IPv4"
                    elif [[ "$ndp_ready_required" == true && ! -s "$(podman_state_file podman_ipv6_ndp_ready)" ]]; then
                        if [[ "$IPV6_NETWORK_MODE" == "manual" ]]; then
                            _yellow "Podman routed IPv6 responder is not ready for public address attachment; falling back to IPv4"
                        else
                            _yellow "Podman IPv6 responder is restarting and has not reported readiness; falling back to IPv4"
                        fi
                    else
                        IPV6_ENABLED=true
                    fi
                fi
            fi
        fi
    fi
fi
# 读取公网 IPv4（用于 SSH 连接信息显示）
host_ipv4=""
if [[ -f /usr/local/bin/podman_main_ipv4 ]]; then
    host_ipv4=$(cat /usr/local/bin/podman_main_ipv4)
fi
[[ -z "$host_ipv4" ]] && host_ipv4=$(ip -4 addr show scope global 2>/dev/null | awk '/inet / {print $2}' | cut -d/ -f1 | head -n 1)

# ======== lxcfs 检测 ========
lxcfs_volumes=""
if [[ "$ROOTLESS_MODE" != "true" ]]; then
    for dir in /var/lib/lxcfs/proc /var/lib/lxcfs; do
        if [[ -d "${dir}/proc" ]]; then
            lxcfs_volumes="-v ${dir}/proc/cpuinfo:/proc/cpuinfo:rw \
                -v ${dir}/proc/diskstats:/proc/diskstats:rw \
                -v ${dir}/proc/meminfo:/proc/meminfo:rw \
                -v ${dir}/proc/stat:/proc/stat:rw \
                -v ${dir}/proc/uptime:/proc/uptime:rw"
            break
        fi
    done
fi

# ======== 下载并加载镜像 ========
tag_loaded_image() {
    local system_type="$1"
    local canonical_image="$2"
    local load_output="$3"
    local ref
    local candidates=(
        "localhost/spiritlhl/${system_type}:latest"
        "spiritlhl/${system_type}:latest"
        "docker.io/spiritlhl/${system_type}:latest"
    )

    for ref in "${candidates[@]}"; do
        if podman image exists "$ref" 2>/dev/null; then
            podman tag "$ref" "$canonical_image" 2>/dev/null || true
            return 0
        fi
    done

    ref=$(printf '%s\n' "$load_output" | awk -F': ' '/Loaded image/ {print $NF; exit}')
    if [[ -n "$ref" ]] && podman image exists "$ref" 2>/dev/null; then
        podman tag "$ref" "$canonical_image" 2>/dev/null || true
        return 0
    fi
    return 1
}

download_and_load_image() {
    local system_type="$1"
    local arch="$ARCH_TYPE"
    local tar_filename="spiritlhl_${system_type}_${arch}.tar.gz"
    local tmp_tar
    # Podman 加载本地 tar 后镜像统一存储在 localhost/ 命名空间下
    local canonical_image="localhost/spiritlhl/${system_type}:latest"

    # 检查本地是否已有镜像
    if podman image exists "${canonical_image}" 2>/dev/null; then
        _green "Image ${canonical_image} already exists, skipping download"
        export image_name="${canonical_image}"
        return 0
    fi

    # GitHub Releases 支持 CDN 加速，允许通过环境变量替换离线包源。
    local default_release_base="https://github.com/oneclickvirt/podman/releases/download"
    local release_base_url="${PODMAN_RELEASE_BASE_URL:-$default_release_base}"
    local release_url="${release_base_url%/}/${system_type}/${tar_filename}"
    local download_url="$release_url"
    if [[ "$release_base_url" == "$default_release_base" ]]; then
        download_url="${cdn_success_url}${release_url}"
    fi
    _yellow "Downloading image: $download_url"

    tmp_tar=$(mktemp "/tmp/${tar_filename}.XXXXXX" 2>/dev/null || true)
    if [[ -z "$tmp_tar" ]]; then
        _red "Failed to allocate temporary image file"
        exit 1
    fi

    if image_mirror_download_url "$tmp_tar" "$download_url" && \
       [[ -f "$tmp_tar" ]] && [[ -s "$tmp_tar" ]]; then
        _yellow "Loading image from tar..."
        local load_output
        if load_output=$(podman load -i "$tmp_tar" 2>&1); then
            printf '%s\n' "$load_output"
            rm -f "$tmp_tar"
            # 确保以 localhost/spiritlhl/<os>:latest 标记；只使用加载结果或已知候选 tag。
            if ! podman image exists "${canonical_image}" 2>/dev/null; then
                tag_loaded_image "$system_type" "$canonical_image" "$load_output" || true
            fi
            if ! podman image exists "${canonical_image}" 2>/dev/null; then
                _red "Loaded image could not be resolved for ${system_type}"
                exit 1
            fi
            export image_name="${canonical_image}"
            _green "Image loaded: ${image_name}"
            return 0
        else
            _yellow "Failed to load tar, removing..."
            rm -f "$tmp_tar"
        fi
    else
        _yellow "CDN/direct download failed for ${download_url}"
        rm -f "$tmp_tar" 2>/dev/null
    fi

    # 节点和 Release 离线包不可用时，保留 GHCR 或自定义仓库回退。
    local ghcr_repo="${PODMAN_GHCR_IMAGE:-ghcr.io/oneclickvirt/podman}"
    local ghcr_image="${ghcr_repo}:${system_type}-${arch}"
    _yellow "Trying to pull image first: $ghcr_image"
    if podman pull "$ghcr_image"; then
        podman tag "$ghcr_image" "${canonical_image}" 2>/dev/null || true
        if podman image exists "${canonical_image}" 2>/dev/null; then
            export image_name="${canonical_image}"
        else
            export image_name="${ghcr_image}"
        fi
        _green "Image pulled: ${ghcr_image}"
        return 0
    fi


    _red "Failed to obtain image for ${system_type}"
    exit 1
}

# ======== 下载 SSH 初始化脚本 ========
download_and_copy_ssh_scripts() {
    local cname="$1"
    local sys_type="$2"
    local default_script_base="https://raw.githubusercontent.com/oneclickvirt/podman/main/scripts"
    local configured_script_base="${PODMAN_SCRIPT_BASE_URL:-$default_script_base}"
    local base_url="$configured_script_base"
    local tmp_file

    if [[ "$configured_script_base" == "$default_script_base" ]]; then
        base_url="${cdn_success_url}${configured_script_base}"
    fi

    if [[ "$sys_type" == "alpine" ]]; then
        tmp_file="/tmp/podman_${cname}_ssh_sh.sh"
        rm -f "$tmp_file" 2>/dev/null || true
        curl -sL --connect-timeout 10 --max-time 30 \
            "${base_url}/ssh_sh.sh" -o "$tmp_file" 2>/dev/null || true
        if [[ -s "$tmp_file" ]]; then
            podman cp "$tmp_file" "${cname}:/ssh_sh.sh" 2>/dev/null || true
        fi
    else
        tmp_file="/tmp/podman_${cname}_ssh_bash.sh"
        rm -f "$tmp_file" 2>/dev/null || true
        curl -sL --connect-timeout 10 --max-time 30 \
            "${base_url}/ssh_bash.sh" -o "$tmp_file" 2>/dev/null || true
        if [[ -s "$tmp_file" ]]; then
            podman cp "$tmp_file" "${cname}:/ssh_bash.sh" 2>/dev/null || true
        fi
    fi
    rm -f "$tmp_file" 2>/dev/null || true
}

# ======== btrfs 磁盘配额 ========
apply_btrfs_disk_limit() {
    local cname="$1"
    local size_gb="$2"
    local rootfs=""
    local mounted_by_script=false

    if ! command -v btrfs >/dev/null 2>&1; then
        _red "btrfs command not found; cannot apply the requested ${size_gb}GB disk limit"
        return 1
    fi

    # btrfs containers/storage layers are subvolumes.  Prefer the path exposed
    # by Podman and fall back to podman mount for versions that omit UpperDir.
    rootfs=$(podman inspect -f '{{.GraphDriver.Data.UpperDir}}' "$cname" 2>/dev/null || true)
    if [[ -z "$rootfs" || ! -d "$rootfs" ]]; then
        rootfs=$(podman mount "$cname" 2>/dev/null || true)
        [[ -n "$rootfs" ]] && mounted_by_script=true
    fi
    if [[ -z "$rootfs" || ! -d "$rootfs" ]]; then
        [[ "$mounted_by_script" == "true" ]] && podman unmount "$cname" >/dev/null 2>&1 || true
        _red "Unable to locate the btrfs rootfs for container ${cname}"
        return 1
    fi

    if ! btrfs subvolume show "$rootfs" >/dev/null 2>&1; then
        [[ "$mounted_by_script" == "true" ]] && podman unmount "$cname" >/dev/null 2>&1 || true
        _red "Container ${cname} rootfs is not a btrfs subvolume: ${rootfs}"
        return 1
    fi

    # Quota enable is idempotent at the filesystem level; older btrfs-progs
    # return non-zero when quotas are already enabled, so the limit command is
    # the authoritative operation below.
    btrfs quota enable "$rootfs" >/dev/null 2>&1 || true
    if ! btrfs qgroup limit "${size_gb}g" "$rootfs" >/dev/null 2>&1; then
        [[ "$mounted_by_script" == "true" ]] && podman unmount "$cname" >/dev/null 2>&1 || true
        _red "Failed to apply btrfs disk limit ${size_gb}GB to container ${cname}"
        return 1
    fi

    if [[ "$mounted_by_script" == "true" ]]; then
        podman unmount "$cname" >/dev/null 2>&1 || {
            _red "Failed to unmount the temporary btrfs rootfs for container ${cname}"
            return 1
        }
    fi

    _green "Applied btrfs disk limit: ${size_gb}GB (${cname})"
    return 0
}

remove_ipv4_from_ipv6_attachment() {
    local cname="$1"
    local ipv4_cidr pid gateway iface
    ipv4_cidr=$(podman inspect "$cname" --format '{{with index .NetworkSettings.Networks "podman-ipv6"}}{{if .IPAddress}}{{.IPAddress}}/{{.IPPrefixLen}}{{end}}{{end}}') || return 1
    [[ -n "$ipv4_cidr" ]] || return 0
    [[ "$ipv4_cidr" =~ ^[0-9./]+$ && "$ipv4_cidr" == */* ]] || return 1
    pid=$(podman inspect "$cname" --format '{{.State.Pid}}') || return 1
    [[ "$pid" =~ ^[1-9][0-9]*$ ]] || return 1
    gateway=$(podman inspect "$cname" --format '{{with index .NetworkSettings.Networks "podman-ipv6"}}{{.Gateway}}{{end}}') || return 1
    local addresses routes
    addresses=$(nsenter -t "$pid" -n ip -o -4 addr show) || return 1
    routes=$(nsenter -t "$pid" -n ip -4 route show default) || return 1
    iface=$(printf '%s\n' "$addresses" | awk -v cidr="$ipv4_cidr" '$4 == cidr {print $2; exit}')
    iface=${iface%%@*}
    if [[ -z "$iface" && -n "$gateway" ]]; then
        iface=$(printf '%s\n' "$routes" | awk -v gateway="$gateway" '$1 == "default" && $2 == "via" && $3 == gateway {for (i = 1; i <= NF; i++) if ($i == "dev") {print $(i + 1); exit}}')
    fi
    if [[ -z "$iface" ]]; then
        ! printf '%s\n' "$addresses" | awk -v cidr="$ipv4_cidr" '$4 == cidr {found=1} END {exit !found}' || return 1
        if [[ -n "$gateway" ]]; then
            ! printf '%s\n' "$routes" | awk -v gateway="$gateway" '$1 == "default" && $2 == "via" && $3 == gateway {found=1} END {exit !found}' || return 1
        fi
        return 0
    fi

    while nsenter -t "$pid" -n ip -4 route show default dev "$iface" | grep -q .; do
        nsenter -t "$pid" -n ip -4 route del default dev "$iface" 2>/dev/null || break
    done
    nsenter -t "$pid" -n ip -4 addr del "$ipv4_cidr" dev "$iface" 2>/dev/null || true
    ! nsenter -t "$pid" -n ip -o -4 addr show dev "$iface" | awk -v cidr="$ipv4_cidr" '$4 == cidr {found=1} END {exit !found}' || return 1
    ! nsenter -t "$pid" -n ip -4 route show default dev "$iface" | grep -q . || return 1
}

# ======== 主逻辑 ========
main() {
    _blue "Creating container: name=${name} cpu=${cpu} memory=${memory}MB system=${system}"
    _blue "SSH port: ${sshport}  port range: ${startport}-${endport}  IPv6: ${independent_ipv6}"

    download_and_load_image "$system"

    # 网络选项
    local net_opts=""
    local ipv4_isolation_opts=""
    local ipv6_env=""
    local pod_opts=""
    local publish_opts
    publish_opts=$(build_publish_options "$sshport" "$startport" "$endport")
    if [[ "$ROOTLESS_MODE" == "true" ]]; then
        net_opts=""
        ipv6_env=""
    elif [[ "$independent_ipv6" == "y" ]] && [[ "$IPV6_ENABLED" == "true" ]]; then
        if [[ "$IPV6_NETWORK_MODE" == "unmanaged" || "$IPV6_NETWORK_MODE" == "manual" ]]; then
            if ! podman network exists podman-net 2>/dev/null; then
                _red "Independent IPv6 fallback requires the managed IPv4 podman-net network"
                exit 1
            fi
            # The unmanaged network supplies the public IPv6 route.  Keep the
            # managed IPv4 network first so Podman retains NAT and -p forwarding.
            net_opts="--network podman-net --network podman-ipv6"
            ipv4_isolation_opts="--label oneclickvirt.network.ipv6-no-ipv4=true"
        else
            net_opts="--network podman-ipv6"
        fi
        ipv6_env="-e IPV6_ENABLED=true"
    else
        if podman network exists podman-net 2>/dev/null; then
            net_opts="--network podman-net"
        else
            net_opts="--network bridge"
        fi
    fi

    if [[ -n "${PODMAN_POD_NAME:-}" ]]; then
        if [[ -n "$ipv4_isolation_opts" ]]; then
            _red "Podman pod mode cannot safely isolate the secondary IPv6 network's IPv4 address"
            exit 1
        fi
        if [[ ! "$PODMAN_POD_NAME" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]]; then
            _red "Invalid PODMAN_POD_NAME: ${PODMAN_POD_NAME}"
            exit 1
        fi
        if podman pod exists "$PODMAN_POD_NAME" 2>/dev/null; then
            if ! is_truthy "${PODMAN_POD_JOIN_EXISTING:-}"; then
                _red "Pod ${PODMAN_POD_NAME} already exists. Set PODMAN_POD_JOIN_EXISTING=true to join it intentionally."
                exit 1
            fi
            _yellow "Joining existing pod ${PODMAN_POD_NAME}; make sure container services do not conflict inside the shared network namespace"
        else
            # shellcheck disable=SC2086
            if ! podman pod create \
                --name "$PODMAN_POD_NAME" \
                ${net_opts} \
                -p "${sshport}:22" \
                -p "${startport}-${endport}:${startport}-${endport}" >/dev/null; then
                _red "Failed to create pod ${PODMAN_POD_NAME}"
                exit 1
            fi
        fi
        pod_opts="--pod ${PODMAN_POD_NAME}"
        net_opts=""
        publish_opts=""
    fi

    # Podman exposes --storage-opt as a global storage configuration flag, not
    # as a container-level run/create option.  Passing size=... there makes the
    # btrfs driver reject the command with "unknown option size".  Create the
    # container first and apply a btrfs qgroup limit before starting it instead.
    local podman_action="run"
    local detach_opt="-d"
    if [[ "$btrfs_support" == "Y" ]] && [[ "$disk" -gt 0 ]]; then
        podman_action="create"
        detach_opt=""
    fi
    local cap_opts=""
    if [[ "$ROOTLESS_MODE" != "true" ]]; then
        cap_opts="--cap-add=MKNOD --cap-add=NET_ADMIN --cap-add=NET_RAW"
    fi

    # CPU 限制（podman 使用 --cpus 与 docker 相同）
    # 内存限制
    # 运行容器
    # shellcheck disable=SC2086
    if ! podman "$podman_action" ${detach_opt} \
        --pull=never \
        --cpus="${cpu}" \
        --memory="${memory}m" \
        --memory-swap="${memory}m" \
        --name "${name}" \
        ${ipv4_isolation_opts} \
        ${pod_opts} \
        ${net_opts} \
        ${publish_opts} \
        ${cap_opts} \
        --restart always \
        ${lxcfs_volumes} \
        ${ipv6_env} \
        -e ROOT_PASSWORD="${passwd}" \
        "${image_name}"; then
        _red "Failed to create container ${name}"
        exit 1
    fi

    if [[ "$podman_action" == "create" ]]; then
        if ! apply_btrfs_disk_limit "$name" "$disk"; then
            podman rm -f "$name" >/dev/null 2>&1 || true
            _red "Failed to create container ${name} with the requested disk limit"
            exit 1
        fi
        if ! podman start "$name" >/dev/null; then
            podman rm -f "$name" >/dev/null 2>&1 || true
            _red "Failed to start container ${name} after applying the disk limit"
            exit 1
        fi
    fi

    if [[ "$ROOTLESS_MODE" != "true" && "$independent_ipv6" == "y" && "$IPV6_ENABLED" == "true" && \
          ("$IPV6_NETWORK_MODE" == "unmanaged" || "$IPV6_NETWORK_MODE" == "manual") ]]; then
        if ! remove_ipv4_from_ipv6_attachment "$name"; then
            podman rm -f "$name" >/dev/null 2>&1 || true
            _red "Failed to isolate IPv4 on the secondary Podman IPv6 network"
            exit 1
        fi
    fi

    if [[ "$IPV6_NETWORK_MODE" == "manual" && "$independent_ipv6" == "y" && "$IPV6_ENABLED" == "true" ]]; then
        if ! podman_ipv6_address=$( /usr/local/bin/podman-ipv6-attach.sh "$name" 2>/dev/null ); then
            podman rm -f "$name" >/dev/null 2>&1 || true
            _red "Failed to attach a routed IPv6 address to ${name}"
            exit 1
        fi
        podman_ipv6_address=$(printf '%s\n' "$podman_ipv6_address" | awk 'NF {print $NF; exit}')
        [[ -n "$podman_ipv6_address" ]] || {
            podman rm -f "$name" >/dev/null 2>&1 || true
            _red "The Podman IPv6 attach helper returned no address for ${name}"
            exit 1
        }
    fi

    _green "Container ${name} created successfully"
    sleep 3

    # 复制并执行 SSH 初始化脚本
    download_and_copy_ssh_scripts "$name" "$system"

    if [[ "$system" == "alpine" ]]; then
        if podman exec "${name}" test -f /ssh_sh.sh 2>/dev/null; then
            podman exec -e ROOT_PASSWORD="${passwd}" "${name}" sh -c 'sh /ssh_sh.sh "$ROOT_PASSWORD"' 2>/dev/null || true
        else
            _yellow "ssh_sh.sh not found in container, relying on built-in entrypoint"
        fi
        podman exec -e ROOT_PASSWORD="${passwd}" "${name}" sh -c 'printf "%s\n" "root:${ROOT_PASSWORD}" | chpasswd' 2>/dev/null || true
    else
        if podman exec "${name}" test -f /ssh_bash.sh 2>/dev/null; then
            podman exec -e ROOT_PASSWORD="${passwd}" "${name}" bash -c 'bash /ssh_bash.sh "$ROOT_PASSWORD"' 2>/dev/null || true
        else
            _yellow "ssh_bash.sh not found in container, relying on built-in entrypoint"
        fi
        podman exec -e ROOT_PASSWORD="${passwd}" "${name}" bash -c 'printf "%s\n" "root:${ROOT_PASSWORD}" | chpasswd' 2>/dev/null || true
    fi

    # 尝试启动 sshd（若 entrypoint 未自动启动）
    if [[ "$system" == "alpine" ]]; then
        podman exec "${name}" sh -c "pgrep -x sshd || /usr/sbin/sshd" 2>/dev/null || true
    else
        podman exec "${name}" bash -c \
            "pgrep -x sshd >/dev/null || (service ssh start 2>/dev/null || service sshd start 2>/dev/null || /usr/sbin/sshd 2>/dev/null)" 2>/dev/null || true
    fi

    sleep 2

    # 记录容器信息。批量模式保留同名临时记录供 create_podman.sh 消费；单容器模式写入 ctlog。
    local record
    record="$name $sshport $passwd $cpu $memory $startport $endport $disk"
    if is_truthy "${PODMAN_BATCH_MODE:-}"; then
        printf "%s\n" "$record" > "${name}"
    else
        printf "%s\n" "$record" >> ctlog
    fi
    printf "%s\n" "$record"

    # 查询容器实际获得的 IPv6 地址（仅 IPv6 模式）
    local container_ipv6="${podman_ipv6_address:-}"
    if [[ "$independent_ipv6" == "y" ]] && [[ "$IPV6_ENABLED" == "true" ]]; then
        [[ -n "$container_ipv6" ]] || container_ipv6=$(podman inspect -f \
            '{{range .NetworkSettings.Networks}}{{if .GlobalIPv6Address}}{{.GlobalIPv6Address}}{{"\n"}}{{end}}{{end}}' \
            "${name}" 2>/dev/null | awk 'NF {print; exit}' || true)
        [[ -z "$container_ipv6" ]] && container_ipv6=$(podman inspect -f \
            '{{range .NetworkSettings.Networks}}{{if .IPAddress}}{{.IPAddress}}{{"\n"}}{{end}}{{end}}' \
            "${name}" 2>/dev/null | awk '/:/ {print; exit}' || true)
    fi

    echo ""
    _green "======================================================"
    _green "  Container: ${name}"
    _green "  System:    ${system}"
    _green "  SSH:       ${host_ipv4}:${sshport}"
    _green "  Password:  ${passwd}"
    _green "  Ports:     ${startport}-${endport}"
    if [[ -n "$container_ipv6" ]]; then
        _green "  IPv6:      ${container_ipv6}"
    fi
    _green "======================================================"
}

main "$@"
