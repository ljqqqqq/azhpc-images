#!/bin/bash
# In-place refresh fix-up for the 2026-12-14 CVE scan of VR200 Ubuntu 26.04.
# Upgrade installed non-ESM packages and verify their minimum fixed versions.
# Scope: 62 packages from hpc-image-validation-670c40-rg, 20 non-ESM findings.
# Versions checked against Ubuntu's resolute-security arm64 package indexes:
# https://ports.ubuntu.com/ubuntu-ports/dists/resolute-security/main/binary-arm64/Packages.xz
# https://ports.ubuntu.com/ubuntu-ports/dists/resolute-security/universe/binary-arm64/Packages.xz
# Ubuntu Pro ESM findings (python3-pip, environment-modules) are excluded.
#
# Usage (Packer): EXTRA_PROVISION_SCRIPT=utils/fix_ubuntu2604_cves_20261214.sh
#                 SKIP_PREREQUISITES=true REFRESH_MODE=true
set -euo pipefail

. /etc/os-release
if [[ "${ID}" != ubuntu ]]; then
    echo "This fix-up applies to Ubuntu only (detected ${ID} ${VERSION_ID}); nothing to do."
    exit 0
fi
[[ "${VERSION_ID}" == 26.04 && "$(dpkg --print-architecture)" == arm64 ]] || {
    echo 'ERROR: this scan-specific fix-up requires Ubuntu 26.04 arm64.' >&2; exit 1;
}
[[ ${EUID} -eq 0 ]] || { echo 'Run as root.' >&2; exit 1; }

export DEBIAN_FRONTEND=noninteractive LC_ALL=C NEEDRESTART_MODE=l
APT_OPTS=(-o DPkg::Lock::Timeout=600 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)

is_installed() { [[ "$(dpkg-query -W -f='${db:Status-Status}' "$1" 2>/dev/null || true)" == installed ]]; }
current_version() { dpkg-query -W -f='${Version}' "$1" 2>/dev/null || echo none; }

declare -A FIXED_VERSIONS=()
INSTALLED_PACKAGES=()
UPGRADE_PACKAGES=()
while read -r pkg fixed; do
    FIXED_VERSIONS["$pkg"]="$fixed"
    if is_installed "$pkg"; then
        INSTALLED_PACKAGES+=("$pkg")
        version=$(current_version "$pkg")
        echo "${pkg} before: ${version} (fixed: ${fixed})"
        if dpkg --compare-versions "$version" lt "$fixed"; then
            UPGRADE_PACKAGES+=("$pkg")
        fi
    fi
