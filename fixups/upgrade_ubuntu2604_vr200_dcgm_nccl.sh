#!/bin/bash
set -euo pipefail
# Packer: EXTRA_PROVISION_SCRIPT=fixups/upgrade_ubuntu2604_vr200_dcgm_nccl.sh
# Direct use: sudo bash fixups/upgrade_ubuntu2604_vr200_dcgm_nccl.sh

[[ $# -eq 0 ]] || { echo "Usage: $0" >&2; exit 1; }
[[ ${EUID} -eq 0 ]] || { echo 'Run as root.' >&2; exit 1; }
TOP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export TOP_DIR
export COMPONENT_DIR="${TOP_DIR}/components" UTILS_DIR="${TOP_DIR}/utils"
export GPU="${GPU:-NVIDIA}" SKU="${SKU:-${GPU_SKU:-VR200}}"
export TARGET_NODE_TYPE="${TARGET_NODE_TYPE:-azure_vm_regular}"
DISTRIBUTION="$(. /etc/os-release; printf '%s%s' "$ID" "$VERSION_ID")"
ARCHITECTURE="$(uname -m)"
export DISTRIBUTION ARCHITECTURE
export DEBIAN_FRONTEND=noninteractive LC_ALL=C NEEDRESTART_MODE=l
[[ "$DISTRIBUTION" == ubuntu26.04 && "$ARCHITECTURE" == aarch64 &&
   "$GPU" == NVIDIA && "$SKU" == VR200 && "$TARGET_NODE_TYPE" == azure_vm_regular ]] || {
    echo 'Requires Ubuntu 26.04 aarch64 NVIDIA VR200 azure_vm_regular.' >&2; exit 1;
}

# Avoid set_properties.sh and the full installers: retain the inherited stack,
# NCCL tests and RDMA SHARP plugin, and update just the selected packages.
COMPONENT_VERSIONS=$(jq -c . "${TOP_DIR}/versions.json")
export COMPONENT_VERSIONS
source "${UTILS_DIR}/utilities.sh"
source "${TOP_DIR}/fixups/vr200_refresh/preserve_settings.sh"
source "${COMPONENT_DIR}/configure_nvidia_repositories.sh"
dcgm_metadata=$(get_component_config dcgm)
nccl_metadata=$(get_component_config nccl)
cuda_metadata=$(get_component_config cuda)
dcgm_version=$(jq -er '.version' <<< "$dcgm_metadata")
nccl_version=$(jq -er '.version' <<< "$nccl_metadata")
cuda_distribution=$(jq -er '.driver.distribution' <<< "$cuda_metadata")
cuda_major=$(jq -er '.driver.version' <<< "$cuda_metadata" | cut -d. -f1)
[[ $(jq -r '.source // "public"' <<< "$nccl_metadata") == public ]] || {
    echo 'This refresh requires NCCL packages from the public CUDA repository.' >&2; exit 1;
}
for package in datacenter-gpu-manager-4-core libnccl2 libnccl-dev; do
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$package") == installed ]] || {
        echo "Requires existing installed package: ${package}" >&2; exit 1;
    }
done
manifest=/opt/azurehpc/component_versions.txt
if [[ -f "$manifest" ]]; then jq -e 'type == "object"' "$manifest" >/dev/null; fi

# Match install_dcgm.sh: pin the complete exact-version dependency chain,
# including newly introduced DCGM modules, rather than only the metapackages.
resolve_exact_version_deps() {
    local version=$1
    shift
    local -a queue=("$@")
    local -A seen=()
    local pkg dep_list
    while (( ${#queue[@]} )); do
        pkg=${queue[0]}
        queue=("${queue[@]:1}")
        [[ -n "${seen[$pkg]:-}" ]] && continue
        seen[$pkg]=1
        dep_list=$(apt-cache show "${pkg}=${version}" 2>/dev/null || true)
        if [[ -z "$dep_list" ]]; then
            echo "ERROR: ${pkg}=${version} is not available from the configured apt repositories" >&2
            return 1
        fi
        echo "${pkg}=${version}"
        mapfile -t -O "${#queue[@]}" queue < <(awk -v ver="$version" '
            /^(Pre-)?Depends:/ {
                sub(/^[^:]*:[ \t]*/, "")
                n = split($0, deps, /[,|]/)
                for (i = 1; i <= n; i++) {
                    d = deps[i]
                    gsub(/^[ \t]+|[ \t]+$/, "", d)
                    if (d ~ /^[^ ]+ \(= [^)]+\)$/) {
                        split(d, parts, / \(= /)
                        sub(/\)$/, "", parts[2])
                        sub(/:.*$/, "", parts[1])
                        if (parts[2] == ver) print parts[1]
                    }
                }
            }' <<< "$dep_list" | sort -u)
    done
}

export VR200_STATE_DIR
VR200_STATE_DIR=$(mktemp -d /var/tmp/vr200-dcgm-nccl-refresh.XXXXXX)
report_dir="/var/tmp/azhpc-image-evidence/${IMAGE_EVIDENCE_RUN_NAME:-vr200-refresh}/dcgm-nccl-upgrade"
install -d -m 0700 "$report_dir"
settings_saved=false
cleanup() {
    local rc=$?
    trap - EXIT
    set +e
    if [[ "$settings_saved" == true ]]; then restore_image_settings || rc=1; fi
    if [[ $rc -eq 0 ]]; then rm -rf -- "$VR200_STATE_DIR"; else
        echo "ERROR: DCGM/NCCL refresh failed; state: ${VR200_STATE_DIR}; reports: ${report_dir}. Package changes are not rolled back." >&2
    fi
    exit "$rc"
}
trap cleanup EXIT
snapshot_image_settings
settings_saved=true
dpkg-query -W -f='${binary:Package}\t${Version}\n' | sort > "${report_dir}/packages-before.tsv"

# Refresh only the filtered public source. Older images' Include lists may not
# expose new DCGM subpackages (for example cuda13-ubergemm2 in DCGM 4.8).
configure_cuda_online_repo "$cuda_distribution" sbsa dcgm_nccl
dcgm_packages=$(resolve_exact_version_deps "$dcgm_version" \
    "datacenter-gpu-manager-4-cuda${cuda_major}" datacenter-gpu-manager-4-core \
    datacenter-gpu-manager-4-proprietary "datacenter-gpu-manager-4-proprietary-cuda${cuda_major}" \
    datacenter-gpu-manager-4-multinode "datacenter-gpu-manager-4-multinode-cuda${cuda_major}")
mapfile -t package_args <<< "$dcgm_packages"
package_args+=("libnccl2=${nccl_version}" "libnccl-dev=${nccl_version}")
target_packages=()
for spec in "${package_args[@]}"; do target_packages+=("${spec%%=*}"); done
prepare_image_settings "${target_packages[@]}"

apt_options=(-o DPkg::Lock::Timeout=600 -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
install_args=(install -y --no-remove --no-install-recommends "${package_args[@]}")
apt-get "${apt_options[@]}" --simulate "${install_args[@]}" 2>&1 | tee "${report_dir}/plan.log"
while read -r action package _; do
    [[ "$action" == Inst || "$action" == Remv ]] || continue
    allowed=false
    for target in "${target_packages[@]}"; do [[ "${package%%:*}" != "$target" ]] || allowed=true; done
    if [[ "$action" == Remv || "$allowed" != true ]]; then
        echo "ERROR: DCGM/NCCL refresh would ${action} unrelated/conflicting package ${package}." >&2; exit 1
    fi
done < "${report_dir}/plan.log"

echo "##[section]VR200 in-place refresh: DCGM ${dcgm_version}, NCCL ${nccl_version}"
apt-get "${apt_options[@]}" "${install_args[@]}" 2>&1 | tee "${report_dir}/install.log"
for spec in "${package_args[@]}"; do
    package=${spec%%=*}
    [[ $(dpkg-query -W -f='${db:Status-Status}' "$package") == installed &&
       $(dpkg-query -W -f='${Version}' "$package") == "${spec#*=}" ]] || {
        echo "ERROR: expected installed ${spec}." >&2; exit 1;
    }
done
apt-get check
ldconfig
restore_image_settings
settings_saved=false
systemctl daemon-reload
systemctl restart nvidia-dcgm
systemctl is-active --quiet nvidia-dcgm
write_component_version DCGM "$dcgm_version"
write_component_version NCCL "${nccl_version%%+cuda*}"
dpkg-query -W -f='${binary:Package}\t${Version}\n' | sort > "${report_dir}/packages-after.tsv"
echo '##[section]DCGM/NCCL upgraded in place. Validate DCGM and IB/NVLink NCCL on the target GPUs.'
