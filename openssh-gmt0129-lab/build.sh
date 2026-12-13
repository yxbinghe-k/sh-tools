#!/usr/bin/env bash
set -Eeuo pipefail

if (($# != 0)); then
    printf 'This tool is interactive and accepts no command-line arguments.\n' >&2
    exit 2
fi
if [[ ! -t 0 ]]; then
    printf 'Run this script from an interactive terminal.\n' >&2
    exit 2
fi

SCRIPT_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
WORK_DIR="$SCRIPT_DIR/build"
LOG_DIR="$WORK_DIR/logs"
OPENSSH_DIR="$WORK_DIR/openssh"
PUTTY_DIR="$WORK_DIR/gmputty"
PREFIX="$WORK_DIR/openssh-prefix"
OPENSSH_TAG='V_10_6_P2'
OPENSSH_COMMIT='d449e662b6b8b8cb20e852d8084c269af1c5e8f1'
PUTTY_COMMIT='c3c0d2d2da124c78d7d3d7cc07fd7c67b11da32e'
OPENSSH_ARCHIVE="$SCRIPT_DIR/sources/openssh-portable-${OPENSSH_COMMIT}.tar.gz"
PUTTY_ARCHIVE="$SCRIPT_DIR/sources/gmputty-${PUTTY_COMMIT}.tar.gz"

pause() {
    printf '\nPress Enter to return to the menu / 按回车返回菜单。'
    read -r _ || true
}

confirm() {
    local answer
    read -r -p "$1 [y/N / 是/否] " answer
    [[ "$answer" == [yY] || "$answer" == [yY][eE][sS] ]]
}

detect_pkg_manager() {
    if command -v apt-get >/dev/null 2>&1; then
        printf apt
    elif command -v dnf >/dev/null 2>&1; then
        printf dnf
    elif command -v yum >/dev/null 2>&1; then
        printf yum
    elif command -v zypper >/dev/null 2>&1; then
        printf zypper
    elif command -v pacman >/dev/null 2>&1; then
        printf pacman
    else
        printf unknown
    fi
}

build_jobs() {
    local jobs
    jobs=$(getconf _NPROCESSORS_ONLN 2>/dev/null || printf 2)
    [[ "$jobs" =~ ^[0-9]+$ ]] || jobs=2
    ((jobs < 1)) && jobs=2
    ((jobs > 8)) && jobs=8
    printf '%s' "$jobs"
}

status_check() {
    local os_id=os-unknown os_like='' manager arch
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        os_id=${ID:-os-unknown}
        os_like=${ID_LIKE:-}
    fi
    manager=$(detect_pkg_manager)
    arch=$(uname -m)
    printf 'OS: %s (ID_LIKE=%s)\nPackage manager: %s\nArchitecture: %s\n' \
        "$os_id" "${os_like:-none}" "$manager" "$arch"
    printf 'Pinned OpenSSH: %s (%s)\nPinned gmputty: %s\n' \
        "$OPENSSH_TAG" "$OPENSSH_COMMIT" "$PUTTY_COMMIT"
    for tool in git make gcc cmake autoreconf python3 pkg-config patch; do
        if command -v "$tool" >/dev/null 2>&1; then
            printf '  available: %s\n' "$tool"
        else
            printf '  missing:   %s\n' "$tool"
        fi
    done
    if pkg-config --exists gtk+-3.0 2>/dev/null; then
        printf '  GTK 3 GUI build: available (%s)\n' "$(pkg-config --modversion gtk+-3.0)"
    else
        printf '  GTK 3 GUI build: unavailable (GMPutty CLI can still be built)\n'
    fi
    for module in openssl zlib; do
        if pkg-config --exists "$module" 2>/dev/null; then
            printf '  %s headers/libs: %s\n' "$module" "$(pkg-config --modversion "$module")"
        else
            printf '  %s headers/libs: missing\n' "$module"
        fi
    done
    printf 'ss listener check: '
    if command -v ss >/dev/null 2>&1; then
        printf 'available\n'
    else
        printf 'missing (loopback test unavailable)\n'
    fi
}

check_build_prerequisites() {
    local failed=0 tool
    for tool in git make gcc cmake autoreconf pkg-config patch sha256sum; do
        if ! command -v "$tool" >/dev/null 2>&1; then
            printf 'Missing local build tool: %s\n' "$tool"
            failed=1
        fi
    done
    for module in openssl zlib; do
        if ! pkg-config --exists "$module" 2>/dev/null; then
            printf 'Missing local development library: %s\n' "$module"
            failed=1
        fi
    done
    if ((failed)); then
        printf 'Install the missing dependencies from local OS media or choose option 1.2.\n'
        return 1
    fi
    printf 'PASS: local OpenSSH build prerequisites are available. GTK 3 is optional.\n'
}

install_dependencies_locally() {
    local manager sudo_cmd=() os_id=unknown os_version= arch repo_dir apt_root apt_source plan plan_rc pkg repo_uri
    local apt_opts=() apt_holds_before=() apt_holds_after=() apt_holds_restore=()
    local deps=(build-essential autoconf automake libtool pkg-config libssl-dev zlib1g-dev cmake python3 git iproute2)
    local rpm_deps=(gcc make autoconf automake libtool pkgconf-pkg-config openssl-devel zlib-devel cmake python3 git iproute)

    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        . /etc/os-release
        os_id=${ID:-unknown}
        os_version=${VERSION_ID:-}
    fi
    arch=$(uname -m)
    manager=$(detect_pkg_manager)
    if ((EUID != 0)); then
        command -v sudo >/dev/null 2>&1 || { printf 'Root or sudo is required.\n' >&2; return 1; }
        sudo_cmd=(sudo)
    fi

    mkdir -p "$LOG_DIR"
    case "$os_id:$os_version:$arch:$manager" in
        ubuntu:22.04:aarch64:apt|ubuntu:22.04:arm64:apt)
            repo_dir="$SCRIPT_DIR/offline/ubuntu-22.04-arm64/debs"
            if [[ ! -s "$repo_dir/Packages.gz" || ! -s "$SCRIPT_DIR/offline/ubuntu-22.04-arm64/SHA256SUMS" ]]; then
                printf 'Ubuntu 22.04 ARM64 offline bundle is incomplete.\n' >&2
                return 1
            fi
            (cd "$SCRIPT_DIR/offline/ubuntu-22.04-arm64" && sha256sum -c SHA256SUMS) || return 1
            apt_root="$WORK_DIR/offline-apt"
            mkdir -p "$apt_root/lists/partial" "$apt_root/cache/archives/partial"
            apt_source="$apt_root/sources.list"
            printf 'deb [trusted=yes] file:%s ./\n' "$repo_dir" >"$apt_source"
            apt_opts=(-o "Dir::Etc::sourcelist=$apt_source" -o Dir::Etc::sourceparts=-
                -o "Dir::State::lists=$apt_root/lists" -o "Dir::Cache::archives=$apt_root/cache/archives")
            printf 'Offline dependency backend: Ubuntu 22.04 ARM64 local APT repository.\n'
            printf 'GTK 3 headers are optional and are not included in this Ubuntu bundle; GMPutty CLI builds remain available.\n'
            "${sudo_cmd[@]}" apt-get "${apt_opts[@]}" update >"$LOG_DIR/apt-local-update.log" 2>&1 || {
                cat "$LOG_DIR/apt-local-update.log" >&2
                return 1
            }
            apt-cache "${apt_opts[@]}" policy "${deps[@]}" >"$LOG_DIR/apt-local-cache-policy-before.log" 2>&1 || return 1
            plan="$LOG_DIR/apt-local-dependency-plan.log"
            if ! "${sudo_cmd[@]}" apt-get "${apt_opts[@]}" -s --allow-change-held-packages install --no-install-recommends "${deps[@]}" >"$plan" 2>&1; then
                cat "$plan" >&2
                return 1
            fi
            ;;
        openEuler:24.03:x86_64:dnf|openeuler:24.03:x86_64:dnf)
            repo_dir="$SCRIPT_DIR/offline/openeuler-24.03-x86_64"
            if [[ ! -s "$repo_dir/repodata/repomd.xml" || ! -s "$repo_dir/SHA256SUMS" ]]; then
                printf 'openEuler 24.03 x86_64 offline repository is incomplete.\n' >&2
                return 1
            fi
            (cd "$repo_dir" && sha256sum -c SHA256SUMS) || return 1
            printf 'Offline dependency backend: openEuler 24.03 x86_64 local DNF repository.\n'
            if confirm 'Include optional GTK 3 development headers for GMPutty GUI builds?'; then
                rpm_deps+=(gtk3-devel)
            fi
            repo_uri="file://$repo_dir"
            plan="$LOG_DIR/dnf-local-dependency-plan.log"
            plan_rc=0
            "${sudo_cmd[@]}" dnf --disablerepo='*' --repofrompath=kit,"$repo_uri" --setopt=kit.gpgcheck=1 \
                install --assumeno "${rpm_deps[@]}" >"$plan" 2>&1 || plan_rc=$?
            if ! grep -Eq '^(Dependencies resolved\.|Nothing to do\.)' "$plan" || \
                { ((plan_rc != 0)) && ! grep -Fq 'Operation aborted.' "$plan"; }; then
                cat "$plan" >&2
                return 1
            fi
            ;;
        *)
            printf 'No bundled offline dependency set matches %s %s (%s, %s). Choose online install or install dependencies from matching local OS media.\n' \
                "$os_id" "$os_version" "$arch" "$manager" >&2
            return 1
            ;;
    esac

    if [[ "$manager" == apt ]]; then
        if grep -Eq '[1-9][0-9]* to remove' "$plan"; then
            cat "$plan" >&2
            printf 'APT local plan would remove packages; refusing.\n' >&2
            return 1
        fi
        cat "$plan"
        confirm 'Apply the displayed local-only APT plan?' || return 0
        mapfile -t apt_holds_before < <("${sudo_cmd[@]}" apt-mark showhold)
        plan_rc=0
        "${sudo_cmd[@]}" apt-get "${apt_opts[@]}" install -y --allow-change-held-packages --no-install-recommends \
            "${deps[@]}" >"$LOG_DIR/apt-local-install.log" 2>&1 || plan_rc=$?
        mapfile -t apt_holds_after < <("${sudo_cmd[@]}" apt-mark showhold)
        for pkg in "${apt_holds_before[@]}"; do
            if ! printf '%s\n' "${apt_holds_after[@]}" | grep -Fqx -- "$pkg"; then apt_holds_restore+=("$pkg"); fi
        done
        if ((${#apt_holds_restore[@]})); then "${sudo_cmd[@]}" apt-mark hold "${apt_holds_restore[@]}"; fi
        if ((plan_rc != 0)); then cat "$LOG_DIR/apt-local-install.log" >&2; return 1; fi
        cat "$LOG_DIR/apt-local-install.log"
        apt-cache "${apt_opts[@]}" policy "${deps[@]}" >"$LOG_DIR/apt-local-cache-policy-after.log" 2>&1
        dpkg-query -W -f='${Package}\t${Version}\t${db:Status-Abbrev}\n' "${deps[@]}" \
            >"$LOG_DIR/apt-local-package-status.log" 2>&1 || true
    else
        cat "$plan"
        confirm 'Apply the displayed local-only DNF plan?' || return 0
        if ! "${sudo_cmd[@]}" dnf --disablerepo='*' --repofrompath=kit,"$repo_uri" --setopt=kit.gpgcheck=1 \
            install -y "${rpm_deps[@]}" >"$LOG_DIR/dnf-local-install.log" 2>&1; then
            cat "$LOG_DIR/dnf-local-install.log" >&2
            return 1
        fi
        cat "$LOG_DIR/dnf-local-install.log"
    fi
    check_build_prerequisites
}

install_dependencies() {
    local manager sudo_cmd=() apt_plan package_log plan_rc candidate pkg
    local gui_pkg=()
    local apt_versions=() apt_policy_packages=() apt_holds_before=() apt_holds_after=() apt_holds_restore=()
    manager=$(detect_pkg_manager)
    case "$manager" in
        apt)
            printf 'APT packages: build-essential autoconf automake libtool pkg-config libssl-dev zlib1g-dev cmake python3 git iproute2; GTK 3 is optional\n'
            ;;
        dnf|yum)
            printf 'DNF/YUM packages: gcc make autoconf automake libtool pkgconf-pkg-config openssl-devel zlib-devel cmake python3 git iproute; GTK 3 is optional\n'
            ;;
        zypper)
            printf 'Zypper packages: gcc make autoconf automake libtool pkg-config libopenssl-devel zlib-devel cmake python3 git iproute2; GTK 3 is optional\n'
            ;;
        pacman)
            printf 'Pacman packages: base-devel autoconf automake libtool pkgconf openssl zlib cmake python git iproute2; GTK 3 is optional\n'
            ;;
        *)
            printf 'Unsupported package manager. Install a C toolchain, Autoconf/Automake, OpenSSL and zlib development files, CMake, Python 3, Git, and iproute2 manually.\n' >&2
            return 1
            ;;
    esac
    if confirm 'Include optional GTK 3 development headers for GMPutty GUI builds?'; then
        case "$manager" in
            apt) gui_pkg=(libgtk-3-dev) ;;
            dnf|yum|zypper) gui_pkg=(gtk3-devel) ;;
            pacman) gui_pkg=(gtk3) ;;
        esac
    fi
    if ((EUID != 0)); then
        if ! command -v sudo >/dev/null 2>&1; then
            printf 'Root or sudo is required to install packages.\n' >&2
            return 1
        fi
        sudo_cmd=(sudo)
    fi
    case "$manager" in
        apt)
            confirm 'Refresh APT metadata and preview the dependency plan?' || return 0
            mkdir -p "$LOG_DIR"
            if ! "${sudo_cmd[@]}" apt-get update >"$LOG_DIR/apt-update.log" 2>&1; then
                tail -n 40 "$LOG_DIR/apt-update.log" >&2
                printf 'APT metadata refresh failed; no dependency packages were installed.\n' >&2
                return 1
            fi
            # These installed runtime packages often need to move together with
            # the compiler/OpenSSL/Python development packages. Pin only each
            # installed package's current repository candidate; never request a
            # blanket upgrade of all held packages.
            for pkg in gcc-11-base cpp-11 gcc-12-base libatomic1 libgcc-s1 \
                libgfortran5 libgomp1 libstdc++6 libssl3 python3-minimal \
                libpython3-stdlib python3; do
                candidate=$(apt-cache policy "$pkg" 2>/dev/null | awk '$1 == "Candidate:" {print $2; exit}')
                if [[ -n "$candidate" && "$candidate" != '(none)' ]]; then
                    if dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null | grep -q 'ok installed$'; then
                        apt_versions+=("$pkg=$candidate")
                    fi
                fi
            done
            printf 'Candidate versions included in the scoped APT plan: %s\n' \
                "${apt_versions[*]:-(none)}"
            apt_policy_packages=(build-essential autoconf automake libtool pkg-config \
                libssl-dev zlib1g-dev cmake python3 git iproute2 "${gui_pkg[@]}" \
                gcc-11-base cpp-11 gcc-12-base libatomic1 libgcc-s1 \
                libgfortran5 libgomp1 libstdc++6 libssl3 python3-minimal \
                libpython3-stdlib)
            apt-cache policy "${apt_policy_packages[@]}" >"$LOG_DIR/apt-cache-policy.log" 2>&1 || {
                printf 'Could not capture APT package policy; no packages were installed.\n' >&2
                return 1
            }
            printf 'APT installed/candidate policy saved to %s\n' "$LOG_DIR/apt-cache-policy.log"
            mapfile -t apt_holds_before < <("${sudo_cmd[@]}" apt-mark showhold)
            printf '%s\n' "${apt_holds_before[@]}" >"$LOG_DIR/apt-holds-before-install.txt"
            apt_plan="$LOG_DIR/apt-dependency-plan.log"
            if ! "${sudo_cmd[@]}" apt-get -s --allow-change-held-packages install --no-install-recommends \
                build-essential autoconf automake libtool pkg-config libssl-dev \
                zlib1g-dev cmake python3 git iproute2 "${gui_pkg[@]}" "${apt_versions[@]}" >"$apt_plan" 2>&1; then
                tail -n 60 "$apt_plan" >&2
                printf 'APT cannot resolve the dependency plan; no dependency packages were installed. Review: %s\n' \
                    "$apt_plan" >&2
                return 1
            fi
            if grep -Eq '[1-9][0-9]* to remove' "$apt_plan"; then
                tail -n 60 "$apt_plan" >&2
                printf 'APT plan would remove packages; refusing to apply it. Review: %s\n' "$apt_plan" >&2
                return 1
            fi
            # APT's summary may say "0 upgraded, 0 newly installed" while
            # the package database contains many unrelated held packages.
            # Do not run a write transaction or hold-restoration logic when
            # the resolver produced no package actions at all.
            if ! grep -qE '^(Inst|Remv|Conf) ' "$apt_plan"; then
                printf 'APT plan contains no package actions; skipping the install transaction and hold changes.\n'
                : >"$LOG_DIR/apt-install.log"
                cp "$LOG_DIR/apt-holds-before-install.txt" "$LOG_DIR/apt-holds-after-install.txt"
                apt-cache policy "${apt_policy_packages[@]}" \
                    >"$LOG_DIR/apt-cache-policy-after-install.log" 2>&1 || {
                    printf 'Could not capture post-check APT policy; dependencies were not changed.\n' >&2
                    return 1
                }
                check_build_prerequisites
                return $?
            fi
            cat "$apt_plan"
            confirm 'Apply the displayed APT dependency and upgrade plan?' || return 0
            plan_rc=0
            "${sudo_cmd[@]}" apt-get install -y --allow-change-held-packages --no-install-recommends \
                build-essential autoconf automake libtool pkg-config libssl-dev \
                zlib1g-dev cmake python3 git iproute2 "${gui_pkg[@]}" "${apt_versions[@]}" \
                >"$LOG_DIR/apt-install.log" 2>&1 || plan_rc=$?
            mapfile -t apt_holds_after < <("${sudo_cmd[@]}" apt-mark showhold)
            for pkg in "${apt_holds_before[@]}"; do
                if ! printf '%s\n' "${apt_holds_after[@]}" | grep -Fqx -- "$pkg"; then
                    apt_holds_restore+=("$pkg")
                fi
            done
            if ((${#apt_holds_restore[@]})); then
                if ! "${sudo_cmd[@]}" apt-mark hold "${apt_holds_restore[@]}" \
                    >"$LOG_DIR/apt-hold-restore.log" 2>&1; then
                    cat "$LOG_DIR/apt-hold-restore.log" >&2
                    printf 'APT installed the dependencies, but some original package holds could not be restored. Review %s.\n' \
                        "$LOG_DIR/apt-hold-restore.log" >&2
                    return 1
                fi
            else
                : >"$LOG_DIR/apt-hold-restore.log"
            fi
            mapfile -t apt_holds_after < <("${sudo_cmd[@]}" apt-mark showhold)
            for pkg in "${apt_holds_before[@]}"; do
                if ! printf '%s\n' "${apt_holds_after[@]}" | grep -Fqx -- "$pkg"; then
                    printf 'Original APT hold was not restored: %s\n' "$pkg" >&2
                    return 1
                fi
            done
            printf '%s\n' "${apt_holds_after[@]}" >"$LOG_DIR/apt-holds-after-install.txt"
            if ((plan_rc != 0)); then
                tail -n 60 "$LOG_DIR/apt-install.log" >&2
                printf 'APT installation failed; original hold markers were checked and restored. Review: %s\n' \
                    "$LOG_DIR/apt-install.log" >&2
                return 1
            fi
            tail -n 30 "$LOG_DIR/apt-install.log"
            apt-cache policy "${apt_policy_packages[@]}" >"$LOG_DIR/apt-cache-policy-after-install.log" 2>&1
            dpkg-query -W -f='${Package}\t${Version}\t${db:Status-Abbrev}\n' \
                build-essential autoconf automake libtool pkg-config libssl-dev \
                zlib1g-dev cmake python3 git iproute2 gcc-11-base cpp-11 gcc-12-base \
                libatomic1 libgcc-s1 libgfortran5 libgomp1 libstdc++6 libssl3 \
                python3-minimal libpython3-stdlib >"$LOG_DIR/apt-package-status.log"
            ;;
        dnf)
            confirm 'Preview the DNF dependency and upgrade plan?' || return 0
            mkdir -p "$LOG_DIR"
            package_log="$LOG_DIR/dnf-dependency-plan.log"
            plan_rc=0
            "${sudo_cmd[@]}" dnf install --assumeno \
                gcc make autoconf automake libtool pkgconf-pkg-config \
                openssl-devel zlib-devel cmake python3 git iproute "${gui_pkg[@]}" \
                >"$package_log" 2>&1 || plan_rc=$?
            if ! grep -Eq '^(Dependencies resolved\.|Nothing to do\.)' "$package_log" || \
                { ((plan_rc != 0)) && ! grep -Fq 'Operation aborted.' "$package_log"; }; then
                tail -n 60 "$package_log" >&2
                printf 'DNF could not resolve the dependency plan; no packages were installed. Review: %s\n' \
                    "$package_log" >&2
                return 1
            fi
            cat "$package_log"
            confirm 'Apply the displayed DNF dependency and upgrade plan?' || return 0
            if ! "${sudo_cmd[@]}" dnf install -y \
                gcc make autoconf automake libtool pkgconf-pkg-config \
                openssl-devel zlib-devel cmake python3 git iproute "${gui_pkg[@]}" \
                >"$LOG_DIR/dnf-install.log" 2>&1; then
                tail -n 60 "$LOG_DIR/dnf-install.log" >&2
                printf 'DNF installation failed. Review: %s\n' "$LOG_DIR/dnf-install.log" >&2
                return 1
            fi
            tail -n 30 "$LOG_DIR/dnf-install.log"
            ;;
        yum)
            confirm 'Preview the YUM dependency and upgrade plan?' || return 0
            mkdir -p "$LOG_DIR"
            package_log="$LOG_DIR/yum-dependency-plan.log"
            plan_rc=0
            "${sudo_cmd[@]}" yum --assumeno install \
                gcc make autoconf automake libtool pkgconfig \
                openssl-devel zlib-devel cmake python3 git iproute "${gui_pkg[@]}" \
                >"$package_log" 2>&1 || plan_rc=$?
            if ! grep -Eq '^(Dependencies resolved\.|Nothing to do\.)' "$package_log" || \
                { ((plan_rc != 0)) && ! grep -Fq 'Operation aborted.' "$package_log"; }; then
                tail -n 60 "$package_log" >&2
                printf 'YUM could not resolve the dependency plan; no packages were installed. Review: %s\n' \
                    "$package_log" >&2
                return 1
            fi
            cat "$package_log"
            confirm 'Apply the displayed YUM dependency and upgrade plan?' || return 0
            if ! "${sudo_cmd[@]}" yum install -y \
                gcc make autoconf automake libtool pkgconfig \
                openssl-devel zlib-devel cmake python3 git iproute "${gui_pkg[@]}" \
                >"$LOG_DIR/yum-install.log" 2>&1; then
                tail -n 60 "$LOG_DIR/yum-install.log" >&2
                printf 'YUM installation failed. Review: %s\n' "$LOG_DIR/yum-install.log" >&2
                return 1
            fi
            tail -n 30 "$LOG_DIR/yum-install.log"
            ;;
        zypper)
            confirm 'Install these build dependencies? / 安装这些构建依赖吗？' || return 0
            "${sudo_cmd[@]}" zypper --non-interactive install gcc make autoconf automake libtool pkg-config libopenssl-devel zlib-devel cmake python3 git iproute2 "${gui_pkg[@]}"
            ;;
        pacman)
            confirm 'Install these build dependencies? / 安装这些构建依赖吗？' || return 0
            "${sudo_cmd[@]}" pacman -Sy --needed --noconfirm base-devel autoconf automake libtool pkgconf openssl zlib cmake python git iproute2 "${gui_pkg[@]}"
            ;;
    esac
}

