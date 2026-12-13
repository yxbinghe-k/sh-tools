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

pause() {
    printf '\nPress Enter to return to the menu.'
    read -r _ || true
}

confirm() {
    local answer
    read -r -p "$1 [y/N] " answer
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

install_dependencies() {
    local manager sudo_cmd=() apt_plan package_log plan_rc candidate pkg
    local apt_versions=() apt_policy_packages=() apt_holds_before=() apt_holds_after=() apt_holds_restore=()
    manager=$(detect_pkg_manager)
    case "$manager" in
        apt)
            printf 'APT packages: build-essential autoconf automake libtool pkg-config libssl-dev zlib1g-dev cmake python3 git iproute2\n'
            ;;
        dnf|yum)
            printf 'DNF/YUM packages: gcc make autoconf automake libtool pkgconf-pkg-config openssl-devel zlib-devel cmake python3 git iproute\n'
            ;;
        zypper)
            printf 'Zypper packages: gcc make autoconf automake libtool pkg-config libopenssl-devel zlib-devel cmake python3 git iproute2\n'
            ;;
        pacman)
            printf 'Pacman packages: base-devel autoconf automake libtool pkgconf openssl zlib cmake python git iproute2\n'
            ;;
        *)
            printf 'Unsupported package manager. Install a C toolchain, Autoconf/Automake, OpenSSL and zlib development files, CMake, Python 3, Git, and iproute2 manually.\n' >&2
            return 1
            ;;
    esac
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
                libssl-dev zlib1g-dev cmake python3 git iproute2 \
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
                zlib1g-dev cmake python3 git iproute2 "${apt_versions[@]}" >"$apt_plan" 2>&1; then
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
            cat "$apt_plan"
            confirm 'Apply the displayed APT dependency and upgrade plan?' || return 0
            plan_rc=0
            "${sudo_cmd[@]}" apt-get install -y --allow-change-held-packages --no-install-recommends \
                build-essential autoconf automake libtool pkg-config libssl-dev \
                zlib1g-dev cmake python3 git iproute2 "${apt_versions[@]}" \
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
                openssl-devel zlib-devel cmake python3 git iproute \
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
                openssl-devel zlib-devel cmake python3 git iproute \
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
                openssl-devel zlib-devel cmake python3 git iproute \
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
                openssl-devel zlib-devel cmake python3 git iproute \
                >"$LOG_DIR/yum-install.log" 2>&1; then
                tail -n 60 "$LOG_DIR/yum-install.log" >&2
                printf 'YUM installation failed. Review: %s\n' "$LOG_DIR/yum-install.log" >&2
                return 1
            fi
            tail -n 30 "$LOG_DIR/yum-install.log"
            ;;
        zypper)
            confirm 'Install these build dependencies?' || return 0
            "${sudo_cmd[@]}" zypper --non-interactive install gcc make autoconf automake libtool pkg-config libopenssl-devel zlib-devel cmake python3 git iproute2
            ;;
        pacman)
            confirm 'Install these build dependencies?' || return 0
            "${sudo_cmd[@]}" pacman -Sy --needed --noconfirm base-devel autoconf automake libtool pkgconf openssl zlib cmake python git iproute2
            ;;
    esac
}

clone_or_verify() {
    mkdir -p "$WORK_DIR" "$LOG_DIR"
    if [[ ! -d "$OPENSSH_DIR/.git" ]]; then
        git clone --depth 1 --branch "$OPENSSH_TAG" \
            https://github.com/openssh/openssh-portable.git "$OPENSSH_DIR"
    fi
    if [[ ! -d "$PUTTY_DIR/.git" ]]; then
        git clone https://github.com/yxbinghe-k/gmputty.git "$PUTTY_DIR"
    fi
    git -C "$PUTTY_DIR" fetch --depth 1 origin "$PUTTY_COMMIT"
    git -C "$PUTTY_DIR" checkout --detach "$PUTTY_COMMIT"
    local got
    got=$(git -C "$OPENSSH_DIR" rev-parse HEAD)
    [[ "$got" == "$OPENSSH_COMMIT" ]] || {
        printf 'OpenSSH source pin mismatch: expected %s, got %s\n' "$OPENSSH_COMMIT" "$got" >&2
        return 1
    }
    got=$(git -C "$PUTTY_DIR" rev-parse HEAD)
    [[ "$got" == "$PUTTY_COMMIT" ]] || {
        printf 'gmputty source pin mismatch: expected %s, got %s\n' "$PUTTY_COMMIT" "$got" >&2
        return 1
    }
    if git -C "$OPENSSH_DIR" apply --check "$SCRIPT_DIR/patches/openssh-shangmi.patch"; then
        git -C "$OPENSSH_DIR" apply "$SCRIPT_DIR/patches/openssh-shangmi.patch"
    elif ! git -C "$OPENSSH_DIR" apply --reverse --check "$SCRIPT_DIR/patches/openssh-shangmi.patch"; then
        printf 'The bundled upstream patch does not match the pinned OpenSSH source.\n' >&2
        return 1
    fi
    if patch --dry-run -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/gmputty-kap-compat.patch" >/dev/null 2>&1; then
        patch -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/gmputty-kap-compat.patch"
    elif ! patch --dry-run -R -d "$OPENSSH_DIR" -p1 <"$SCRIPT_DIR/patches/gmputty-kap-compat.patch" >/dev/null 2>&1; then
        printf 'The gmputty compatibility delta does not match the patched source.\n' >&2
        return 1
    fi
    printf 'Source revisions and both patches verified.\n'
}

build_sources() {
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
        -DCMAKE_BUILD_TYPE=Release -DPUTTY_GTK_VERSION=NONE \
        >"$LOG_DIR/gmputty-configure.log" 2>&1 || {
            tail -n 40 "$LOG_DIR/gmputty-configure.log" >&2
            return 1
        }
    cmake --build "$PUTTY_DIR/build" -j"$(build_jobs)" \
        --target plink puttygen testcrypt >"$LOG_DIR/gmputty-build.log" 2>&1 || {
            tail -n 60 "$LOG_DIR/gmputty-build.log" >&2
            return 1
        }
    printf 'Build complete. OpenSSH prefix: %s\n' "$PREFIX"
    printf 'gmputty tools: %s/build/{plink,puttygen}\n' "$PUTTY_DIR"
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
    read -r -p 'Temporary loopback port [22222]: ' port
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
    read -r -p 'Patched-server loopback port [22223]: ' patched_port
    patched_port=${patched_port:-22223}
    read -r -p 'Stock-server loopback port [22224]: ' stock_port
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
    local choice
    while true; do
        printf '\nOpenSSH ShangMi SSH interoperability lab\n'
        printf '1) Check build environment\n'
        printf '2) Install build dependencies\n'
        printf '3) Fetch pinned sources and build\n'
        printf '4) Run OpenSSH and gmputty unit tests\n'
        printf '5) Run isolated loopback interoperability/rekey test\n'
        printf '6) Run standard OpenSSH compatibility test\n'
        printf '0) Exit\n'
        read -r -p 'Select: ' choice || return 0
        case "$choice" in
            1) status_check; pause ;;
            2) install_dependencies; pause ;;
            3) build_sources; pause ;;
            4) run_unit_tests; pause ;;
            5) loopback_test; pause ;;
            6) standard_compat_test; pause ;;
            0) return 0 ;;
            *) printf 'Invalid selection.\n'; pause ;;
        esac
    done
}

main
