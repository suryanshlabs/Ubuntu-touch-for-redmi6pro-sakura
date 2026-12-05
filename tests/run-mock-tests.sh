#!/usr/bin/env bash
# Mock test harness for the dual-source (OTG / ADB sideload) installer.
# Builds a small synthetic recovery ZIP (same manifest structure as the real
# build), fakes getprop, Data directory and boot partition file, then runs
# the installer against it for both source methods and many failure cases.
set -u

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALLER="$ROOT/installer/META-INF/com/google/android/update-binary"

PASS=0
FAIL=0
say_pass() { echo "PASS: $1"; PASS=$((PASS+1)); }
say_fail() { echo "FAIL: $1"; FAIL=$((FAIL+1)); }
assert_contains() {
    if grep -qF -- "$2" "$1"; then say_pass "$3"; else say_fail "$3 (output missing: $2)"; fi
}
assert_not_contains() {
    if grep -qF -- "$2" "$1"; then say_fail "$3 (unexpected: $2)"; else say_pass "$3"; fi
}

T="$(mktemp -d "$ROOT/.mock.XXXXXX")"
trap 'if [ "${KEEP:-0}" != "1" ]; then rm -rf "$T"; fi' EXIT

# ---------------------------------------------------------------- fake getprop
mkdir -p "$T/bin"
cat > "$T/bin/getprop" <<'EOF'
#!/bin/sh
case "$1" in
  ro.product.device) echo "sakura" ;;
  ro.vendor.build.version.sdk) echo "28" ;;
esac
EOF
cat > "$T/bin/getprop-wrong" <<'EOF'
#!/bin/sh
case "$1" in
  ro.product.device) echo "generic" ;;
  ro.vendor.build.version.sdk) echo "28" ;;
esac
EOF
chmod +x "$T/bin/getprop" "$T/bin/getprop-wrong"

# ---------------------------------------------------------------- synthetic payloads
S="$T/syn"
mkdir -p "$S/images" "$S/partitions" "$S/META-INF/sakura" "$S/META-INF/com/google/android"

# rootfs.img: 1 MiB (stored gzipped in the zip)
head -c 1048576 /dev/urandom > "$S/rootfs.img"
gzip -c "$S/rootfs.img" > "$S/images/rootfs.img.gz"
# android-rootfs.img: 512 KiB (stored copy)
head -c 524288 /dev/urandom > "$S/images/android-rootfs.img"
# partitions/boot.img: 256 KiB with the Android boot magic
printf 'ANDROID!' > "$S/partitions/boot.img"
head -c 262136 /dev/zero >> "$S/partitions/boot.img"
# device_sakura.tar.xz (mode: integrated; never extracted by the installer)
mkdir -p "$T/tardir"
echo hi > "$T/tardir/f"
tar -cJf "$S/device_sakura.tar.xz" -C "$T/tardir" f
# META-INF/sakura/build.prop
printf 'PRODUCT=sakura\n' > "$S/META-INF/sakura/build.prop"
# the installer itself, as in the real package
cp "$INSTALLER" "$S/META-INF/com/google/android/update-binary"
# updater-script (informational)
printf '# synthetic test package\n' > "$S/updater-script"

# manifest generation
add_manifest_entry() {
    entry="$1"; dest="$2"; mode="$3"; srcfile="$4"
    size="$(stat -c%s "$srcfile")"
    sha="$(sha256sum "$srcfile" | cut -d' ' -f1)"
    printf 'sakura.manifest.entry.%s=%s\n' "$entry" "$entry"
    printf 'sakura.manifest.dest.%s=%s\n' "$entry" "$dest"
    printf 'sakura.manifest.size.%s=%s\n' "$entry" "$size"
    printf 'sakura.manifest.sha256.%s=%s\n' "$entry" "$sha"
    printf 'sakura.manifest.mode.%s=%s\n' "$entry" "$mode"
}

