#!/usr/bin/env bash
# Reproducible build of the Linux 7.1-rc1 bring-up kernel for the Motorola
# Moto E32 (XT2227-1, UMS9230/T606, Android 11).
#
# Usage:
#   ./build.sh                  # configure + build Image and dtbs
#   OUT=~/l71out2 ./build.sh    # use a different build directory
#   ./build.sh --config-only    # regenerate .config, do not compile
#   JOBS=4 ./build.sh           # limit parallel jobs
#
# The base config is arch/arm64/configs/hawaii71_defconfig; every hardware /
# userspace fix found during the bring-up is applied below on top of it.
set -euo pipefail

KDIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
OUT=${OUT:-$HOME/l71out}
JOBS=${JOBS:-$(nproc)}
CONFIG_ONLY=0
[ "${1:-}" = "--config-only" ] && CONFIG_ONLY=1

MAKE=(make -C "$KDIR" O="$OUT" ARCH=arm64 LLVM=1)
CFG=(bash "$KDIR/scripts/config" --file "$OUT/.config")

mkdir -p "$OUT"

echo "==> base config: hawaii71_defconfig"
"${MAKE[@]}" hawaii71_defconfig

echo "==> applying Trusty / TEE config"
# The vendor keymaster HAL needs /dev/trusty-ipc-dev0; without Trusty the
# keymaster service SIGABRTs and vold cannot unwrap the metadata key.
"${CFG[@]}" \
    -e TRUSTY -e TRUSTY_LOG -e TRUSTY_VIRTIO -e TRUSTY_VIRTIO_IPC \
    -d SPRD_TSHM

echo "==> applying Android userspace config"
"${CFG[@]}" \
    -e ANDROID_BINDER_IPC -e ANDROID_BINDERFS \
    --set-str ANDROID_BINDER_DEVICES \
        'binder,hwbinder,vndbinder,puddlejumper,hwpuddlejumper,vndpuddlejumper' \
    -e SECURITY_SELINUX \
    -e CGROUP_PIDS -e MEMCG_V1 \
    -e OVERLAY_FS -e SQUASHFS -e SQUASHFS_ZSTD \
    -e EROFS_FS -e EROFS_FS_ZIP -e EROFS_FS_ZIP_ZSTD \
    -e F2FS_FS -e F2FS_FS_XATTR

echo "==> applying filesystem / block-crypto config"
# CONFIG_UNICODE: user /data is f2fs with casefold; without it mount fails
# with "Filesystem with casefold feature cannot be mounted without CONFIG_UNICODE".
# CONFIG_DM_VERITY_FEC: stock 4.14 allows 10 dm-verity feature args; the 7.1
# default limit is 5 and Android 11 fs_mgr passes more than 5.
# The UFS driver in this tree exposes no inline-crypto profile for /data, so
# metadata encryption must use the kernel crypto API fallback.
"${CFG[@]}" \
    -e UNICODE \
    -e DM_DEFAULT_KEY -e DM_VERITY -e DM_VERITY_FEC -e DM_UEVENT -e DM_CRYPT \
    -e FS_ENCRYPTION -e FS_ENCRYPTION_ALGS -e FS_ENCRYPTION_INLINE_CRYPT \
    -e BLK_INLINE_ENCRYPTION -e BLK_INLINE_ENCRYPTION_FALLBACK \
    -e SCSI_UFS_CRYPTO \
    -e CRYPTO_AES -e CRYPTO_XTS -e CRYPTO_AEAD -e CRYPTO_AES_ARM64_CE_BLK

echo "==> applying board / gadget config"
"${CFG[@]}" \
    -e DRM_SPRD -e DRM_MIPI_DSI -e TOUCHSCREEN_NOVATEK_NVT_SPI \
    -e USB_LIBCOMPOSITE -e USB_CONFIGFS -e USB_CONFIGFS_ACM \
    -e USB_CONFIGFS_F_FS

echo "==> resolving dependencies (olddefconfig)"
"${MAKE[@]}" olddefconfig

# Fail early if a critical option was silently dropped (e.g. wrong symbol name).
for opt in \
    TRUSTY TRUSTY_LOG TRUSTY_VIRTIO TRUSTY_VIRTIO_IPC \
    ANDROID_BINDER_IPC ANDROID_BINDERFS SECURITY_SELINUX \
    UNICODE DM_DEFAULT_KEY DM_VERITY_FEC \
    FS_ENCRYPTION FS_ENCRYPTION_INLINE_CRYPT \
    BLK_INLINE_ENCRYPTION BLK_INLINE_ENCRYPTION_FALLBACK SCSI_UFS_CRYPTO; do
    if ! grep -q "^CONFIG_${opt}=y$" "$OUT/.config"; then
        echo "ERROR: CONFIG_${opt} is not enabled after olddefconfig" >&2
        exit 1
    fi
done

if [ "$CONFIG_ONLY" -eq 1 ]; then
    echo "==> config only, skipping build"
    exit 0
fi

echo "==> building Image + dtbs with $JOBS jobs"
"${MAKE[@]}" -j"$JOBS" Image dtbs

echo "==> artifacts"
sha256sum \
    "$OUT/arch/arm64/boot/Image" \
    "$OUT/arch/arm64/boot/dts/sprd/ums9230-4h10.dtb"
