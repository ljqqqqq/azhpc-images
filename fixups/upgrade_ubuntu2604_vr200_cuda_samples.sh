#!/bin/bash
set -euo pipefail
# Packer: EXTRA_PROVISION_SCRIPT=fixups/upgrade_ubuntu2604_vr200_cuda_samples.sh
# Direct use: sudo bash fixups/upgrade_ubuntu2604_vr200_cuda_samples.sh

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
[[ "$DISTRIBUTION" == ubuntu26.04 && "$ARCHITECTURE" == aarch64 &&
   "$GPU" == NVIDIA && "$SKU" == VR200 && "$TARGET_NODE_TYPE" == azure_vm_regular ]] || {
    echo 'Requires Ubuntu 26.04 aarch64 NVIDIA VR200 azure_vm_regular.' >&2; exit 1;
}

# Avoid set_properties.sh and the full NVIDIA installer: reuse the image's toolkit.
COMPONENT_VERSIONS=$(jq -c . "${TOP_DIR}/versions.json")
export COMPONENT_VERSIONS
source "${UTILS_DIR}/utilities.sh"
metadata=$(get_component_config cuda)
toolkit_version=$(jq -er '.driver.version' <<< "$metadata")
samples_version=$(jq -er '.samples.version' <<< "$metadata")
samples_commit=$(jq -er '.samples.commit' <<< "$metadata")
[[ "$samples_commit" =~ ^[0-9a-f]{40}$ ]] || {
    echo 'Requires a pinned CUDA Samples source commit.' >&2; exit 1;
}
for tool in cmake make g++ wget tar; do
    command -v "$tool" >/dev/null || { echo "Missing build tool: $tool" >&2; exit 1; }
done
[[ -x /usr/local/cuda/bin/nvcc ]] || { echo 'Missing existing CUDA toolkit.' >&2; exit 1; }
installed_toolkit=$(/usr/local/cuda/bin/nvcc --version | sed -nE 's/.*release ([0-9]+\.[0-9]+),.*/\1/p')
[[ "$installed_toolkit" == "$toolkit_version" ]] || {
    echo "Requires active CUDA Toolkit ${toolkit_version}; found ${installed_toolkit:-unknown}." >&2; exit 1;
}
manifest=/opt/azurehpc/component_versions.txt
if [[ -f "$manifest" ]]; then jq -e 'type == "object"' "$manifest" >/dev/null; fi

build_dir=$(mktemp -d /tmp/cuda-samples-refresh.XXXXXX)
trap 'rm -rf -- "$build_dir"' EXIT
cd "$build_dir"

echo "##[section]VR200 in-place refresh: CUDA Samples ${samples_version} only"
bash "${COMPONENT_DIR}/install_cuda_samples.sh"
samples_dir="/usr/local/cuda-${toolkit_version}/samples"
for sample in deviceQuery segmentationTreeThrust radixSortThrust; do
    [[ -x "${samples_dir}/${sample}" ]] || { echo "Missing CUDA sample: ${sample}" >&2; exit 1; }
done
for asset in test ref_00 ref_09; do
    [[ -s "${samples_dir}/${asset}.ppm" ]] || { echo "Missing CUDA sample data: ${asset}.ppm" >&2; exit 1; }
done
jq -e --arg version "$samples_version" --arg commit "$samples_commit" \
    '.CUDA_SAMPLES == $version and .CUDA_SAMPLES_REPO_COMMIT == $commit and
     .CUDA_SAMPLES_REPO_REF == ("v" + $version)' "$manifest" >/dev/null
echo '##[section]CUDA Samples upgraded in place; no reboot required.'