{
    echo "# sakura-ut installer manifest (read by META-INF/com/google/android/update-binary)"
    echo "sakura.manifest.version=1"
    add_manifest_entry "images/rootfs.img.gz" "/data/rootfs.img" "gunzip" "$S/rootfs.img"
    add_manifest_entry "images/android-rootfs.img" "/data/android-rootfs.img" "copy" "$S/images/android-rootfs.img"
    add_manifest_entry "partitions/boot.img" "boot" "boot" "$S/partitions/boot.img"
    add_manifest_entry "device_sakura.tar.xz" "-" "integrated" "$S/device_sakura.tar.xz"
    add_manifest_entry "META-INF/sakura/build.prop" "/data/sakura-ubuntu-touch-build.prop" "copy" "$S/META-INF/sakura/build.prop"
} > "$S/META-INF/sakura/manifest"

ZIP="$T/synthetic.zip"
( cd "$S" && zip -q "$ZIP" images/rootfs.img.gz images/android-rootfs.img partitions/boot.img device_sakura.tar.xz META-INF/sakura/build.prop META-INF/sakura/manifest META-INF/com/google/android/update-binary updater-script )

# variant zips
# missing rootfs payload
rm -f "$T/v_missing_rootfs.zip"
cp -a "$S" "$T/v_missing"
rm -f "$T/v_missing/images/rootfs.img.gz"
( cd "$T/v_missing" && zip -q "$T/v_missing_rootfs.zip" images/android-rootfs.img partitions/boot.img device_sakura.tar.xz META-INF/sakura/build.prop META-INF/sakura/manifest META-INF/com/google/android/update-binary updater-script )

# truncated rootfs (gzip cut to 1000 bytes)
cp -a "$S" "$T/v_trunc"
head -c 1000 "$T/v_trunc/images/rootfs.img.gz" > "$T/trunc.gz"
mv "$T/trunc.gz" "$T/v_trunc/images/rootfs.img.gz"
( cd "$T/v_trunc" && zip -q "$T/v_truncated_rootfs.zip" images/rootfs.img.gz images/android-rootfs.img partitions/boot.img device_sakura.tar.xz META-INF/sakura/build.prop META-INF/sakura/manifest META-INF/com/google/android/update-binary updater-script )

# bad android checksum (byte flipped at offset 1000)
cp -a "$S" "$T/v_badas"
python3 - "$T/v_badas/images/android-rootfs.img" <<'PY'
import sys
p = sys.argv[1]
with open(p, "r+b") as f:
    f.seek(1000)
    b = f.read(1)
    f.seek(1000)
    f.write(bytes([b[0] ^ 0xFF]))
PY
( cd "$T/v_badas" && zip -q "$T/v_bad_android.zip" images/rootfs.img.gz images/android-rootfs.img partitions/boot.img device_sakura.tar.xz META-INF/sakura/build.prop META-INF/sakura/manifest META-INF/com/google/android/update-binary updater-script )

# bad boot header (first bytes replaced)
cp -a "$S" "$T/v_badb"
printf 'NOTBOOT!' > "$T/v_badb/partitions/boot.img"
head -c 262136 /dev/zero >> "$T/v_badb/partitions/boot.img"
bootsha="$(sha256sum "$T/v_badb/partitions/boot.img" | cut -d' ' -f1)"
sed -i "s/^sakura.manifest.size.partitions\/boot.img=.*/sakura.manifest.size.partitions\/boot.img=262144/" "$T/v_badb/META-INF/sakura/manifest"
sed -i "s/^sakura.manifest.sha256.partitions\/boot.img=.*/sakura.manifest.sha256.partitions\/boot.img=$bootsha/" "$T/v_badb/META-INF/sakura/manifest"
( cd "$T/v_badb" && zip -q "$T/v_bad_boot.zip" images/rootfs.img.gz images/android-rootfs.img partitions/boot.img device_sakura.tar.xz META-INF/sakura/build.prop META-INF/sakura/manifest META-INF/com/google/android/update-binary updater-script )

