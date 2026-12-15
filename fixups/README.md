# Ubuntu 26.04 VR200 NVIDIA driver in-place refresh

`upgrade_ubuntu2604_vr200.sh` now updates only NVIDIA driver packages on an
existing Ubuntu 26.04 arm64 VR200 HPC image (`TARGET_NODE_TYPE=azure_vm_regular`).
The driver version, private repository filename and SHA256 come from the VR200
NVIDIA entry in `versions.json` (currently `620.70.10-1ubuntu1`).

The script does not run the full `install_nvidiagpudriver.sh`, which also installs
CUDA, CUDA samples, GDRCopy and standalone IMEX. DOCA/OFED, NCCL, nvbandwidth,
HPC-X, DCGM, NVSHMEM, the OS/kernel, SKU customizations and GRUB arguments are
not refreshed by this entry point. `libnvidia-imex1` is updated as a versioned
driver library; `nvidia-imex-direct` and its service configuration are retained.

## Execution

1. Check the platform, the private driver repository checksum and running-kernel
   headers. Only the driver DEB is required in `internal_bits/`; the other private
   component archives and an HPC-X module are not required.
2. Save the package inventory, original holds and `policy-rc.d`. Release only
   driver-package holds and temporarily suppress maintainer-script service starts.
3. Import the new NVIDIA local repository and keyring, removing superseded NVIDIA
   repository registrations. CUDA and public repository configuration are retained.
4. Simulate the exact-version driver installation with `--no-remove` and
   `--no-install-recommends`. Reject plans that remove a package or install/upgrade
   anything outside the explicit driver package list.
5. Install the driver packages, restore holds and `policy-rc.d`, then refresh
   the linker cache and initramfs.
6. Check the driver package versions, NVIDIA DKMS installation for the running
   kernel, on-disk module version and APT/dpkg health. Update only the NVIDIA
   component record and save the final package inventory.

Reports are written under
`/var/tmp/azhpc-image-evidence/<image-version>/upgrade/`, including
`nvidia-repository.log`, `nvidia-plan.log`, `nvidia.log`, `verify-versions.log`
and before/after package inventories. The script does not reboot or replace
loaded modules; run GPU/RDMA runtime validation after reboot. On failure, temporary
holds and service policy are restored, but completed package changes are not
rolled back. Rebuild a failed image from the base image.

## Packer

Keep the existing extra-provision-script path:

```text
REFRESH_MODE=true
REFRESH_BASE_IMAGE_ID=<previous HPC SIG image version resource ID>
SKIP_PREREQUISITES=true
EXTRA_PROVISION_SCRIPT=fixups/upgrade_ubuntu2604_vr200.sh
```

`SKIP_PREREQUISITES=true` retains the inherited OS/kernel and avoids the generic
system package upgrade. Packer stages `internal_bits/` through the configured
internal-bits blob or a locally staged directory, then performs its normal final
reboot, validation, evidence export and image capture.

For direct invocation with already-staged driver bits:

```bash
sudo bash fixups/upgrade_ubuntu2604_vr200.sh
```

An optional local archive can be supplied as the first argument. Its
`internal_bits/` directory must contain the new driver repository DEB.

The separate SKU customization refresh remains available as
`EXTRA_PROVISION_SCRIPT=fixups/refresh_sku_customizations.sh`.

Run the mock regression checks on Linux (no system package changes):

```bash
python3 fixups/vr200_refresh/test_upgrade.py
```

## nvbandwidth-only in-place refresh

`upgrade_ubuntu2604_vr200_nvbandwidth.sh` builds official nvbandwidth `v0.11.0`
from the tag and pinned commit in the VR200 entry of `versions.json`. It loads
`mpi/hpcx` and passes `-DMULTINODE=1` to CMake,
producing an MPI-enabled Release binary at `/opt/nvidia/nvbandwidth/nvbandwidth`.
It also updates the `NVBANDWIDTH` version and repository commit/ref records.
It does not install dependencies or change driver/CUDA/NCCL/IMEX packages or
configuration. No reboot is required.

The inherited image must already contain git, make, CMake >= 3.20, a C++17 compiler,
CUDA >= 12.3 with a compatible driver >= 550, and the HPC-X MPI module. Internet
access is required to clone NVIDIA's repository and download CMake's pinned
argparse dependency. This version does not require Boost or a private nvbandwidth
binary in `internal_bits/`. Multinode runtime tests reuse the existing IMEX setup.

For Packer, use:

```text
REFRESH_MODE=true
REFRESH_BASE_IMAGE_ID=<previous HPC SIG image version resource ID>
SKIP_PREREQUISITES=true
EXTRA_PROVISION_SCRIPT=fixups/upgrade_ubuntu2604_vr200_nvbandwidth.sh
```

For direct use:

```bash
sudo bash fixups/upgrade_ubuntu2604_vr200_nvbandwidth.sh
```

