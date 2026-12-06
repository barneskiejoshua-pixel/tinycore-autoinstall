#!/bin/bash
# tests/make_fixtures.sh: disk images for tests/qa_auto.py. Test images only; nothing here goes on a real stick.
#
#   usage: tests/make_fixtures.sh [ISO_TREE]     (default: out/work/iso, which build.sh leaves behind)
#
# In $QA/img (QA defaults to ~/tc-qa; the images are sparse, about 60 MB on disk):
#   stick.img       1 GiB USB stick as Rufus writes it in file-copy mode: MBR, FAT32 "TINYCOREPUR", the ISO's
#                   files, plus the QA hook in tce/mydata.tgz
#   stick-menu.img  the same, but its GRUB menu starts the "Install Tiny Core" entry (boot code tcinstall)
#   luks8g.img      8 GiB "old laptop disk": GPT, 512 MiB FAT ESP with an old boot loader, the rest LUKS1
#   small1g.img     1 GiB blank (the 2 GB refusal)       bios8g.img  8 GiB blank (--bios --home install)
#   nvme8g.img      8 GiB blank, attached as NVMe        ext8g.img   8 GiB GPT + ext4 with a file (data disk)
#   isok8g.img      8 GiB blank (install from the ISO booted as a CD)
# In $QA: mydata-stick.tgz and mydata-disk.tgz, the QA hooks (see tests/qa-hooks/).
#
# Test-image edits to the stick's GRUB menu, so that no key ever has to be sent: a 1 s timeout, the kernel
# also logs to the serial port, and waitusb holds the tce dir scan until the stick is there.
# Needs: mtools dosfstools gdisk e2fsprogs python3 (and tests/qa-hooks/*).
set -euo pipefail
cd "$(dirname "$0")/.."
REPO=$PWD
TREE=$(realpath "${1:-$REPO/out/work/iso}")
QA=${QA:-$HOME/tc-qa}
[ -f "$TREE/boot/vmlinuz64" ] && [ -f "$TREE/cde/optional/tc-auto-install.tcz" ] || {
    echo "not a built tinycore-autoinstall tree: $TREE (run ./build.sh first)"; exit 1; }
mkdir -p "$QA/img"
cd "$QA"
rm -rf hook-stick hook-disk stick-root stick-menu-root

# QA hooks. Tiny Core restores <tce dir>/mydata.tgz at boot and runs /opt/bootlocal.sh as root.
mkdir -p hook-stick/opt hook-stick/usr/local/bin hook-disk/opt hook-disk/usr/local/bin
install -m 755 "$REPO/tests/qa-hooks/qa-test.sh" hook-stick/usr/local/bin/qa-test
install -m 755 "$REPO/tests/qa-hooks/qa-report.sh" hook-disk/usr/local/bin/qa-report
printf '#!/bin/sh\n# QA harness only (test stick image)\n/usr/local/bin/qa-test\n' > hook-stick/opt/bootlocal.sh
printf '#!/bin/sh\n# QA harness only (installed test disk)\n/usr/local/bin/qa-report\n' > hook-disk/opt/bootlocal.sh
chmod 755 hook-*/opt/bootlocal.sh
tar --owner=0 --group=0 -czf mydata-stick.tgz -C hook-stick opt usr
tar --owner=0 --group=0 -czf mydata-disk.tgz -C hook-disk opt usr