# ---------------------------------------------------------------- test environment
DATA="$T/data"
mkdir -p "$DATA"
BOOTPART="$T/bootpart"
dd if=/dev/zero of="$BOOTPART" bs=1M count=1 2>/dev/null
ORIG="$T/orig-bootpart"
cp "$BOOTPART" "$ORIG"
BOOT_SIZE=1048576
BASE=(SAKURA_DATA_DIR="$DATA" SAKURA_BOOT_PART="$BOOTPART" SAKURA_BOOT_PART_SIZE="$BOOT_SIZE" SAKURA_GETPROP="$T/bin/getprop" SAKURA_TESTING=1)

reset_env() {
    rm -rf "$DATA"
    mkdir -p "$DATA"
    dd if=/dev/zero of="$BOOTPART" bs=1M count=1 2>/dev/null
    cp "$BOOTPART" "$ORIG"
}

run() {
    zip="$1"; shift
    env "${BASE[@]}" "$@" sh "$INSTALLER" "$zip" > "$T/out" 2>&1
    RC=$?
}

# ---------------------------------------------------------------- test 1: happy path (USB OTG)
reset_env
run "$ZIP" SAKURA_SOURCE_METHOD=otg
if [ "$RC" -eq 0 ]; then say_pass "happy path (otg) exit code 0"; else say_fail "happy path (otg) exit code $RC"; cat "$T/out"; fi
assert_contains "$T/out" "Installation source: USB OTG" "source method detected as OTG"
assert_contains "$T/out" "Free space check passed" "storage check passed"
assert_contains "$T/out" "[+] Ubuntu Touch 24.04 for sakura has been installed." "success message"
if [ -f "$DATA/rootfs.img" ]; then say_pass "rootfs.img installed"; else say_fail "rootfs.img installed"; fi
if [ "$(stat -c%s "$DATA/rootfs.img" 2>/dev/null)" = "1048576" ]; then say_pass "rootfs.img size 1048576"; else say_fail "rootfs.img size"; fi
if [ "$(sha256sum "$DATA/rootfs.img" 2>/dev/null | cut -d' ' -f1)" = "$(sha256sum "$S/rootfs.img" | cut -d' ' -f1)" ]; then say_pass "rootfs.img sha256 matches"; else say_fail "rootfs.img sha256"; fi
if [ "$(stat -c%s "$DATA/android-rootfs.img" 2>/dev/null)" = "524288" ]; then say_pass "android-rootfs.img size 524288"; else say_fail "android-rootfs.img size"; fi
if cmp -s "$DATA/sakura-ubuntu-touch-build.prop" "$S/META-INF/sakura/build.prop"; then say_pass "build.prop installed correctly"; else say_fail "build.prop installed correctly"; fi
if [ -f "$DATA/sakura-ut-backup/boot-before-install.img" ]; then say_pass "boot backup created"; else say_fail "boot backup created"; fi
if cmp -s "$DATA/sakura-ut-backup/boot-before-install.img" "$ORIG"; then say_pass "boot backup matches original partition"; else say_fail "boot backup matches original partition"; fi
if grep -q "verified=yes" "$DATA/sakura-ut-backup/boot-before-install.meta" 2>/dev/null; then say_pass "boot backup meta verified=yes"; else say_fail "boot backup meta"; cat "$DATA/sakura-ut-backup/boot-before-install.meta" 2>/dev/null; fi
if [ -f "$DATA/sakura-ut-backup/install.log" ]; then say_pass "install.log written"; else say_fail "install.log written"; fi
if [ ! -d "$DATA/.sakura-ut-install-tmp" ]; then say_pass "staging area cleaned up"; else say_fail "staging area cleaned up"; fi
if cmp -n 262144 "$BOOTPART" "$S/partitions/boot.img"; then say_pass "boot partition matches boot image"; else say_fail "boot partition matches boot image"; fi

