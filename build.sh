#!/usr/bin/env bash
# build.sh: build the tinycore-autoinstall ISO from the official Tiny Core Linux 17.0 (x86_64) release.
#
#   ./build.sh       ->  out/TinyCorePure64-17.0-autoinstall.iso  (+ .md5.txt, .sha256.txt, .manifest.txt)
#
# Everything Tiny Core is downloaded from the Tiny Core mirror and checked against its published md5:
# the TinyCorePure64-17.0 ISO, the extensions the installer needs (gdisk, util-linux, dosfstools,
# efibootmgr, syslinux and their dependencies), and Wi-Fi and Bluetooth: the kernel modules, wifi.sh, bluez and
# every wireless and Bluetooth firmware package. GRUB comes from this machine's grub-efi-amd64-bin.
# Needs (Debian/Ubuntu package names): xorriso grub-efi-amd64-bin grub-common squashfs-tools dosfstools mtools
# python3. Runs as a normal user, no root. Set TC_MIRROR to use another Tiny Core mirror.
set -euo pipefail
cd "$(dirname "$0")"
REPO=$PWD
OUT=${OUT:-$REPO/out}
DL=$OUT/downloads
W=$OUT/work
MIRROR=${TC_MIRROR:-http://tinycorelinux.net}
ISO=TinyCorePure64-17.0.iso
ISO_URL=$MIRROR/17.x/x86_64/archive/17.0/$ISO
TCZ_REPO=$MIRROR/17.x/x86_64/tcz
TOOLS="gdisk util-linux dosfstools efibootmgr syslinux"
# Loaded at boot (cde/onboot.lst), so the stick and the installed disk both have them. Firmware: every Wi-Fi and
# Bluetooth package in the 17.x repository (about 250 MB), so no laptop needs a download to get online.
WIRELESS="wifi wireless-regdb bluez
    firmware-iwlwifi firmware-iwl8000 firmware-iwl9000 firmware-iwlax20x firmware-intel firmware-ipw2100 firmware-ipw2200
    firmware-atheros firmware-qca firmware-rtlwifi firmware-rtl_bt firmware-broadcom_bcm43xx firmware-openfwwf
    firmware-mediatek firmware-ralinkwifi firmware-marvel firmware-ti-connectivity firmware-wlan firmware-zd1211"
NAME=TinyCorePure64-17.0-autoinstall

die() { echo "build.sh: $*" >&2; exit 1; }
step() { echo; echo "== $*"; }

for t in xorriso grub-mkstandalone mksquashfs mkfs.vfat mmd mcopy python3 md5sum sha256sum; do
    command -v "$t" >/dev/null || die "$t is missing (see the package list at the top of build.sh)"
done
[ -d /usr/lib/grub/x86_64-efi ] || die "/usr/lib/grub/x86_64-efi is missing: install grub-efi-amd64-bin"

step "1. The official ISO"
python3 -I tools/fetch.py file "$ISO_URL" "$DL"

step "2. Unpack it"
rm -rf "$W"
mkdir -p "$W"
xorriso -osirrox on -indev "$DL/$ISO" -extract / "$W/iso" 2>/dev/null
chmod -R u+w "$W/iso"
rm -f "$W/iso/boot/isolinux/boot.cat"                      # xorriso writes a new boot catalog
# The original ISO's MBR boot code (432 bytes): it matches Tiny Core's ISOLINUX 4.05.
dd if="$DL/$ISO" of="$W/isohdpfx.bin" bs=432 count=1 status=none
echo "unpacked: $(find "$W/iso" -type f | wc -l) files; cde/optional has $(ls "$W/iso/cde/optional"/*.tcz | wc -l) extensions"
# The kernel's `uname -r`, for the -KERNEL extensions (wireless-, bluetooth-): its module directory in the initrd.
KVER=$(gzip -dc "$W/iso/boot/corepure64.gz" | grep -a -o 'lib/modules/[0-9][0-9.]*-tinycore64' | sed -n '1s#lib/modules/##p')
[ -n "$KVER" ] || die "no lib/modules/<version> in boot/corepure64.gz"
echo "kernel: $KVER"

step "3. Installer tools, Wi-Fi and Bluetooth from the extension repository"
for t in $TOOLS $WIRELESS; do
    python3 -I tools/fetch.py tcz "$TCZ_REPO" "$t.tcz" "$DL/tcz" "$KVER"
done
added=0
for f in "$DL"/tcz/*.tcz; do
    n=$(basename "$f")
    if [ -e "$W/iso/cde/optional/$n" ]; then
        continue                                          # the ISO already has it: keep the ISO's copy
    fi
    cp "$f" "$f.md5.txt" "$W/iso/cde/optional/"
    [ -e "$f.dep" ] && cp "$f.dep" "$W/iso/cde/optional/"
    added=$((added + 1))
done
echo "added $added extensions to cde/optional (the installer tools are not loaded at boot; it loads them when it runs)"
[ -z "$(tail -c 1 "$W/iso/cde/onboot.lst")" ] || echo >> "$W/iso/cde/onboot.lst"         # no final newline
for t in $WIRELESS; do
    grep -qx "$t.tcz" "$W/iso/cde/onboot.lst" || printf '%s.tcz\n' "$t" >> "$W/iso/cde/onboot.lst"
done
echo "onboot.lst: $(grep -c . "$W/iso/cde/onboot.lst") entries, Wi-Fi and Bluetooth included"

step "4. tc-auto-install.tcz (tc-install-disk, tc-wireless, tc-net, the desktop hook), loaded at boot"
rm -rf "$W/tcz-root"
install -D -m 755 installer/tc-auto-install.sh "$W/tcz-root/usr/local/bin/tc-install-disk"
install -D -m 755 installer/tc-wireless.sh "$W/tcz-root/usr/local/bin/tc-wireless"
install -D -m 755 installer/tc-net.sh "$W/tcz-root/usr/local/bin/tc-net"
install -D -m 644 installer/X.d/tc-auto-install "$W/tcz-root/usr/local/etc/X.d/tc-auto-install"
mksquashfs "$W/tcz-root" "$W/iso/cde/optional/tc-auto-install.tcz" -noappend -all-root -no-xattrs >/dev/null
( cd "$W/iso/cde/optional" && md5sum tc-auto-install.tcz > tc-auto-install.tcz.md5.txt )
grep -qx 'tc-auto-install.tcz' "$W/iso/cde/onboot.lst" || printf 'tc-auto-install.tcz\n' >> "$W/iso/cde/onboot.lst"
unsquashfs -l "$W/iso/cde/optional/tc-auto-install.tcz" | sed -n 's#^squashfs-root#  #p' | grep -v '^  $'

step "5. tc-install/: the installer and the installed disk's GRUB"
mkdir -p "$W/iso/tc-install"
install -m 755 installer/tc-auto-install.sh "$W/iso/tc-install/tc-auto-install.sh"
grub-mkstandalone -O x86_64-efi --compress=xz --fonts= --locales= --themes= \
    --modules="part_gpt part_msdos fat ext2 search search_fs_uuid configfile linux normal echo ls test" \
    -o "$W/iso/tc-install/BOOTX64.EFI" "boot/grub/grub.cfg=grub/disk-embed.cfg"
( cd "$W/iso/tc-install" && md5sum BOOTX64.EFI > BOOTX64.EFI.md5.txt && cat BOOTX64.EFI.md5.txt )

step "6. UEFI boot for the ISO: EFI/BOOT/BOOTX64.EFI, boot/grub/efiboot.img, boot/grub/grub.cfg"
mkdir -p "$W/iso/EFI/BOOT" "$W/iso/boot/grub"
grub-mkstandalone -O x86_64-efi --compress=xz --fonts= --locales= --themes= \
    --modules="part_gpt part_msdos iso9660 fat search search_fs_file configfile linux normal echo ls test" \
    -o "$W/iso/EFI/BOOT/BOOTX64.EFI" "boot/grub/grub.cfg=grub/stick-embed.cfg"
efi_kib=$(( ( $(stat -c %s "$W/iso/EFI/BOOT/BOOTX64.EFI") + 1023 ) / 1024 + 64 ))
efi_kib=$(( (efi_kib + 3) / 4 * 4 ))
mkfs.vfat -C "$W/iso/boot/grub/efiboot.img" "$efi_kib" >/dev/null
mmd -i "$W/iso/boot/grub/efiboot.img" ::/EFI ::/EFI/BOOT
mcopy -i "$W/iso/boot/grub/efiboot.img" "$W/iso/EFI/BOOT/BOOTX64.EFI" ::/EFI/BOOT/BOOTX64.EFI
cp grub/grub.cfg "$W/iso/boot/grub/grub.cfg"
echo "Marker for GRUB search: TinyCorePure64-17.0 hybrid BIOS+UEFI ISO" > "$W/iso/boot/grub/tc17-hybrid.mark"
echo "efiboot.img: $efi_kib KiB"

step "7. BIOS menu: tce=/tce norestore on every entry, and the install entry, in isolinux.cfg"
# Same boot codes as grub/grub.cfg (see the note there): the stick never loads a tce dir or backup from the disks.
sed -i '/^APPEND / { / tce=/! s/$/ tce=\/tce norestore/ }' "$W/iso/boot/isolinux/isolinux.cfg"
grep -q '^LABEL tcinstall' "$W/iso/boot/isolinux/isolinux.cfg" || cat isolinux/install-entry.cfg >> "$W/iso/boot/isolinux/isolinux.cfg"
[ "$(grep -c '^APPEND ' "$W/iso/boot/isolinux/isolinux.cfg")" = "$(grep -c '^APPEND .* tce=/tce norestore$' "$W/iso/boot/isolinux/isolinux.cfg")" ] \
    || die "an isolinux.cfg APPEND line lacks tce=/tce norestore"
grep -n '^LABEL\|^MENU LABEL\|^APPEND' "$W/iso/boot/isolinux/isolinux.cfg"

step "8. The hybrid ISO (CD and USB stick, BIOS and UEFI)"
# -l -J: ISOLINUX 4.05 looks files up by their full ISO 9660 names; 8.3 names make the BIOS boot hang.
xorriso -as mkisofs -o "$OUT/$NAME.iso" -V TinyCorePure64 -l -J \
    -isohybrid-mbr "$W/isohdpfx.bin" -partition_offset 0 -partition_cyl_align on \
    -partition_hd_cyl 64 -partition_sec_hd 32 --mbr-force-bootable -iso_mbr_part_type 0x00 \
    -c boot/isolinux/boot.cat -b boot/isolinux/isolinux.bin -no-emul-boot -boot-load-size 4 -boot-info-table \
    -eltorito-alt-boot -e boot/grub/efiboot.img -no-emul-boot -boot-load-size $(( efi_kib * 2 )) \
    -isohybrid-gpt-basdat "$W/iso" 2>&1 | grep -v '^xorriso : UPDATE' || true
[ -s "$OUT/$NAME.iso" ] || die "xorriso wrote no ISO"

step "9. Checksums and manifest"
cd "$OUT"
md5sum "$NAME.iso" > "$NAME.iso.md5.txt"
sha256sum "$NAME.iso" > "$NAME.iso.sha256.txt"
( cd "$W/iso" && find . -type f | sort | sed 's#^\./##' | xargs -d '\n' md5sum ) > "$NAME.manifest.txt"
ls -l "$NAME.iso"
cat "$NAME.iso.md5.txt" "$NAME.iso.sha256.txt"
echo "manifest: $(wc -l < "$NAME.manifest.txt") files in $OUT/$NAME.manifest.txt"