Source and build files use a temporary directory. The existing binary (including
the old private-binary symlink) is replaced only after a successful build; a build
failure leaves the installed tool and component records unchanged. The script
then checks the executable and version/commit/ref records. Run GPU and multinode
smoke/performance validation on VR200 with the existing CUDA/HPC-X/IMEX environment.
v0.11.0 changes warm-up synchronization and adds tests, so keep the exact tool
version with performance results when comparing against the private `0.10_v7`.

## CUDA Samples-only in-place refresh

`upgrade_ubuntu2604_vr200_cuda_samples.sh` builds and installs CUDA Samples
`v13.5` using the VR200 version, source commit and archive SHA256 in `versions.json`.
It reuses `components/install_cuda_samples.sh`, including the existing Release
build for architectures `100;110`, flat installation under
`/usr/local/cuda-13.5/samples/`, and the segmentationTreeThrust PPM data files.
It updates only the `CUDA_SAMPLES` version and repository commit/ref records.
The script installs no packages and does not update CUDA Toolkit, NVIDIA driver,
NCCL, DOCA, HPC-X, nvbandwidth or IMEX. No reboot is required.

The inherited image must already have active CUDA Toolkit 13.5, CMake >= 3.20,
make, a C++ compiler, wget and tar, plus the dependencies used by the existing
CUDA Samples build. Internet access is required for the checksum-verified source
archive and any dependencies fetched by upstream CMake.

For Packer, use:

```text
REFRESH_MODE=true
REFRESH_BASE_IMAGE_ID=<previous HPC SIG image version resource ID>
SKIP_PREREQUISITES=true
EXTRA_PROVISION_SCRIPT=fixups/upgrade_ubuntu2604_vr200_cuda_samples.sh
```

For direct use:

```bash
sudo bash fixups/upgrade_ubuntu2604_vr200_cuda_samples.sh
```

The script checks the active toolkit and build tools, builds in a temporary
directory, then verifies the installed deviceQuery, segmentationTreeThrust and
radixSortThrust executables, PPM files and component records. Download or build
failure leaves the previously installed samples unchanged; an installation failure
can leave partially updated samples. Run the existing VR200 GPU validation after
the refresh to check runtime compatibility.

## NCCL topology-only in-place refresh

`upgrade_ubuntu2604_vr200_topology.sh` installs `topology/ndv7-topo.xml` and
the matching NDv7 boot customization. The XML uses the supplied full VR NVL72
layout: four GPUs, eight 800 Gb/s NICs, 36 NVLinks per GPU and
`<c2c bw="63423" count="7"/>`. NICs ib0/2/4/6 use rail 0, NICs ib1/3/5/7
use rail 1, and each consecutive even/odd NIC pair uses plane 0/1/2/3.
The host-specific `host_hash` is omitted; NCCL supplies the current host identity.

This replaces the dynamic GPU-only C2C override. GPU/NIC PCI addresses, NUMA
placement and CPU affinity now match the supplied 168-CPU layout. The fixed
rail/plane values must agree with the runtime network plugin and HCA configuration;
otherwise NCCL can report `Inconsistent rail/plane` and fail initialization.

For Packer, use:

```text
REFRESH_MODE=true
REFRESH_BASE_IMAGE_ID=<previous HPC SIG image version resource ID>
SKIP_PREREQUISITES=true
EXTRA_PROVISION_SCRIPT=fixups/upgrade_ubuntu2604_vr200_topology.sh
```

For direct use:

```bash
sudo bash fixups/upgrade_ubuntu2604_vr200_topology.sh
```

The refresh installs `/opt/microsoft/ndv7-topo.xml`, links it at
`/opt/microsoft/ndv7/topo.xml`, updates the deployed `ndv7.sh` boot script and
sets `NCCL_TOPO_FILE` in `/etc/nccl.conf`. Other NCCL settings are retained by
the refresh; the existing boot customization still rewrites `nccl.conf` on boot.
No packages, services, kernel modules or component versions are changed by
this entry point. New NCCL processes load the XML; running jobs are unaffected.
An explicit job-level `NCCL_TOPO_FILE` can select a different file.
Check runtime topology dumps and repeat IB/NVLink validation after upgrading.

## Ubuntu 26.04 arm64 CVE fix-up (2026-12-03)

`utils/fix_ubuntu2604_cves_20261203.sh` follows the brotli fix-up pattern for the
supplied scan of VR200 image `2612.01.4975`. It covers 63 unique non-ESM packages
and uses the highest required version for duplicate pyjwt and bind9 findings.
Only installed packages below their minimum fixed version are requested for
upgrade; newer installed versions are retained. The script runs no full system
upgrade, preserves configuration files and package holds, and disallows package
removals. APT may update dependencies needed by the requested fixes.

