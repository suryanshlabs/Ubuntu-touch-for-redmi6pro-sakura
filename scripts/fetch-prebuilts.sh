#!/usr/bin/env bash
#
# Download the two prebuilt pieces every Halium 9+ port needs:
#   ota/ubuntu-touch-android9plus-rootfs-arm64.tar.gz  Ubuntu Touch 24.04 rootfs (arm64)
#   ota/halium9-system.img                             Halium 9.0 generic arm64 GSI
#
# The GSI must match the device's vendor partition. sakura's last official firmware is MIUI
# V12.0.4.0.PDMMIXM, i.e. Android 9 / SDK 28, so this is the Halium 9 (Android 9) GSI, not
# a Halium 10 one. UBports' CI stopped building halium-9.0 generic images (the job no
# longer exists; only 10.0 and newer are listed), so the GSI comes from the long-standing
# community mirror of the ubports Halium 9 GSI. It reports
#   ro.build.fingerprint=halium/lineage_ubport/ubport:9/PQ3A.190801.002/76:userdebug/test-keys
#   ro.build.version.sdk=28
# and is an Android sparse image; scripts/build-zip.sh converts it to raw with simg2img.
# The checksum below pins exactly that file.
#
# Downloads are resumable and skipped if already present and correct.
#
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"
mkdir -p ota

ROOTFS_URL="${ROOTFS_URL:-https://ci.ubports.com/job/ubuntu-touch-rootfs/job/ubports%2F24.04-2.x/lastStableBuild/artifact/ubuntu-touch-android9plus-rootfs-arm64.tar.gz}"
GSI_URL="${GSI_URL:-https://mirrors.lolinet.com/firmware/halium/ubport/system.img}"
GSI_SHA256="${GSI_SHA256:-a1fb957433eba8f5fe59ac46c3dc8edc1c6f43e90b272035b455499d05f11899}"

ROOTFS_FILE="ota/ubuntu-touch-android9plus-rootfs-arm64.tar.gz"
GSI_FILE="${GSI_FILE:-ota/halium9-system.img}"

fetch() {
    local url="$1" dest="$2"
    if [ -s "$dest" ]; then
        echo "==> $(basename "$dest") already present ($(du -h "$dest" | cut -f1)), skipping"
        return 0
    fi
    echo "==> Downloading $(basename "$dest")"
    curl --fail --location --retry 5 --retry-all-errors --continue-at - \
        --output "$dest" "$url"
}

fetch "$ROOTFS_URL" "$ROOTFS_FILE"
fetch "$GSI_URL" "$GSI_FILE"

echo "==> Verifying archives"
gzip -t "$ROOTFS_FILE"

# The GSI is identified by content, not by the mirror serving it.
ACTUAL_SHA256="$(sha256sum "$GSI_FILE" | cut -d' ' -f1)"
if [ "$ACTUAL_SHA256" != "$GSI_SHA256" ]; then
    echo "fetch-prebuilts: $GSI_FILE has sha256 $ACTUAL_SHA256" >&2
    echo "fetch-prebuilts: expected $GSI_SHA256 (delete the file and retry, or update GSI_SHA256 deliberately)" >&2
    exit 1
fi
echo "    $GSI_FILE sha256 ok"

echo "==> Prebuilts ready:"
ls -lh "$ROOTFS_FILE" "$GSI_FILE"