clone_or_verify() {
    mkdir -p "$WORK_DIR" "$LOG_DIR"
    local got source archive source_dir repo ref expected_hash actual_hash actual_commit expected_patch_stamp patch_stamp
    expected_patch_stamp="$OPENSSH_COMMIT $(sha256sum \
        "$SCRIPT_DIR/patches/openssh-shangmi.patch" \
        "$SCRIPT_DIR/patches/openssh-kap-point-check.patch" \
        "$SCRIPT_DIR/patches/gmputty-kap-compat.patch" | awk '{printf "%s%s", sep, $1; sep=","}')"
    for source in openssh gmputty; do
        if [[ "$source" == openssh ]]; then
            got=$OPENSSH_COMMIT
            archive=$OPENSSH_ARCHIVE
            source_dir=$OPENSSH_DIR
            repo=https://github.com/openssh/openssh-portable.git
            ref=$OPENSSH_TAG
        else
            got=$PUTTY_COMMIT
            archive=$PUTTY_ARCHIVE
            source_dir=$PUTTY_DIR
            repo=https://github.com/yxbinghe-k/gmputty.git
            ref=$PUTTY_COMMIT
        fi
        if [[ -f "$archive" ]]; then
            expected_hash=$(awk -v f="$(basename "$archive")" '$2 == f {print $1; exit}' "$SCRIPT_DIR/sources/SHA256SUMS" 2>/dev/null || true)
            actual_hash=$(sha256sum "$archive" | awk '{print $1}')
            [[ -n "$expected_hash" && "$actual_hash" == "$expected_hash" ]] || {
                printf 'Source archive checksum failed: %s\n' "$archive" >&2
                return 1
            }
            patch_stamp=''
            [[ "$source" == openssh && -r "$source_dir/.patches-applied" ]] && patch_stamp=$(<"$source_dir/.patches-applied")
            if [[ ! -f "$source_dir/.source-commit" ]] || \
                [[ "$(<"$source_dir/.source-commit")" != "$got" ]] || \
                { [[ "$source" == openssh ]] && [[ "$patch_stamp" != "$expected_patch_stamp" ]]; }; then
                rm -rf -- "$source_dir"
                mkdir -p "$source_dir"
                tar -xzf "$archive" -C "$source_dir" --strip-components=1
                printf '%s\n' "$got" >"$source_dir/.source-commit"
            fi
        elif [[ ! -d "$source_dir/.git" ]]; then
            if ! confirm "Pinned $source source archive is missing. Fetch the pinned source via the configured proxy? / 缺少 $source 固定版本源码包，是否通过配置的代理拉取？"; then
                return 1
            fi
            local proxy
            read -r -p 'HTTP proxy / HTTP 代理 [http://10.100.10.254:10808]: ' proxy
            proxy=${proxy:-http://10.100.10.254:10808}
            git -c "http.proxy=$proxy" clone --no-checkout "$repo" "$source_dir" || return 1
            git -C "$source_dir" -c "http.proxy=$proxy" fetch --depth 1 origin "$ref" || return 1
            git -C "$source_dir" checkout --detach FETCH_HEAD || return 1
            actual_commit=$(git -C "$source_dir" rev-parse HEAD)
            [[ "$actual_commit" == "$got" ]] || {
                printf '%s source pin mismatch: expected %s, got %s\n' "$source" "$got" "$actual_commit" >&2
                return 1
            }
        else
            if [[ "$source" == gmputty ]]; then
                git -C "$source_dir" fetch --depth 1 origin "$got" || return 1
                git -C "$source_dir" checkout --detach "$got" || return 1
            fi
            local actual_commit
            actual_commit=$(git -C "$source_dir" rev-parse HEAD)
            [[ "$actual_commit" == "$got" ]] || {
                printf '%s source pin mismatch: expected %s, got %s\n' "$source" "$got" "$actual_commit" >&2
                return 1
            }
        fi
    done
    patch_stamp=''
    [[ -r "$OPENSSH_DIR/.patches-applied" ]] && patch_stamp=$(<"$OPENSSH_DIR/.patches-applied")
    if [[ "$patch_stamp" == "$expected_patch_stamp" ]]; then
        printf 'Pinned OpenSSH source and bundled patches already verified.\n'
        return 0
    fi
    if patch --dry-run -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/openssh-shangmi.patch" >/dev/null 2>&1; then
        patch -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/openssh-shangmi.patch"
    elif ! patch --dry-run -R -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/openssh-shangmi.patch" >/dev/null 2>&1; then
        printf 'The bundled upstream patch does not match the pinned OpenSSH source.\n' >&2
        return 1
    fi
    if patch --dry-run -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/openssh-kap-point-check.patch" >/dev/null 2>&1; then
        patch -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/openssh-kap-point-check.patch"
    elif ! patch --dry-run -R -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/openssh-kap-point-check.patch" >/dev/null 2>&1; then
        printf 'The reviewed KAP point-check fix does not match the patched source.\n' >&2
        return 1
    fi
    if patch --dry-run -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/gmputty-kap-compat.patch" >/dev/null 2>&1; then
        patch -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/gmputty-kap-compat.patch"
    elif ! patch --dry-run -R -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/gmputty-kap-compat.patch" >/dev/null 2>&1; then
        printf 'The gmputty compatibility delta does not match the patched source.\n' >&2
        return 1
    fi
    printf '%s\n' "$expected_patch_stamp" >"$OPENSSH_DIR/.patches-applied"
    printf 'Source revisions and all patches verified.\n'
}

build_sources() {
    local ssh_version sshd_version
    if [[ -x "$PREFIX/sbin/sshd" && -x "$PUTTY_DIR/build/plink" && -x "$PUTTY_DIR/build/puttygen" ]]; then
        printf 'Build outputs already exist under %s. Rebuilding requires removing that build directory manually.\n' "$WORK_DIR"
        return 1
    fi
    clone_or_verify
    (cd "$OPENSSH_DIR" && autoreconf -fi && ./configure \
        --prefix="$PREFIX" \
        --sysconfdir="$WORK_DIR/openssh-etc" \
        --with-privsep-path="$WORK_DIR/openssh-var/empty") \
        >"$LOG_DIR/openssh-configure.log" 2>&1 || {
            tail -n 40 "$LOG_DIR/openssh-configure.log" >&2
            return 1
        }
    (cd "$OPENSSH_DIR" && make -j"$(build_jobs)" && make install) \
        >"$LOG_DIR/openssh-build-install.log" 2>&1 || {
            tail -n 60 "$LOG_DIR/openssh-build-install.log" >&2
            return 1
        }
    chmod 0755 "$PREFIX/libexec/ssh-keysign"
    cmake -S "$PUTTY_DIR" -B "$PUTTY_DIR/build" \
        -DCMAKE_BUILD_TYPE=Release \
        -DPUTTY_GTK_VERSION="$(pkg-config --exists gtk+-3.0 2>/dev/null && printf 3 || printf NONE)" \
        >"$LOG_DIR/gmputty-configure.log" 2>&1 || {
            tail -n 40 "$LOG_DIR/gmputty-configure.log" >&2
            return 1
        }
    local -a putty_targets=(plink puttygen testcrypt)
    if pkg-config --exists gtk+-3.0 2>/dev/null; then
        putty_targets+=(puttyapp)
    else
        printf 'GTK 3 development files absent: GMPutty GUI will not be built; CLI tools remain available.\n'
    fi
    cmake --build "$PUTTY_DIR/build" -j"$(build_jobs)" \
        --target "${putty_targets[@]}" >"$LOG_DIR/gmputty-build.log" 2>&1 || {
            tail -n 60 "$LOG_DIR/gmputty-build.log" >&2
            return 1
        }
    ssh_version=$("$PREFIX/bin/ssh" -V 2>&1) || {
        printf 'The staged OpenSSH client could not run; see %s/openssh-build-install.log.\n' "$LOG_DIR" >&2
        return 1
    }
    sshd_version=$("$PREFIX/sbin/sshd" -V 2>&1) || {
        printf 'The staged OpenSSH server could not run; see %s/openssh-build-install.log.\n' "$LOG_DIR" >&2
        return 1
    }
    [[ "$ssh_version" == *OpenSSH_10.6p2* && "$sshd_version" == *OpenSSH_10.6p2* ]] || {
        printf 'Staged version check failed. ssh: %s; sshd: %s\n' "$ssh_version" "$sshd_version" >&2
        return 1
    }
    printf 'PASS: staged ssh and sshd both report OpenSSH 10.6p2. / 已验证暂存的 ssh 与 sshd 均为 OpenSSH 10.6p2。\n'
    printf 'System PATH and native sshd are unchanged; option 4 switches only the SSH daemon. / 系统 PATH 与原 sshd 未更改；选项 4 才切换 SSH 服务端。\n'
    printf 'Build complete. OpenSSH prefix: %s\n' "$PREFIX"
    printf 'gmputty tools: %s/build/{plink,puttygen}; GUI: %s\n' \
        "$PUTTY_DIR" "$([[ -x "$PUTTY_DIR/build/puttyapp" ]] && printf '%s' "$PUTTY_DIR/build/puttyapp" || printf 'not built (GTK 3 unavailable)')"
}

install_gmputty_locally() {
    local bindir target answer
    if [[ ! -x "$PUTTY_DIR/build/plink" || ! -x "$PUTTY_DIR/build/puttygen" ]]; then
        printf 'Building pinned GMPutty from the bundled source archive.\n'
        clone_or_verify || return 1
        cmake -S "$PUTTY_DIR" -B "$PUTTY_DIR/build" \
            -DCMAKE_BUILD_TYPE=Release \
            -DPUTTY_GTK_VERSION="$(pkg-config --exists gtk+-3.0 2>/dev/null && printf 3 || printf NONE)" \
            >"$LOG_DIR/gmputty-configure.log" 2>&1 || {
                tail -n 40 "$LOG_DIR/gmputty-configure.log" >&2
                return 1
            }
        local -a app_targets=(plink puttygen)
        pkg-config --exists gtk+-3.0 2>/dev/null && app_targets+=(puttyapp)
        cmake --build "$PUTTY_DIR/build" -j"$(build_jobs)" --target "${app_targets[@]}" \
            >"$LOG_DIR/gmputty-build.log" 2>&1 || {
                tail -n 60 "$LOG_DIR/gmputty-build.log" >&2
                return 1
            }
    fi
    bindir="$HOME/.local/bin"
    if ((EUID == 0)); then
        read -r -p 'Install for all users under /usr/local/bin? [y/N] ' answer
        if [[ "$answer" == [yY] || "$answer" == [yY][eE][sS] ]]; then
            bindir=/usr/local/bin
        fi
    fi
    mkdir -p "$bindir"
    for target in plink puttygen; do
        install -m 0755 "$PUTTY_DIR/build/$target" "$bindir/$target"
        "$bindir/$target" -V >/dev/null 2>&1 || "$bindir/$target" --version >/dev/null 2>&1 || {
            printf 'Installed %s but its version self-test failed.\n' "$target" >&2
            return 1
        }
    done
    if [[ -x "$PUTTY_DIR/build/puttyapp" ]]; then
        install -m 0755 "$PUTTY_DIR/build/puttyapp" "$bindir/puttyapp"
        printf 'GMPutty GUI installed to %s/puttyapp; launch it from a graphical desktop session.\n' "$bindir"
    else
        printf 'GMPutty CLI tools installed to %s; GUI was not built because GTK 3 was unavailable.\n' "$bindir"
    fi
    printf 'PASS: installed plink and puttygen version checks.\n'
}

service_state_dir=/var/lib/openssh-smx-deploy
service_state_file="$service_state_dir/state"
smx_unit_name=openssh-smx-10.6p2.service
smx_unit_file="/etc/systemd/system/$smx_unit_name"

verify_smx_listener() {
    local port=$1 pid exe listeners
    pid=$(systemctl show -p MainPID --value "$smx_unit_name" 2>/dev/null || true)
    [[ "$pid" =~ ^[1-9][0-9]*$ && -e "/proc/$pid/exe" ]] || return 1
    exe=$(readlink -f "/proc/$pid/exe" 2>/dev/null || true)
    [[ "$exe" == "$PREFIX/sbin/sshd" ]] || return 1
    listeners=$(ss -H -ltnp "sport = :$port" 2>/dev/null || true)
    [[ "$listeners" == *"pid=$pid,"* ]]
}

restore_service_state() {
    local native_service='' native_enabled='' native_active='' port='' smx_binary=''
    local key value
    [[ -r "$service_state_file" ]] || {
        printf 'No readable saved service state exists at %s.\n' "$service_state_file" >&2
        return 1
    }
    while IFS='=' read -r key value; do
        case "$key" in
            native_service) native_service=$value ;;
            native_enabled) native_enabled=$value ;;
            native_active) native_active=$value ;;
            port) port=$value ;;
            smx_binary) smx_binary=$value ;;
        esac
    done <"$service_state_file"
    [[ "$native_service" =~ ^(ssh|sshd)\.service$ && "$native_enabled" =~ ^(enabled|disabled|static|indirect)$ && "$native_active" == active && "$port" =~ ^[0-9]{1,5}$ && "$smx_binary" == "$PREFIX/sbin/sshd" ]] || {
        printf 'Saved service state is incomplete or does not match this release; refusing blind rollback.\n' >&2
        return 1
    }
    [[ "$(stat -c %u "$service_state_dir")" == 0 && "$(stat -c %a "$service_state_dir")" == 700 && \
       "$(stat -c %u "$service_state_file")" == 0 && "$(stat -c %a "$service_state_file")" == 600 && \
       "$(stat -c %u "$smx_unit_file" 2>/dev/null || printf missing)" == 0 && \
       "$(stat -c %a "$smx_unit_file" 2>/dev/null || printf missing)" == 644 ]] || {
        printf 'Saved state or generated systemd unit permissions changed; refusing rollback.\n' >&2
        return 1
    }
    grep -Fqx "ExecStart=$smx_binary -D -e -f /etc/ssh/sshd_config" "$smx_unit_file" || {
        printf 'The SMx service unit no longer matches the saved release; refusing to remove or stop it.\n' >&2
        return 1
    }
    printf 'Rollback plan: stop %s, restore %s (was %s and %s), verify TCP port %s.\n' \
        "$smx_unit_name" "$native_service" "$native_enabled" "$native_active" "$port"
    if [[ "${1:-interactive}" != automatic ]]; then
        confirm 'Apply this rollback now? Keep the current SSH session open. / 现在执行回滚？请保持当前 SSH 会话打开。' || return 0
    fi

    systemctl disable --now "$smx_unit_name" >/dev/null 2>&1 || true
    if [[ "$native_enabled" == enabled ]]; then
        systemctl enable "$native_service" >/dev/null || return 1
    elif [[ "$native_enabled" == disabled ]]; then
        systemctl disable "$native_service" >/dev/null || return 1
    fi
    systemctl start "$native_service" || {
        printf 'Could not start the original service; attempting to restore the SMx service.\n' >&2
        systemctl enable --now "$smx_unit_name" >/dev/null 2>&1 || true
        return 1
    }
    if ! systemctl is-active --quiet "$native_service" || \
        ! ss -H -ltn "sport = :$port" | grep -q .; then
        printf 'Original service/listener verification failed; attempting to restore the SMx service.\n' >&2
        systemctl stop "$native_service" >/dev/null 2>&1 || true
        systemctl enable --now "$smx_unit_name" >/dev/null 2>&1 || true
        return 1
    fi
    if [[ "${1:-interactive}" != automatic ]] && \
        ! confirm 'Did a fresh independent SSH login succeed on the restored service? / 回滚后新 SSH 会话登录成功了吗？'; then
        printf 'Native listener is back, but independent-login recovery was not confirmed. Starting the saved SMx unit again and preserving rollback state.\n' >&2
        systemctl stop "$native_service" >/dev/null 2>&1 || true
        systemctl enable --now "$smx_unit_name" >/dev/null 2>&1 || true
        return 1
    fi
    systemctl disable "$smx_unit_name" >/dev/null 2>&1 || true
    rm -f -- "$smx_unit_file"
    systemctl daemon-reload
    mv -- "$service_state_file" "$service_state_dir/state.rolled-back.$(date +%Y%m%d%H%M%S)"
    printf 'PASS: %s is active and listening on TCP %s; saved rollback record retained.\n' "$native_service" "$port"
}

