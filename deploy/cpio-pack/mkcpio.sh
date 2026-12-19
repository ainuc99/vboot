#!/bin/bash
# vboot: rebuild ventoy injection cpios (base + x86) from vendored upstream
# IMG/BUSYBOX trees plus upstream prebuilt tool binaries in tools/.
# Recipe = upstream IMG/mkcpio.sh (see mkcpio.sh.upstream), trimmed to x86_64:
#   - base section: identical to upstream
#   - x86 section: identical to upstream tool copies, but tools come from
#     ./tools (prebuilt binaries committed from upstream DMSETUP/FUSEISO/
#     SQUASHFS/LZIP/ZSTD/cryptsetup/VBLADE/VtoyTool dirs)
#   - arm64/mips64 sections dropped (vboot is x64-only)
# vtchmod{32,64,64_musl} are built here with host gcc -static (upstream uses
# dietlibc/musl toolchains; glibc-static works for x86_64 kernels).
# Known gaps vs official pack (see README.md): vblade/unsquashfs/veritysetup
# upstream binaries are dynamically linked and won't run inside initramfs;
# they are packed as-is to keep parity, actual use needs static rebuilds.

set -e

KERNEL_DIR=$(cd "$(dirname "$0")" && pwd)
OUT=$KERNEL_DIR/../INSTALL/ventoy
IMG=$KERNEL_DIR/IMG
WORK=$(mktemp -d)

echo "== build vtchmod =="
cd "$KERNEL_DIR/BUSYBOX/chmod"
gcc -Os -static vtchmod.c -o "$WORK/vtchmod64"
gcc -Os -static -m32 vtchmod.c -o "$WORK/vtchmod32" 2>/dev/null || cp "$WORK/vtchmod64" "$WORK/vtchmod32"
cp "$WORK/vtchmod64" "$WORK/vtchmod64_musl"
strip --strip-all "$WORK/vtchmod64" "$WORK/vtchmod64_musl" 2>/dev/null || true
strip --strip-all "$WORK/vtchmod32" 2>/dev/null || true
chmod 755 "$WORK"/vtchmod*

echo "== pack base cpio =="
cd "$IMG"
rm -rf "$WORK/cpio_tmp"
cp -a cpio "$WORK/cpio_tmp"
cd "$WORK/cpio_tmp"
rm -f init
ln -s sbin/init init
ln -s sbin/init linuxrc
cd ventoy
find ./loop | cpio -o -H newc --owner=root:root > loop.cpio 2>/dev/null
xz -f loop.cpio
rm -rf loop
xz -f ventoy_chain.sh
xz -f ventoy_loop.sh
find ./hook | cpio -o -H newc --owner=root:root > hook.cpio 2>/dev/null
xz -f hook.cpio
rm -rf hook
cd ..
find . | cpio -o -H newc --owner=root:root > "$WORK/ventoy.cpio" 2>/dev/null

echo "== pack x86 cpio =="
cd "$IMG"
rm -rf "$WORK/cpio_tmp"
cp -a cpio_x86 "$WORK/cpio_tmp"
cd "$WORK/cpio_tmp/ventoy"
cp "$WORK/vtchmod32" "$WORK/vtchmod64" "$WORK/vtchmod64_musl" ./busybox/
cp -a "$KERNEL_DIR"/tools/dmsetup32 "$KERNEL_DIR"/tools/dmsetup64 tool/
cp -a "$KERNEL_DIR"/tools/unsquashfs_32 "$KERNEL_DIR"/tools/unsquashfs_64 tool/
cp -a "$KERNEL_DIR"/tools/vtoy_fuse_iso_32 "$KERNEL_DIR"/tools/vtoy_fuse_iso_64 tool/
cp -a "$KERNEL_DIR"/tools/vtoytool tool/
rm -f tool/vtoytool/00/vtoytool_aa64 tool/vtoytool/00/vtoytool_m64e
cp -a "$KERNEL_DIR"/tools/vblade_32 "$KERNEL_DIR"/tools/vblade_64 tool/
cp -a "$KERNEL_DIR"/tools/lunzip32 "$KERNEL_DIR"/tools/lunzip64 tool/
cp -a "$KERNEL_DIR"/tools/lz4cat64 tool/
cp -a "$KERNEL_DIR"/tools/zstdcat "$KERNEL_DIR"/tools/zstdcat64 tool/
cp -a "$KERNEL_DIR"/tools/veritysetup32 "$KERNEL_DIR"/tools/veritysetup64 tool/
chmod -R 777 ./tool
find ./tool | cpio -o -H newc --owner=root:root > tool.cpio 2>/dev/null
xz -f tool.cpio
rm -rf tool
cd ..
find . | cpio -o -H newc --owner=root:root > "$WORK/ventoy_x86.cpio" 2>/dev/null

rm -rf "$WORK/cpio_tmp"
mkdir -p "$OUT"
cp -a "$WORK/ventoy.cpio" "$OUT/ventoy.cpio"
cp -a "$WORK/ventoy_x86.cpio" "$OUT/ventoy_x86.cpio"
rm -rf "$WORK"

echo "== DONE =="
ls -la "$OUT/ventoy.cpio" "$OUT/ventoy_x86.cpio"