done <<'EOF'
rsync 3.5.2+ds1-2ubuntu0.26.04.1
rsyslog 8.2512.0-1ubuntu4.3
libsqlite3-0 3.46.1-9ubuntu0.5
libevent-core-2.1-7t64 2.1.12-stable-10ubuntu0.3
libsasl2-modules-db 2.1.28+dfsg1-9ubuntu3.1
libsasl2-2 2.1.28+dfsg1-9ubuntu3.1
libsasl2-modules 2.1.28+dfsg1-9ubuntu3.1
libslang2 2.3.3-5ubuntu0.1
jq 1.8.1-4ubuntu2.1
libjq1 1.8.1-4ubuntu2.1
git 1:2.53.0-1ubuntu1.2
git-man 1:2.53.0-1ubuntu1.2
libgpgme45 2.0.1-2ubuntu0.1
util-linux 2.41.3-3ubuntu2.4
libuuid1 2.41.3-3ubuntu2.4
eject 2.41.3-3ubuntu2.4
libblkid1 2.41.3-3ubuntu2.4
fdisk 2.41.3-3ubuntu2.4
libmount-dev 2.41.3-3ubuntu2.4
liblastlog2-2 2.41.3-3ubuntu2.4
uuid-runtime 2.41.3-3ubuntu2.4
uuid-dev 2.41.3-3ubuntu2.4
util-linux-extra 2.41.3-3ubuntu2.4
mount 2.41.3-3ubuntu2.4
libsmartcols1 2.41.3-3ubuntu2.4
libblkid-dev 2.41.3-3ubuntu2.4
libfdisk1 2.41.3-3ubuntu2.4
libmount1 2.41.3-3ubuntu2.4
bsdextrautils 2.41.3-3ubuntu2.4
bsdutils 1:2.41.3-3ubuntu2.4
openssl 3.5.5-1ubuntu3.8
libssl-dev 3.5.5-1ubuntu3.8
openssl-provider-legacy 3.5.5-1ubuntu3.8
libssl3t64 3.5.5-1ubuntu3.8
libwbclient0 2:4.23.6+dfsg-1ubuntu2.4
libtalloc2 2:2.4.3+samba4.23.6+dfsg-1ubuntu2.4
perl-modules-5.40 5.40.1-7ubuntu0.5
libperl5.40 5.40.1-7ubuntu0.5
perl-base 5.40.1-7ubuntu0.5
perl 5.40.1-7ubuntu0.5
libicu78 78.2-2ubuntu1.1
libexpat1 2.7.4-1ubuntu0.5
libexpat1-dev 2.7.4-1ubuntu0.5
passwd 1:4.17.4-2ubuntu3.1
login.defs 1:4.17.4-2ubuntu3.1
open-iscsi 2.1.11-3ubuntu3.2
libopeniscsiusr 2.1.11-3ubuntu3.2
parted 3.6-6ubuntu0.1
libparted2t64 3.6-6ubuntu0.1
libc-gconv-modules-extra 2.43-2ubuntu2.8
libc-dev-bin 2.43-2ubuntu2.8
libc-bin 2.43-2ubuntu2.8
libc6-dev 2.43-2ubuntu2.8
locales 2.43-2ubuntu2.8
libc6 2.43-2ubuntu2.8
dbus 1.16.2-2ubuntu4.1
dbus-system-bus-common 1.16.2-2ubuntu4.1
dbus-daemon 1.16.2-2ubuntu4.1
dbus-session-bus-common 1.16.2-2ubuntu4.1
dbus-bin 1.16.2-2ubuntu4.1
dbus-user-session 1.16.2-2ubuntu4.1
libdbus-1-3 1.16.2-2ubuntu4.1
EOF

if [[ ${#INSTALLED_PACKAGES[@]} -eq 0 ]]; then
    echo 'No non-ESM packages from the CVE scan are installed; nothing to do.'
    exit 0
fi
if [[ ${#UPGRADE_PACKAGES[@]} -eq 0 ]]; then
    echo 'All installed non-ESM packages from the CVE scan already meet their fixed versions.'
    exit 0
fi

# Keep the existing HPC package holds and repository configuration.
# Tolerate third-party repository update errors; final version checks decide success.
apt-get "${APT_OPTS[@]}" update || echo 'WARNING: apt-get update reported errors; continuing'
apt-cache policy "${UPGRADE_PACKAGES[@]}"
apt-get "${APT_OPTS[@]}" install -y --only-upgrade --no-remove --no-install-recommends "${UPGRADE_PACKAGES[@]}"

failed=0
for pkg in "${INSTALLED_PACKAGES[@]}"; do
    version=$(current_version "$pkg")
    fixed=${FIXED_VERSIONS[$pkg]}
    echo "${pkg} after: ${version} (fixed: ${fixed})"
    if ! dpkg --compare-versions "$version" ge "$fixed"; then
        echo "ERROR: ${pkg} ${version} is older than fixed version ${fixed}" >&2
        failed=1
    fi
done
[[ ${failed} -eq 0 ]] || exit 1

apt-get "${APT_OPTS[@]}" check
echo 'Non-ESM CVE fix-up complete: all installed listed packages meet their minimum fixed versions.'