switch_to_smx_service() {
    local native_service='' service active enabled port_count port answer unit_tmp path mode
    local -a services=(ssh.service sshd.service)
    local -a ports=()
    ((EUID == 0)) || { printf 'Run as root to switch SSH services.\n' >&2; return 1; }
    if [[ -n "${SSH_CONNECTION:-}" || -n "${SSH_CLIENT:-}" ]]; then
        printf 'Refusing an SSH-service switch from inside an SSH session: stopping sshd can terminate this installer before the replacement starts. Use a local console or out-of-band console.\n' >&2
        return 1
    fi
    command -v systemctl >/dev/null 2>&1 && command -v ss >/dev/null 2>&1 || {
        printf 'This service switch supports systemd hosts with iproute2/ss only.\n' >&2
        return 1
    }
    [[ -x "$PREFIX/sbin/sshd" && -x "$PREFIX/bin/ssh-keygen" && -r /etc/ssh/sshd_config ]] || {
        printf 'Build option 2.1/2.2 first and ensure /etc/ssh/sshd_config exists.\n' >&2
        return 1
    }
    [[ "$SCRIPT_DIR" != *[[:space:]]* ]] || {
        printf 'The release directory path contains whitespace; systemd ExecStart cannot be generated safely. Move the kit to a path without spaces.\n' >&2
        return 1
    }
    [[ -x "$WORK_DIR/openssh-var/empty" ]] || {
        printf 'OpenSSH privilege-separation directory is missing; build the pinned source first.\n' >&2
        return 1
    }
    [[ ! -e "$service_state_file" && ! -e "$smx_unit_file" ]] || {
        printf 'A prior SMx deployment state or unit already exists; inspect it and use option 5 before another switch.\n' >&2
        return 1
    }
    path=$SCRIPT_DIR
    while [[ "$path" != / && -n "$path" ]]; do
        [[ "$(stat -c %u "$path")" == 0 ]] || {
            printf 'Unsafe ownership: %s must be root-owned before service activation.\n' "$path" >&2
            return 1
        }
        local mode
        mode=$(stat -c %a "$path")
        (( (8#$mode & 0022) == 0 )) || {
            printf 'Unsafe permissions: %s is group/world writable.\n' "$path" >&2
            return 1
        }
        path=$(dirname -- "$path")
    done
    for path in "$PREFIX" "$PREFIX/sbin/sshd" "$WORK_DIR/openssh-var/empty"; do
        [[ -e "$path" ]] || continue
        [[ "$(stat -c %u "$path")" == 0 ]] || {
            printf 'Unsafe ownership: %s must be root-owned before service activation.\n' "$path" >&2
            return 1
        }
        mode=$(stat -c %a "$path")
        (( (8#$mode & 0022) == 0 )) || {
            printf 'Unsafe permissions: %s is group/world writable.\n' "$path" >&2
            return 1
        }
    done
    "$PREFIX/sbin/sshd" -t -f /etc/ssh/sshd_config || {
        printf 'The OpenSSH 10.6p2 daemon rejected the current system configuration.\n' >&2
        return 1
    }
    "$PREFIX/sbin/sshd" -T -f /etc/ssh/sshd_config 2>/dev/null | awk '$1 == "port" {print $2}' | sort -nu >"$LOG_DIR/effective-sshd-ports.txt"
    mapfile -t ports <"$LOG_DIR/effective-sshd-ports.txt"
    port_count=${#ports[@]}
    ((port_count == 1)) || {
        printf 'Safe switch requires exactly one effective SSH port; found %s. No service changed.\n' "$port_count" >&2
        return 1
    }
    port=${ports[0]}
    [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((port >= 1 && port <= 65535)) || {
        printf 'Invalid effective SSH port.\n' >&2
        return 1
    }
    for service in ssh.socket sshd.socket; do
        active=$(systemctl is-active "$service" 2>/dev/null || true)
        enabled=$(systemctl is-enabled "$service" 2>/dev/null || true)
        if [[ "$active" == active || "$enabled" == enabled ]]; then
            printf 'Socket activation via %s is %s/%s and is not handled by this switch. No changes made.\n' "$service" "$active" "$enabled" >&2
            return 1
        fi
    done
    for service in "${services[@]}"; do
        active=$(systemctl is-active "$service" 2>/dev/null || true)
        enabled=$(systemctl is-enabled "$service" 2>/dev/null || true)
        if [[ "$active" == active ]]; then
            [[ -z "$native_service" ]] || {
                printf 'Both ssh.service and sshd.service appear active; refusing ambiguous switch.\n' >&2
                return 1
            }
            native_service=$service
        fi
    done
    [[ -n "$native_service" ]] || {
        printf 'No active native ssh.service/sshd.service found; nothing safe to replace.\n' >&2
        return 1
    }
    enabled=$(systemctl is-enabled "$native_service" 2>/dev/null || true)
    [[ "$enabled" =~ ^(enabled|disabled|static|indirect)$ ]] || {
        printf 'Unsupported original service enablement state (%s); no changes made.\n' "$enabled" >&2
        return 1
    }
    printf 'Preflight: native=%s (%s), effective port=%s; firewall/config/host keys remain unchanged.\n' \
        "$native_service" "$enabled" "$port"
    printf 'OpenSSH 10.6p2 will use the existing /etc/ssh/sshd_config and host keys. Keep a second SSH session or console available.\n'
    confirm 'Save rollback state and switch services now? / 保存回滚状态并切换服务？' || return 0

    install -d -o root -g root -m 0700 "$service_state_dir"
    unit_tmp=$(mktemp)
    cat >"$unit_tmp" <<EOF
[Unit]
Description=OpenSSH 10.6p2 SMx support daemon
After=network.target
ConditionPathExists=/etc/ssh/sshd_config

[Service]
Type=simple
ExecStart=$PREFIX/sbin/sshd -D -e -f /etc/ssh/sshd_config
ExecReload=/bin/kill -HUP \$MAINPID
KillMode=process
Restart=on-failure
RestartSec=2
RuntimeDirectory=sshd-smx
RuntimeDirectoryMode=0755

[Install]
WantedBy=multi-user.target
EOF
    cat >"$service_state_file" <<EOF
native_service=$native_service
native_enabled=$enabled
native_active=active
port=$port
smx_binary=$PREFIX/sbin/sshd
EOF
    chown root:root "$service_state_file" "$unit_tmp"
    chmod 0600 "$service_state_file"
    chmod 0644 "$unit_tmp"
    install -o root -g root -m 0644 "$unit_tmp" "$smx_unit_file"
    rm -f -- "$unit_tmp"
    systemctl daemon-reload
    if ! systemctl stop "$native_service" || \
        { [[ "$enabled" != enabled ]] || systemctl disable "$native_service"; } || \
        ! systemctl enable --now "$smx_unit_name"; then
        printf 'Switch failed; running automatic rollback.\n' >&2
        restore_service_state automatic || printf 'Automatic rollback needs manual attention; state retained at %s.\n' "$service_state_file" >&2
        return 1
    fi
    if ! systemctl is-active --quiet "$smx_unit_name" || ! verify_smx_listener "$port"; then
        printf 'SMx service/listener verification failed; running automatic rollback.\n' >&2
        restore_service_state automatic || printf 'Automatic rollback needs manual attention; state retained at %s.\n' "$service_state_file" >&2
        return 1
    fi
    printf 'OpenSSH 10.6p2 is active and listening on TCP %s. Test a fresh independent SSH login now.\n' "$port"
    if ! confirm 'Did the independent SSH login succeed? / 独立 SSH 新会话登录成功了吗？'; then
        printf 'Independent login not confirmed; restoring the previous SSH service.\n' >&2
        restore_service_state automatic || printf 'Automatic rollback needs manual attention; state retained at %s.\n' "$service_state_file" >&2
        return 1
    fi
    printf 'PASS: native service state is saved for option 5 rollback; no firewall or SSH configuration was changed.\n'
}

run_unit_tests() {
    [[ -x "$PREFIX/sbin/sshd" && -x "$PUTTY_DIR/build/testcrypt" ]] || {
        printf 'Build both projects first.\n' >&2
        return 1
    }
    (cd "$OPENSSH_DIR" && make regress/unittests/kex/test_kex && ./regress/unittests/kex/test_kex)
    (cd "$PUTTY_DIR" && PUTTY_TESTCRYPT="$PUTTY_DIR/build/testcrypt" python3 test/cryptsuite.py)
}

loopback_test() {
    local port answer host_fp server_pid='' run_dir user_name bind_line rekeys
    local sshd="$PREFIX/sbin/sshd"
    local plink="$PUTTY_DIR/build/plink"
    local puttygen="$PUTTY_DIR/build/puttygen"
    local keygen="$PREFIX/bin/ssh-keygen"
    [[ -x "$sshd" && -x "$plink" && -x "$puttygen" && -x "$keygen" ]] || {
        printf 'Build both projects first.\n' >&2
        return 1
    }
    ((EUID == 0)) || {
        printf 'The isolated sshd loopback test requires root to exercise OpenSSH privilege separation. Build and unit tests do not.\n' >&2
        return 1
    }
    command -v ss >/dev/null 2>&1 || {
        printf 'The `ss` utility is required to verify the listener is loopback-only.\n' >&2
        return 1
    }
    read -r -p 'Temporary loopback port / 临时回环端口 [22222]: ' port
    port=${port:-22222}
    [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((port >= 1024 && port <= 65535)) || {
        printf 'Port must be an integer from 1024 through 65535.\n' >&2
        return 1
    }
    if ss -H -ltn "sport = :$port" | grep -q .; then
        printf 'Port %s is already listening; no process was changed. Choose another port.\n' "$port" >&2
        return 1
    fi
    printf 'The test will bind a temporary OpenSSH server only to 127.0.0.1:%s.\n' "$port"
    printf 'It creates temporary SM2 keys, performs public-key login, and transfers 1 MiB while forcing rekeys.\n'
    confirm 'Start this local-only test?' || return 0
    user_name=$(id -un)
    run_dir=$(mktemp -d "$WORK_DIR/loopback.XXXXXX")
    chmod 700 "$run_dir"
    cleanup_loopback() {
        if [[ -n "${server_pid:-}" ]]; then
            kill "$server_pid" 2>/dev/null || true
            wait "$server_pid" 2>/dev/null || true
        fi
        if [[ -n "${run_dir:-}" && -d "$run_dir" ]]; then
            rm -rf -- "$run_dir"
        fi
    }
    trap cleanup_loopback EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP
    mkdir -p "$WORK_DIR/openssh-var/empty"
    chmod 755 "$WORK_DIR/openssh-var/empty"
    "$keygen" -q -t sm2 -N '' -f "$run_dir/host_sm2"
    "$puttygen" -q -t sm2 -o "$run_dir/client.ppk" -C 'isolated-loopback-test'
    "$puttygen" "$run_dir/client.ppk" -O public-openssh -o "$run_dir/authorized_keys"
    chmod 600 "$run_dir/authorized_keys"
    printf '%s\n' \
        "Port $port" \
        'ListenAddress 127.0.0.1' \
        "HostKey $run_dir/host_sm2" \
        "PidFile $run_dir/sshd.pid" \
        "AuthorizedKeysFile $run_dir/authorized_keys" \
        'PubkeyAuthentication yes' 'AuthenticationMethods publickey' \
        'PasswordAuthentication no' 'KbdInteractiveAuthentication no' \
        'PermitRootLogin yes' 'StrictModes no' "AllowUsers $user_name" \
        'KexAlgorithms sm2-sm3' 'Ciphers sm4-ctr' 'MACs hmac-sm3' \
        'HostKeyAlgorithms sm2' 'PubkeyAcceptedAlgorithms sm2' \
        'UseDNS no' 'RekeyLimit 64K' 'LogLevel DEBUG3' \
        >"$run_dir/sshd_config"
    "$sshd" -t -f "$run_dir/sshd_config"
    host_fp=$("$puttygen" "$run_dir/host_sm2" -O fingerprint | sed -n 's/^.*\(SHA256:[^ ]*\).*$/\1/p')
    [[ -n "$host_fp" ]] || { printf 'Could not derive the temporary host-key fingerprint.\n' >&2; return 1; }
    "$sshd" -D -e -f "$run_dir/sshd_config" >"$run_dir/sshd.log" 2>&1 &
    server_pid=$!
    for _ in {1..30}; do
        bind_line=$(ss -H -ltn "sport = :$port" | awk -v p="127.0.0.1:$port" '$4 == p {print $4}')
        [[ "$bind_line" == "127.0.0.1:$port" ]] && break
        kill -0 "$server_pid" 2>/dev/null || break
        sleep 0.2
    done
    [[ "$bind_line" == "127.0.0.1:$port" ]] || {
        printf 'The temporary server did not bind exclusively to 127.0.0.1. It will be stopped.\n' >&2
        cat "$run_dir/sshd.log" >&2
        return 1
    }
    "$plink" -batch -ssh -P "$port" -l "$user_name" -i "$run_dir/client.ppk" \
        -hostkey "$host_fp" 127.0.0.1 true </dev/null >"$run_dir/login.out" 2>"$run_dir/login.err" || {
            cat "$run_dir/login.err" >&2
            cat "$run_dir/sshd.log" >&2
            return 1
        }
    dd if=/dev/zero of="$run_dir/expected.bin" bs=1024 count=1024 status=none
    "$plink" -batch -ssh -P "$port" -l "$user_name" -i "$run_dir/client.ppk" \
        -hostkey "$host_fp" 127.0.0.1 'head -c 1048576 /dev/zero' \
        </dev/null >"$run_dir/received.bin" 2>"$run_dir/transfer.err" || {
            cat "$run_dir/transfer.err" >&2
            cat "$run_dir/sshd.log" >&2
            return 1
        }
    cmp "$run_dir/expected.bin" "$run_dir/received.bin"
    rekeys=$(grep -c 'rekeying out' "$run_dir/sshd.log" || true)
    ((rekeys > 0)) || {
        printf 'Transfer matched but no server rekey was recorded.\n' >&2
        return 1
    }
    printf 'PASS: loopback SM2 public-key login, 1 MiB byte comparison, and %s server rekey event(s).\n' "$rekeys"
    cleanup_loopback
    trap - EXIT INT TERM HUP
}

standard_compat_test() {
    local patched_port stock_port run_dir user_name bind_line patched_pid='' stock_pid='' port
    local patched_sshd="$PREFIX/sbin/sshd" patched_ssh="$PREFIX/bin/ssh"
    local stock_sshd=/usr/sbin/sshd stock_ssh
    local keygen="$PREFIX/bin/ssh-keygen"
    local -a common_opts
    [[ -x "$patched_sshd" && -x "$patched_ssh" && -x "$keygen" ]] || {
        printf 'Build the patched OpenSSH tools first.\n' >&2
        return 1
    }
    [[ -x "$stock_sshd" ]] || {
        printf 'The system OpenSSH server /usr/sbin/sshd is unavailable.\n' >&2
        return 1
    }
    stock_ssh=$(command -v ssh) || {
        printf 'The system OpenSSH client is unavailable.\n' >&2
        return 1
    }
    ((EUID == 0)) || {
        printf 'This isolated two-server test requires root for privilege separation.\n' >&2
        return 1
    }
    command -v ss >/dev/null 2>&1 || {
        printf 'The `ss` utility is required to verify loopback-only listeners.\n' >&2
        return 1
    }
    read -r -p 'Patched-server loopback port / 补丁服务端回环端口 [22223]: ' patched_port
    patched_port=${patched_port:-22223}
    read -r -p 'Stock-server loopback port / 原版服务端回环端口 [22224]: ' stock_port
    stock_port=${stock_port:-22224}
    for port in "$patched_port" "$stock_port"; do
        [[ "$port" =~ ^[0-9]{1,5}$ ]] && ((port >= 1024 && port <= 65535)) || {
            printf 'Ports must be integers from 1024 through 65535.\n' >&2
            return 1
        }
        if ss -H -ltn "sport = :$port" | grep -q .; then
            printf 'Port %s is already listening; no process was changed.\n' "$port" >&2
            return 1
        fi
    done
    [[ "$patched_port" != "$stock_port" ]] || {
        printf 'Choose two different ports.\n' >&2
        return 1
    }
    printf 'This starts two temporary sshd processes bound only to 127.0.0.1.\n'
    printf 'The system sshd service and its configuration are not changed.\n'
    confirm 'Test stock-client to patched-server and patched-client to stock-server?' || return 0

    user_name=$(id -un)
    run_dir=$(mktemp -d "$WORK_DIR/standard-compat.XXXXXX")
    chmod 700 "$run_dir"
    cleanup_standard_compat() {
        if [[ -n "${patched_pid:-}" ]]; then
            kill "$patched_pid" 2>/dev/null || true
            wait "$patched_pid" 2>/dev/null || true
        fi
        if [[ -n "${stock_pid:-}" ]]; then
            kill "$stock_pid" 2>/dev/null || true
            wait "$stock_pid" 2>/dev/null || true
        fi
        if [[ -n "${run_dir:-}" && -d "$run_dir" ]]; then
            rm -rf -- "$run_dir"
        fi
    }
    trap cleanup_standard_compat EXIT
    trap 'exit 130' INT
    trap 'exit 143' TERM
    trap 'exit 129' HUP

    "$keygen" -q -t ed25519 -N '' -f "$run_dir/host_ed25519"
    "$keygen" -q -t ed25519 -N '' -f "$run_dir/client_ed25519"
    cp "$run_dir/client_ed25519.pub" "$run_dir/authorized_keys"
    chmod 600 "$run_dir/authorized_keys"
    printf '%s\n' \
        "Port $patched_port" 'ListenAddress 127.0.0.1' \
        "HostKey $run_dir/host_ed25519" "PidFile $run_dir/patched.pid" \
        "AuthorizedKeysFile $run_dir/authorized_keys" \
        'PubkeyAuthentication yes' 'AuthenticationMethods publickey' \
        'PasswordAuthentication no' 'KbdInteractiveAuthentication no' \
        'PermitRootLogin yes' 'StrictModes no' "AllowUsers $user_name" \
        'UseDNS no' 'LogLevel DEBUG1' \
        >"$run_dir/patched_sshd_config"
    sed "s/^Port $patched_port$/Port $stock_port/; s#PidFile .*#PidFile $run_dir/stock.pid#" \
        "$run_dir/patched_sshd_config" >"$run_dir/stock_sshd_config"
    if ! "$patched_sshd" -t -f "$run_dir/patched_sshd_config"; then
        printf 'The patched server rejected its temporary configuration.\n' >&2
        return 1
    fi
    if ! "$stock_sshd" -t -f "$run_dir/stock_sshd_config"; then
        printf 'The stock server rejected its temporary configuration.\n' >&2
        return 1
    fi
    "$patched_sshd" -D -e -f "$run_dir/patched_sshd_config" >"$run_dir/patched_sshd.log" 2>&1 &
    patched_pid=$!
    "$stock_sshd" -D -e -f "$run_dir/stock_sshd_config" >"$run_dir/stock_sshd.log" 2>&1 &
    stock_pid=$!
    for _ in {1..30}; do
        bind_line=$(ss -H -ltn "sport = :$patched_port" | awk -v p="127.0.0.1:$patched_port" '$4 == p {print $4}')
        [[ "$bind_line" == "127.0.0.1:$patched_port" ]] && break
        kill -0 "$patched_pid" 2>/dev/null || break
        sleep 0.2
    done
    [[ "$bind_line" == "127.0.0.1:$patched_port" ]] || {
        printf 'The patched test server did not bind exclusively to loopback.\n' >&2
        cat "$run_dir/patched_sshd.log" >&2
        return 1
    }
    for _ in {1..30}; do
        bind_line=$(ss -H -ltn "sport = :$stock_port" | awk -v p="127.0.0.1:$stock_port" '$4 == p {print $4}')
        [[ "$bind_line" == "127.0.0.1:$stock_port" ]] && break
        kill -0 "$stock_pid" 2>/dev/null || break
        sleep 0.2
    done
    [[ "$bind_line" == "127.0.0.1:$stock_port" ]] || {
        printf 'The stock test server did not bind exclusively to loopback.\n' >&2
        cat "$run_dir/stock_sshd.log" >&2
        return 1
    }
    common_opts=(-vv -o BatchMode=yes -o PreferredAuthentications=publickey \
        -o IdentitiesOnly=yes -o StrictHostKeyChecking=no \
        -o UserKnownHostsFile=/dev/null -o KexAlgorithms=curve25519-sha256 \
        -o HostKeyAlgorithms=ssh-ed25519 -o Ciphers=aes128-ctr \
        -o MACs=hmac-sha2-256 -i "$run_dir/client_ed25519")
    "$stock_ssh" "${common_opts[@]}" -p "$patched_port" \
        "$user_name@127.0.0.1" true </dev/null >"$run_dir/stock-client-login.log" 2>&1 || {
            cat "$run_dir/stock-client-login.log" >&2
            cat "$run_dir/patched_sshd.log" >&2
            return 1
        }
    "$patched_ssh" "${common_opts[@]}" -p "$stock_port" \
        "$user_name@127.0.0.1" true </dev/null >"$run_dir/patched-client-login.log" 2>&1 || {
            cat "$run_dir/patched-client-login.log" >&2
            cat "$run_dir/stock_sshd.log" >&2
            return 1
        }
    dd if=/dev/urandom of="$run_dir/expected.bin" bs=1024 count=64 status=none
    "$stock_ssh" "${common_opts[@]}" -p "$patched_port" \
        "$user_name@127.0.0.1" "cat > '$run_dir/stock-to-patched.bin'" \
        <"$run_dir/expected.bin" >"$run_dir/stock-transfer.log" 2>&1 || {
            cat "$run_dir/stock-transfer.log" >&2
            return 1
        }
    "$patched_ssh" "${common_opts[@]}" -p "$stock_port" \
        "$user_name@127.0.0.1" "cat > '$run_dir/patched-to-stock.bin'" \
        <"$run_dir/expected.bin" >"$run_dir/patched-transfer.log" 2>&1 || {
            cat "$run_dir/patched-transfer.log" >&2
            return 1
        }
    cmp "$run_dir/expected.bin" "$run_dir/stock-to-patched.bin"
    cmp "$run_dir/expected.bin" "$run_dir/patched-to-stock.bin"
    printf 'Stock client to patched server negotiated:\n'
    grep -E 'kex: algorithm:|kex: host key algorithm:|kex: (server|client)->' "$run_dir/stock-client-login.log" || true
    printf 'Patched client to stock server negotiated:\n'
    grep -E 'kex: algorithm:|kex: host key algorithm:|kex: (server|client)->' "$run_dir/patched-client-login.log" || true
    printf 'PASS: both directions used standard SSH algorithms and both 64 KiB transfers matched.\n'
    cleanup_standard_compat
    trap - EXIT INT TERM HUP
}

main() {
    local choice subchoice
    while true; do
        printf '\nOpenSSH 10.6p2 SMx deployment / OpenSSH 10.6p2 SMx 部署\n'
        printf '1) Check and install build dependencies / 检查并安装构建依赖项\n'
        printf '2) Deploy OpenSSH 10.6p2 / 部署 OpenSSH 10.6p2\n'
        printf '3) Deploy GMPutty application / 部署 GMPutty 应用\n'
        printf '4) Stop local sshd service and enable OpenSSH SMx support / 停用本机 sshd 服务，并启用 OpenSSH SMx support 版本\n'
        printf '5) Roll back local sshd service to the previous version / 回滚本机 sshd 服务至之前版本\n'
        printf '6) Exit / 退出\n'
        read -r -p 'Select / 请选择: ' choice || return 0
        case "$choice" in
            1)
                printf '\n1.1 Check and install locally / 检查并本地安装\n'
                printf '1.2 Check and install online / 检查并在线安装\n'
                read -r -p 'Select 1.1 or 1.2 / 请选择 1.1 或 1.2: ' subchoice || return 0
                case "$subchoice" in
                    1.1)
                        status_check
                        install_dependencies_locally ;;
                    1.2) status_check; install_dependencies ;;
                    *) printf 'Invalid selection / 选择无效。' ;;
                esac
                pause ;;
            2)
                printf '\n2.1 Check and install locally / 检查并本地安装\n'
                printf '2.2 Check and install online / 检查并在线安装\n'
                printf '2.3 Apply SMx support.patch / 应用 SMx support.patch\n'
                read -r -p 'Select 2.1, 2.2, or 2.3 / 请选择 2.1、2.2 或 2.3: ' subchoice || return 0
                case "$subchoice" in
                    2.1)
                        status_check
                        printf 'Using bundled, checksummed source archives; no network fetch is performed. / 使用随包校验过的源码归档，不进行网络拉取。\n'
                        build_sources ;;
                    2.2)
                        status_check
                        install_dependencies && build_sources ;;
                    2.3) clone_or_verify ;;
                    *) printf 'Invalid selection / 选择无效。' ;;
                esac
                pause ;;
            3)
                printf '\n3.1 Check and install locally, then launch/self-test / 检查并本地安装，然后启动/自测\n'
                printf '3.2 Check and install online, then launch/self-test / 检查并在线安装，然后启动/自测\n'
                read -r -p 'Select 3.1 or 3.2 / 请选择 3.1 或 3.2: ' subchoice || return 0
                case "$subchoice" in
                    3.1)
                        status_check
                        printf 'Building/installing from the bundled pinned source archive; no network fetch is performed. / 从随包固定版本源码构建并安装，不进行网络拉取。\n'
                        install_gmputty_locally ;;
                    3.2)
                        status_check
                        install_dependencies && install_gmputty_locally ;;
                    *) printf 'Invalid selection / 选择无效。' ;;
                esac
                pause ;;
            4)
                switch_to_smx_service
                pause ;;
            5)
                restore_service_state
                pause ;;
            6) return 0 ;;
            *) printf 'Invalid selection / 选择无效。\n'; pause ;;
        esac
    done
}

main
