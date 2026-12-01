#!/bin/bash
set -euo pipefail
# Packer: EXTRA_PROVISION_SCRIPT=fixups/upgrade_ubuntu2604_vr200_topology.sh
# Direct use: sudo bash fixups/upgrade_ubuntu2604_vr200_topology.sh

[[ $# -eq 0 ]] || { echo "Usage: $0" >&2; exit 1; }
[[ ${EUID} -eq 0 ]] || { echo 'Run as root.' >&2; exit 1; }
TOP_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DISTRIBUTION="$(. /etc/os-release; printf '%s%s' "$ID" "$VERSION_ID")"
ARCHITECTURE="$(uname -m)"
GPU="${GPU:-NVIDIA}"
SKU="${SKU:-${GPU_SKU:-VR200}}"
TARGET_NODE_TYPE="${TARGET_NODE_TYPE:-azure_vm_regular}"
[[ "$DISTRIBUTION" == ubuntu26.04 && "$ARCHITECTURE" == aarch64 &&
   "$GPU" == NVIDIA && "$SKU" == VR200 && "$TARGET_NODE_TYPE" == azure_vm_regular ]] || {
    echo 'Requires Ubuntu 26.04 aarch64 NVIDIA VR200 azure_vm_regular.' >&2; exit 1;
}
[[ -s "${TOP_DIR}/topology/ndv7-topo.xml" &&
   -s "${TOP_DIR}/components/customizations/ndv7.sh" ]]

echo '##[section]VR200 in-place refresh: full NCCL topology only'
# Update both the active XML and boot customization so reboot retains this topology.
install -D -m 0644 "${TOP_DIR}/topology/ndv7-topo.xml" /opt/microsoft/ndv7-topo.xml
install -D -m 0755 "${TOP_DIR}/components/customizations/ndv7.sh" \
    /opt/azurehpc/customizations/ndv7.sh
install -d /opt/microsoft/ndv7
ln -sfn /opt/microsoft/ndv7-topo.xml /opt/microsoft/ndv7/topo.xml

# Retain unrelated NCCL settings while selecting the new topology for future jobs.
if [[ -f /etc/nccl.conf ]] && grep -qE '^[[:space:]]*NCCL_TOPO_FILE[[:space:]]*=' /etc/nccl.conf; then
    sed -i 's|^[[:space:]]*NCCL_TOPO_FILE[[:space:]]*=.*|NCCL_TOPO_FILE=/opt/microsoft/ndv7/topo.xml|' /etc/nccl.conf
else
    printf '\nNCCL_TOPO_FILE=/opt/microsoft/ndv7/topo.xml\n' >> /etc/nccl.conf
fi
chmod 0644 /etc/nccl.conf
cmp "${TOP_DIR}/topology/ndv7-topo.xml" /opt/microsoft/ndv7/topo.xml
cmp "${TOP_DIR}/components/customizations/ndv7.sh" /opt/azurehpc/customizations/ndv7.sh
echo '##[section]NCCL topology refreshed; new NCCL jobs use it without reboot.'