# make_stick ROOT IMG: MBR + one FAT32 partition from sector 2048 (Rufus layout), label TINYCOREPUR.
make_stick() {
    rm -f "$2" "$2.part"
    truncate -s 1023M "$2.part"
    mkfs.vfat -F 32 -n TINYCOREPUR -h 2048 "$2.part" >/dev/null
    mcopy -s -i "$2.part" "$1"/* ::/
    truncate -s 1G "$2"
    python3 - "$2" <<'EOF'
import struct, sys
f = open(sys.argv[1], "r+b")
entry = struct.pack("<B3sB3sII", 0x80, b"\xfe\xff\xff", 0x0C, b"\xfe\xff\xff", 2048, 1023 * 2048)
f.seek(446); f.write(entry + bytes(48) + b"\x55\xaa")
EOF
    dd if="$2.part" of="$2" bs=1M seek=1 conv=notrunc,sparse status=none
    rm "$2.part"
}
test_grub() {   # test_grub GRUB_CFG DEFAULT
    sed -i "s/^set timeout=60/set timeout=1/; s/^set default=0/set default=$2/" "$1"
    sed -i 's#^\(    linux .*\)$#\1 waitusb=30:LABEL=TINYCOREPUR console=tty0 console=ttyS0,115200#' "$1"
    grep -q '^set timeout=1$' "$1" && grep -q "^set default=$2\$" "$1" && [ "$(grep -c 'console=ttyS0,115200$' "$1")" = 3 ] \
        || { echo "test grub.cfg edit did not apply to $1"; exit 1; }
}
# No tce/ dir on the stick: when Tiny Core finds its tce dir on the same partition as cde/, tce-setup's
# process_CD cannot mount that partition again and no cde extension loads (no desktop, no installer). The QA
# hook rides on the results disk instead (qa_auto.py puts tce/mydata.tgz and qa/disk-mydata.tgz there).
cp -r "$TREE" stick-root
cp -r stick-root stick-menu-root
test_grub stick-root/boot/grub/grub.cfg 0
test_grub stick-menu-root/boot/grub/grub.cfg 1
make_stick stick-root img/stick.img
make_stick stick-menu-root img/stick-menu.img

# put_fs IMG PARTNO FSIMG: copy a filesystem image into a GPT partition of IMG.
start_of() { sgdisk -i "$2" "$1" | sed -n 's/^First sector: \([0-9]*\).*/\1/p'; }
size_of() { local s e; s=$(start_of "$1" "$2"); e=$(sgdisk -i "$2" "$1" | sed -n 's/^Last sector: \([0-9]*\).*/\1/p'); echo $(( (e - s + 1) * 512 )); }
put_fs() { dd if="$3" of="$1" bs=512 seek="$(start_of "$1" "$2")" conv=notrunc,sparse status=none; rm "$3"; }

# luks8g.img: like the real laptop this was built for: an old Linux install, ESP + LUKS-encrypted root.
rm -f img/luks8g.img
truncate -s 8G img/luks8g.img
sgdisk -o -n 1:2048:+512M -t 1:EF00 -c "1:EFI system partition" -n 2:0:0 -t 2:8309 -c "2:cryptroot" img/luks8g.img >/dev/null
truncate -s "$(size_of img/luks8g.img 1)" img/esp.img
mkfs.vfat -F 32 -n OLDESP img/esp.img >/dev/null
mmd -i img/esp.img ::/EFI ::/EFI/oldlinux
echo "QA stand-in for an old boot loader" > img/grubx64.efi
mcopy -i img/esp.img img/grubx64.efi ::/EFI/oldlinux/grubx64.efi && rm img/grubx64.efi
put_fs img/luks8g.img 1 img/esp.img
# A LUKS1 header (magic, version, cipher, uuid) is all blkid needs to report TYPE="crypto_LUKS".
python3 - img/luks8g.img "$(start_of img/luks8g.img 2)" <<'EOF'
import struct, sys
f = open(sys.argv[1], "r+b"); f.seek(int(sys.argv[2]) * 512)
hdr = (b"LUKS\xba\xbe" + struct.pack(">H", 1) + b"aes".ljust(32, b"\0") + b"xts-plain64".ljust(32, b"\0")
       + b"sha256".ljust(32, b"\0") + struct.pack(">II", 4096, 64) + bytes(20) + bytes(32) + struct.pack(">I", 1000)
       + b"7a0c1e4e-1d2b-4c55-9e0e-0a0000000001".ljust(40, b"\0"))
f.write(hdr.ljust(4096, b"\0"))
EOF

# ext8g.img: a second internal disk with data on it (one ext4 partition holding a file).
rm -f img/ext8g.img
truncate -s 8G img/ext8g.img
sgdisk -o -n 1:2048:0 -t 1:8300 -c "1:data" img/ext8g.img >/dev/null
mkdir -p img/extroot && echo "QA data that must survive" > img/extroot/keep.txt
truncate -s "$(size_of img/ext8g.img 1)" img/ext.img
mkfs.ext4 -q -F -L data -d img/extroot img/ext.img && rm -r img/extroot
put_fs img/ext8g.img 1 img/ext.img

rm -f img/small1g.img img/bios8g.img img/nvme8g.img img/isok8g.img
truncate -s 1G img/small1g.img
truncate -s 8G img/bios8g.img img/nvme8g.img img/isok8g.img

echo "== luks8g.img"; sgdisk -p img/luks8g.img | tail -3
for n in 1 2; do printf "p$n: "; blkid -p -O "$(( $(start_of img/luks8g.img $n) * 512 ))" img/luks8g.img; done
echo "== ext8g.img"; blkid -p -O "$(( $(start_of img/ext8g.img 1) * 512 ))" img/ext8g.img
echo "== sticks"; for s in stick stick-menu; do mtype -i "img/$s.img@@1M" ::/boot/grub/grub.cfg | grep -E '^set default'; done
ls -ls img/