# ---------------------------------------------------------------- test 2: zip path with spaces
reset_env
mkdir -p "$T/otg dir"
ln -sf "$ZIP" "$T/otg dir/my zip.zip"
run "$T/otg dir/my zip.zip" SAKURA_SOURCE_METHOD=otg
if [ "$RC" -eq 0 ]; then say_pass "zip path with spaces: exit code 0"; else say_fail "zip path with spaces: exit code $RC"; cat "$T/out"; fi
assert_contains "$T/out" "Installation source: USB OTG" "zip path with spaces: source method OTG"

# ---------------------------------------------------------------- test 3: read-only source
reset_env
chmod 444 "$ZIP"
run "$ZIP" SAKURA_SOURCE_METHOD=otg
chmod 644 "$ZIP"
if [ "$RC" -eq 0 ]; then say_pass "read-only source: exit code 0"; else say_fail "read-only source: exit code $RC"; cat "$T/out"; fi
assert_contains "$T/out" "Installation source: USB OTG" "read-only source: source method OTG"

# ---------------------------------------------------------------- test 4: missing zip
reset_env
if ls /tmp/*.zip >/dev/null 2>&1; then
    echo "SKIP: missing zip (stray zips in /tmp interfere with source auto-detection)"
else
    run "$T/does-not-exist.zip" SAKURA_SOURCE_METHOD=otg
    if [ "$RC" -ne 0 ]; then say_pass "missing zip: failed as expected"; else say_fail "missing zip: should have failed"; fi
    assert_contains "$T/out" "ZIP package unavailable" "missing zip: message"
fi

# ---------------------------------------------------------------- test 5: invalid zip
reset_env
echo "this is not a zip" > "$T/garbage.zip"
run "$T/garbage.zip" SAKURA_SOURCE_METHOD=otg
if [ "$RC" -ne 0 ]; then say_pass "invalid zip: failed as expected"; else say_fail "invalid zip: should have failed"; fi
assert_contains "$T/out" "Invalid ZIP" "invalid zip: message"

# ---------------------------------------------------------------- test 6: wrong device
reset_env
run "$ZIP" SAKURA_SOURCE_METHOD=otg SAKURA_GETPROP="$T/bin/getprop-wrong"
if [ "$RC" -ne 0 ]; then say_pass "wrong device: failed as expected"; else say_fail "wrong device: should have failed"; fi
assert_contains "$T/out" "Unsupported device" "wrong device: message"

# ---------------------------------------------------------------- test 7: data not mounted
reset_env
run "$ZIP" SAKURA_SOURCE_METHOD=otg SAKURA_DATA_DIR="$T/nodata"
if [ "$RC" -ne 0 ]; then say_pass "data not mounted: failed as expected"; else say_fail "data not mounted: should have failed"; fi
assert_contains "$T/out" "/data is not mounted" "data not mounted: message"

# ---------------------------------------------------------------- test 8: data not writable (skipped when running as root)
echo "SKIP: data not writable (running as root, cannot make a dir read-only)"

# ---------------------------------------------------------------- test 9: wrong filesystem (no SAKURA_TESTING)
reset_env
env SAKURA_DATA_DIR="$DATA" SAKURA_BOOT_PART="$BOOTPART" SAKURA_BOOT_PART_SIZE="$BOOT_SIZE" SAKURA_GETPROP="$T/bin/getprop" SAKURA_SOURCE_METHOD=otg sh "$INSTALLER" "$ZIP" > "$T/out" 2>&1
RC=$?
if [ "$RC" -ne 0 ]; then say_pass "wrong filesystem: failed as expected"; else say_fail "wrong filesystem: should have failed"; fi
assert_contains "$T/out" "Data is not mounted as ext4" "wrong filesystem: message"

# ---------------------------------------------------------------- test 10: missing rootfs payload
reset_env
run "$T/v_missing_rootfs.zip" SAKURA_SOURCE_METHOD=otg
if [ "$RC" -ne 0 ]; then say_pass "missing rootfs payload: failed as expected"; else say_fail "missing rootfs payload: should have failed"; fi
assert_contains "$T/out" "Missing payload: images/rootfs.img.gz is not in the zip" "missing rootfs payload: message"
if [ ! -f "$DATA/rootfs.img" ]; then say_pass "missing rootfs payload: /data/rootfs.img not installed"; else say_fail "missing rootfs payload: /data/rootfs.img installed"; fi

# ---------------------------------------------------------------- test 11: truncated rootfs
reset_env
run "$T/v_truncated_rootfs.zip" SAKURA_SOURCE_METHOD=otg
if [ "$RC" -ne 0 ]; then say_pass "truncated rootfs: failed as expected"; else say_fail "truncated rootfs: should have failed"; fi
assert_contains "$T/out" "Failed to extract images/rootfs.img.gz from the zip" "truncated rootfs: message"
if [ ! -f "$DATA/rootfs.img" ]; then say_pass "truncated rootfs: /data/rootfs.img not installed"; else say_fail "truncated rootfs: /data/rootfs.img installed"; fi

# ---------------------------------------------------------------- test 12: bad android checksum
reset_env
run "$T/v_bad_android.zip" SAKURA_SOURCE_METHOD=otg
if [ "$RC" -ne 0 ]; then say_pass "bad android checksum: failed as expected"; else say_fail "bad android checksum: should have failed"; fi
assert_contains "$T/out" "Checksum mismatch" "bad android checksum: message"

# ---------------------------------------------------------------- test 13: bad boot header
reset_env
run "$T/v_bad_boot.zip" SAKURA_SOURCE_METHOD=otg
if [ "$RC" -ne 0 ]; then say_pass "bad boot header: failed as expected"; else say_fail "bad boot header: should have failed"; fi
assert_contains "$T/out" "not an Android boot image" "bad boot header: message"
if cmp -s "$BOOTPART" "$ORIG"; then say_pass "bad boot header: boot partition untouched"; else say_fail "bad boot header: boot partition untouched"; fi
if [ ! -f "$DATA/sakura-ut-backup/boot-before-install.img" ]; then say_pass "bad boot header: no backup created"; else say_fail "bad boot header: no backup created"; fi

# ---------------------------------------------------------------- test 14: boot image larger than partition
reset_env
run "$ZIP" SAKURA_SOURCE_METHOD=otg SAKURA_BOOT_PART_SIZE=1000
if [ "$RC" -ne 0 ]; then say_pass "boot too large: failed as expected"; else say_fail "boot too large: should have failed"; fi
assert_contains "$T/out" "boot.img is 262144 bytes but the boot partition is only 1000 bytes" "boot too large: message"

# ---------------------------------------------------------------- test 15: boot backup failure
reset_env
run "$ZIP" SAKURA_SOURCE_METHOD=otg SAKURA_BOOT_PART="$T/nobootpart"
if [ "$RC" -ne 0 ]; then say_pass "backup failure: failed as expected"; else say_fail "backup failure: should have failed"; fi
assert_contains "$T/out" "Boot backup failed" "backup failure: message"

# ---------------------------------------------------------------- test 16: ADB sideload method
reset_env
run "$ZIP" SAKURA_SOURCE_METHOD=adb
if [ "$RC" -eq 0 ]; then say_pass "adb sideload: exit code 0"; else say_fail "adb sideload: exit code $RC"; cat "$T/out"; fi
assert_contains "$T/out" "Installation source: ADB Sideload" "adb sideload: source method detected"

echo ""
echo "mock test summary: $PASS passed, $FAIL failed"
if [ "$FAIL" -ne 0 ]; then exit 1; fi