As checked on 2026-12-03, these 63 packages have sufficient public builds in
Ubuntu's `resolute-security` arm64 index. Ubuntu Pro ESM findings are out of scope:
`python3-pip` is excluded and its ESM fixes are not checked. The script uses
existing APT access, does not enable Ubuntu Pro, and exits nonzero if any installed
listed non-ESM package remains below its minimum. Success covers only these
non-ESM findings, not the entire scan.

For Packer, use the existing image as the base:

```text
REFRESH_MODE=true
REFRESH_BASE_IMAGE_ID=<previous HPC SIG image version resource ID>
SKIP_PREREQUISITES=true
EXTRA_PROVISION_SCRIPT=utils/fix_ubuntu2604_cves_20261203.sh
```

For direct use:

```bash
sudo bash utils/fix_ubuntu2604_cves_20261203.sh
```

The fix includes glibc and OpenSSH updates. Retest SSH, MPI/NCCL, RDMA and the
normal image sanity suite after Packer's final reboot; a direct invocation does
not reboot and does not guarantee that running services use the updated libraries.

## DCGM and NCCL in-place refresh

`upgrade_ubuntu2604_vr200_dcgm_nccl.sh` upgrades DCGM and NCCL to the exact
Ubuntu 26.04 arm64 VR200 package versions in `versions.json`. DCGM's split
packages, including their exact-version dependencies, are upgraded together.
The current targets are DCGM `1:4.8.0-2` and NCCL `2.32.7-1+cuda13.5`.
After DCGM, the refresh runs the regular `components/install_nccl.sh` to install
NCCL and rebuild the RDMA SHARP plugin and MPI-enabled nccl-tests. When the base
image contains the nccl-tests checkout, it rebuilds that revision in a clean
build directory.

The script refreshes the filtered public CUDA repository and its keyring so
new DCGM subpackages are visible. It checks the APT plan for the selected DCGM
and NCCL packages before installation. The regular NCCL installer uses the
image's CUDA and HPC-X toolchain and installs its usual build prerequisites.

Original package holds and service-start policy are restored on success or
failure. After package verification, the script restarts `nvidia-dcgm` and
records the installed versions and source revisions. The NCCL installer output
is saved in `nccl-install.log`. Reports and package
inventories are saved under
`/var/tmp/azhpc-image-evidence/<run-name>/dcgm-nccl-upgrade/`.
Completed package changes are not rolled back if a later step fails.

For Packer, use:

```text
REFRESH_MODE=true
REFRESH_BASE_IMAGE_ID=<previous HPC SIG image version resource ID>
SKIP_PREREQUISITES=true
EXTRA_PROVISION_SCRIPT=fixups/upgrade_ubuntu2604_vr200_dcgm_nccl.sh
```

For direct use:

```bash
sudo bash fixups/upgrade_ubuntu2604_vr200_dcgm_nccl.sh
```

Run without active NCCL jobs or DCGM diagnostics. Validate DCGM discovery and
IB/NVLink NCCL after upgrading. DCGM 4.8 changes diagnostic flags/APIs, policy
GPU selectors and minimum profiling intervals; review custom clients and
policies against the [official release notes](https://docs.nvidia.com/datacenter/dcgm/latest/release-notes/changelog.html).

## Ubuntu 26.04 arm64 CVE fix-up (2026-12-14)

`utils/fix_ubuntu2604_cves_20261214.sh` follows the earlier CVE fix-up format for
the supplied scan of resource group `hpc-image-validation-670c40-rg`. It covers
62 installed-package targets from 20 non-ESM findings, including rsync, rsyslog,
SQLite, jq, Git, util-linux, OpenSSL, Samba libraries, Perl, Expat, glibc and
DBus. Ubuntu Pro ESM findings for `python3-pip` and `environment-modules` are
excluded; success refers only to the non-ESM target list.

The script upgrades only installed targets below their minimum fixed versions
and verifies every installed target afterwards. Newer installed versions are
retained, absent targets are not installed, and package removals are forbidden.
It uses the existing repositories and holds, with no full system upgrade.
APT may update dependencies required by the requested fixes. As checked on
2026-12-14, all 62 targets have sufficient public builds in Ubuntu's
`resolute-security` arm64 indexes. Some current builds are newer than the scan
minimum; normal APT candidate selection is retained.

For Packer, use:

```text
REFRESH_MODE=true
REFRESH_BASE_IMAGE_ID=<previous HPC SIG image version resource ID>
SKIP_PREREQUISITES=true
EXTRA_PROVISION_SCRIPT=utils/fix_ubuntu2604_cves_20261214.sh
```

For direct use:

```bash
sudo bash utils/fix_ubuntu2604_cves_20261214.sh
```

These are userspace package fixes. After the final image reboot, validate the
updated libraries/services and rerun the normal image sanity suite, including
MPI/NCCL, RDMA and the NVSHMEM ring check. A direct invocation does not reboot
or guarantee that running processes have reloaded the updated libraries.
