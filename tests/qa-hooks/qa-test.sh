#!/bin/sh
# QA harness only. Lives in TEST images (qa-hook.tcz in the test stick's and test ISO's cde/), never on a real
# stick. The extension's install script adds this to /opt/bootlocal.sh, which Tiny Core runs as root late in
# the boot. It reads the phase from the results disk (label QARESULT), runs that phase's
# installer tests with the answers piped to stdin, writes every output and exit code to the results disk,
# and powers off. Nobody types anything: tests/qa_auto.py reads the results disk after QEMU exits.
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/usr/sbin:/bin:/usr/bin
export PATH
R=/mnt/qa-results
con() { echo "QA: $*" > /dev/ttyS0; }
say() { con "$*"; echo "$*" >> "$R/qa-test.log"; }
finish() { say "phase $PHASE done, powering off"; sync; umount "$R"; poweroff; exit 0; }

i=0
until DEV=$(blkid -L QARESULT); do
    i=$((i + 1)); [ "$i" -gt 90 ] && { con "no results disk (label QARESULT)"; poweroff; exit 1; }
    sleep 1
done
mkdir -p "$R"; mount "$DEV" "$R" || { con "cannot mount $DEV"; poweroff; exit 1; }
PHASE=$(tr -d '\r\n' < "$R/phase.txt")
TCE=$(readlink /etc/sysconfig/tcedir)
QADIR=$R/qa                     # qa_auto.py puts the installed disk's hook (disk-mydata.tgz) there
STICKPART=$(blkid -L TINYCOREPUR || true)
STICK=$(awk -v d="$STICKPART" '$1 == d { print $2; exit }' /proc/mounts)
say "stick test hook, phase $PHASE, tce dir $TCE, stick ${STICKPART:-none} at ${STICK:-?}, cde $(cat /etc/sysconfig/cde 2>/dev/null)"

# dev MODEL: the sdX whose sysfs model is MODEL (QEMU pads it with spaces)
dev() { for d in /sys/block/sd*; do [ "$(sed 's/ *$//' "$d/device/model")" = "$1" ] && basename "$d"; done; }
disk_of_part() { basename "$(dirname "$(readlink -f "/sys/class/block/$(basename "$1")")")"; }
# t NAME ANSWERS ARGS...: run tc-install-disk as root, ANSWERS on stdin; output + EXIT=<code> in NAME.txt
t() {
    name=$1 ans=$2; shift 2
    say "test $name: tc-install-disk $*   (stdin: $(printf "$ans" | tr '\n' '|'))"
    printf "$ans" | tc-install-disk "$@" > "$R/$name.txt" 2>&1
    rc=$?
    printf '\nEXIT=%s\n' "$rc" >> "$R/$name.txt"     # own line: the last prompt has no newline
    say "test $name: exit $rc"
}
newest_log() { ls -t /mnt/*/tc-install/logs/*.log /tmp/tc-install-logs/*.log 2>/dev/null | head -1; }
efi() {
    [ -d /sys/firmware/efi ] || return 0
    [ -e /usr/local/tce.installed/efibootmgr ] || su tc -c "tce-load -i '$(dirname "$(cat /etc/sysconfig/cde)")/optional/efibootmgr.tcz'" > /dev/null 2>&1
    grep -q ' /sys/firmware/efi/efivars ' /proc/mounts || mount -t efivarfs efivarfs /sys/firmware/efi/efivars
}
# old_entry DISK: the firmware entry of the "old system" on the disk's first partition, as on the real laptop.
# Made in the same boot that needs it: OVMF drops HD() entries that are not in QEMU's bootindex list.
old_entry() {
    efi
    efibootmgr -q -c -d "/dev/$1" -p 1 -L "Old Linux" -l '\EFI\oldlinux\grubx64.efi' > "$R/$PHASE-0-efi-before.txt" 2>&1
    efibootmgr -v >> "$R/$PHASE-0-efi-before.txt" 2>&1
}
wait_x() { n=0; until pidof flwm > /dev/null; do n=$((n + 1)); [ "$n" -gt 240 ] && return 1; sleep 1; done; return 0; }
# after DISK PFX NAME: what the install left on DISK; then the QA report hook for its next boot
# (tce/mydata.tgz, and console=ttyS0 on the kernel lines; the installed files are kept as *.installed).
after() {
    d=$1 p=$2
    {
        efi
        [ -d /sys/firmware/efi ] && { echo "## efibootmgr -v"; efibootmgr -v; }
        echo "## sgdisk -p /dev/$d"; sgdisk -p "/dev/$d"
        echo "## blkid"; blkid -c /dev/null | grep "/dev/$d"
        mkdir -p /mnt/q /mnt/e; mount "/dev/${p}2" /mnt/q; mount "/dev/${p}1" /mnt/e
        echo "## ext4: ls -l /mnt/q/boot /mnt/q/tce"; ls -l /mnt/q/boot /mnt/q/tce
        echo "## extensions in /tce/optional: $(ls /mnt/q/tce/optional/*.tcz | wc -l)"
        echo "## onboot.lst has tc-auto-install.tcz: $(grep -c '^tc-auto-install.tcz$' /mnt/q/tce/onboot.lst)"
        echo "## marker: $(ls /mnt/q/tce/tc-auto-install.verify-pending 2>&1)"
        echo "## ESP files"; find /mnt/e
        echo "## ESP EFI/BOOT/grub.cfg"; cat /mnt/e/EFI/BOOT/grub.cfg
        [ -f /mnt/q/boot/extlinux/extlinux.conf ] && { echo "## extlinux.conf"; cat /mnt/q/boot/extlinux/extlinux.conf; }
        echo "## md5 ESP BOOTX64.EFI vs medium"; md5sum /mnt/e/EFI/BOOT/BOOTX64.EFI; cat "$(dirname "$(dirname "$(cat /etc/sysconfig/cde)")")/tc-install/BOOTX64.EFI.md5.txt"
    } > "$R/$3-after.txt" 2>&1
    {
        cp "$QADIR/disk-mydata.tgz" /mnt/q/tce/mydata.tgz
        for f in /mnt/e/EFI/BOOT/grub.cfg /mnt/q/boot/extlinux/extlinux.conf; do
            [ -f "$f" ] || continue
            cp "$f" "$f.installed"
            sed -i '/tce=UUID=/ s/$/ console=tty0 console=ttyS0,115200/' "$f"
            diff "$f.installed" "$f"
        done
        umount /mnt/q /mnt/e && echo "QA hook added"
    } > "$R/$3-qa-hook.txt" 2>&1
}
stickdisk=""
[ -n "$STICKPART" ] && stickdisk=$(disk_of_part "$STICKPART")
say "devices: $(for d in /sys/block/sd* /sys/block/nvme*; do [ -e "$d" ] && printf '%s=%s ' "$(basename $d)" "$(sed 's/ *$//' $d/device/model)"; done) stick=$stickdisk"
echo "tc-install-disk: $(command -v tc-install-disk)" > "$R/$PHASE-which.txt"

case "$PHASE" in
A)
    HP=$(dev HPQA-LUKS-8G); SMALL=$(dev QA-SMALL-1G)
    old_entry "$HP"
    t A1-check        ""                       --check
    t A2-auto-dry     ""
    t A3-typo         ""                       "--disk/dev/$HP"
    t A4-positional   ""                       "/dev/$HP" --install
    t A5-no-erase     "/dev/$HP\nerase\n"      --install
    t A6-wrong-device "/dev/${HP}x\n"          --install
    t A7-boot-stick   ""                       --disk "/dev/$stickdisk" --install
    t A8-1gb-disk     ""                       --disk "/dev/$SMALL" --install
    t A9-partition    ""                       --disk "/dev/${HP}1" --install
    t A10-verify      ""                       --verify
    say "test A11: sh $STICK/tc-install/tc-auto-install.sh --disk /dev/$HP (the stick path, dry run)"
    sh "$STICK/tc-install/tc-auto-install.sh" --disk "/dev/$HP" > "$R/A11-stick-path.txt" 2>&1
    printf '\nEXIT=%s\n' "$?" >> "$R/A11-stick-path.txt"
    wait_x; sleep 20
    { echo "## X: flwm $(pidof flwm)"; ps; } > "$R/A12-ps.txt" 2>&1
    mkdir -p "$R/installer-logs"; cp "$STICK"/tc-install/logs/* "$R/installer-logs/"
    ;;
M)
    # The stick was booted with the "Install Tiny Core" entry: the desktop should open the guided installer.
    n=0
    while :; do
        L=$(newest_log)
        [ -n "$L" ] && grep -q '=== \[4/9\]' "$L" && break
        n=$((n + 1)); [ "$n" -gt 400 ] && break
        sleep 1
    done
    sleep 5
    say "M: installer log ${L:-none} after ${n} s"
    { echo "## cmdline: $(cat /proc/cmdline)"; ps; } > "$R/M1-ps.txt" 2>&1
    cp "$L" "$R/M1-log.txt" 2>/dev/null
    for p in $(ps | awk '/[t]c-install-disk/ { print $1 }'); do kill "$p"; done
    ;;
R)
    # Reinstall: the stick booted with its Install entry next to a disk that already holds a Tiny Core install
    # (tce dir with onboot.lst and extensions, a mydata.tgz backup). The stick must load nothing from that disk.
    n=0
    while :; do
        L=$(newest_log)
        [ -n "$L" ] && grep -qE '=== \[4/9\]|^ABORT' "$L" && break
        n=$((n + 1)); [ "$n" -gt 400 ] && break
        sleep 1
    done
    sleep 5
    say "R: installer log ${L:-none} after ${n} s"
    OLD=$(dev HPQA-REINSTALL)
    lp=$(awk '$2 == "/tmp/tcloop/tc-auto-install" { print $1; exit }' /proc/mounts)
    {
        echo "cmdline: $(cat /proc/cmdline)"
        echo "tcedir: $TCE"
        echo "old disk: $OLD"
        echo "## mounted from the old disk"; grep "^/dev/$OLD" /proc/mounts; echo "## end"
        echo "restored marker: $([ -e /home/tc/qa-restored-marker ] && echo yes || echo no)"
        echo "tc-auto-install.tcz: $(cat "/sys/block/${lp#/dev/}/loop/backing_file" 2>&1)"
        echo "## processes"; ps | grep -E 'aterm|tc-install-disk' | grep -v grep
    } > "$R/R1-state.txt" 2>&1
    cp "$L" "$R/R1-log.txt" 2>/dev/null
    for p in $(ps | awk '/[t]c-install-disk/ { print $1 }'); do kill "$p"; done
    ;;
B)
    HP=$(dev HPQA-LUKS-8G)
    old_entry "$HP"
    before=$(newest_log)
    # The real laptop's accident: its terminal was closed during the install. Here the whole process group
    # gets SIGHUP in stage 6 (wiping and formatting), and the reader of its output (cat) dies with it.
    say "test B1 as tc: sudo tc-install-disk --install (stdin: /dev/$HP|ERASE|), SIGHUP to its process group in stage 6"
    setsid sh -c "printf '/dev/$HP\nERASE\n' | su tc -c 'sudo tc-install-disk --install' 2>&1 | cat > $R/B1-screen.txt" &
    PG=$!
    n=0
    while :; do
        L=$(newest_log)
        [ -n "$L" ] && [ "$L" != "$before" ] && grep -q '=== \[6/9\]' "$L" && break
        n=$((n + 1)); [ "$n" -gt 400 ] && break
        sleep 1
    done
    ps > "$R/B1-ps-before-hup.txt" 2>&1
    kill -HUP -"$PG" 2>> "$R/qa-test.log"
    say "B1: SIGHUP sent to process group $PG after ${n} s; log $L"
    sleep 3
    ps > "$R/B1-ps-after-hup.txt" 2>&1
    n=0
    until grep -q '^Installed\.\|^ABORT' "$L"; do
        n=$((n + 1)); [ "$n" -gt 900 ] && break
        sleep 1
    done
    sleep 3
    say "B1: log finished after ${n} more s"
    cp "$L" "$R/B1-log.txt"
    after "$HP" "$HP" B2
    ;;
F)
    D=$(dev QA-BIOS-8G)
    t F1-install "/dev/$D\n" --disk "/dev/$D" --install --bios --home
    after "$D" "$D" F2
    ;;
H)
    EXT=$(dev QA-EXT4-8G)
    NV=$(basename /sys/block/nvme*)
    t H1-auto   ""                        --install
    t H2-check  ""                        --check
    # Guided: it asks which disk (nvme), then the device name; no ERASE (blank disk); EOF at the last prompt
    # means no reboot.
    t H3-guided "/dev/$NV\n/dev/$NV\n"    --guided --install
    after "$NV" "${NV}p" H4
    ;;
K)
    # The ISO booted as a CD under legacy BIOS: read-only medium, logs in /tmp, extlinux added by itself.
    D=$(dev QA-ISO-8G)
    t K1-auto-dry ""
    t K2-install  "/dev/$D\n" --install
    mkdir -p "$R/installer-logs"; cp /tmp/tc-install-logs/* "$R/installer-logs/" 2>/dev/null
    after "$D" "$D" K3
    ;;
W)
    # Wi-Fi and Bluetooth on the stick (normal boot entry). QEMU has no Wi-Fi or Bluetooth device, so this proves
    # the parts that need none: every extension loads, the drivers load, the firmware files sit where udev's
    # firmware.sh looks, bluetoothd runs, and tc-wireless finds no Wi-Fi device and opens no window.
    wait_x
    n=0
    until grep -qE 'no wireless device|left alone|asking for the Wi-Fi menu|^connected' /tmp/tc-wireless.log 2>/dev/null; do
        n=$((n + 1)); [ "$n" -gt 90 ] && break
        sleep 1
    done
    sleep 3
    # Booted without a network card (-nic none): 15 s after tc-wireless the desktop opens the Network check.
    m=0
    until grep -q 'opening the Network check window' /tmp/tc-wireless.log 2>/dev/null; do
        m=$((m + 1)); [ "$m" -gt 60 ] && break
        sleep 1
    done
    sleep 3
    {
        echo "## tc-wireless after ${n} s (+${m} s)"; cat /tmp/tc-wireless.log
        echo "## processes"; ps | grep -E 'bluetoothd|dbus-daemon|aterm|wifi' | grep -v grep
        echo "## tc-net"; su tc -c tc-net; echo "TCNET_EXIT=$?"
        echo "bluetoothd pid: $(pidof bluetoothd)"
        echo "filetool.lst has var/lib/bluetooth: $(grep -cx 'var/lib/bluetooth' /opt/.filetool.lst)"
        echo "## bluetoothctl show"; su tc -c "timeout 15 bluetoothctl show" 2>&1
    } > "$R/W1-wireless.txt" 2>&1
    {
        L="$(dirname "$(cat /etc/sysconfig/cde)")/onboot.lst"
        echo "onboot.lst: $L, $(grep -c . "$L") entries"
        for e in $(tr -d '\r' < "$L"); do [ -e "/usr/local/tce.installed/${e%.tcz}" ] || echo "NOT LOADED: $e"; done
        for e in wireless-$(uname -r) bluetooth-$(uname -r) wpa_supplicant-dbus wireless_tools; do
            echo "dependency $e: $([ -e "/usr/local/tce.installed/$e" ] && echo loaded || echo MISSING)"
        done
        echo "## commands"; for c in wifi.sh wpa_supplicant iwconfig iwlist bluetoothctl; do echo "$c: $(command -v $c)"; done
    } > "$R/W2-extensions.txt" 2>&1
    {
        for m in iwlwifi ath9k ath10k_pci ath11k_pci rtw88_8822ce rtw89_8852ae brcmfmac mt7921e mwifiex_pcie btusb btintel btrtl btmtk; do
            modprobe "$m" > /dev/null 2>&1 && echo "modprobe $m: ok" || echo "modprobe $m: FAILED"
        done
        echo "user-mode firmware loader: $([ -d /sys/class/firmware ] && echo yes || echo no)"
    } > "$R/W3-modules.txt" 2>&1
    {
        # family glob: one or more files expected in /lib/firmware or /usr/local/lib/firmware
        for g in 'iwlwifi-7265D-*.ucode' 'iwlwifi-8265-*.ucode' 'iwlwifi-9260-*.ucode' 'iwlwifi-cc-a0-*.ucode' \
                 'iwlwifi-so-a0-gf-a0*' 'intel/ibt-*' 'ath10k/QCA6174/hw3.0/*' 'ath11k/WCN6855/hw2.0/*' \
                 'qca/rampatch_*' 'rtw88/rtw8822c_fw.bin' 'rtw89/rtw8852a_fw.bin' 'rtl_bt/rtl8822cu_fw.bin' \
                 'brcm/brcmfmac43602-pcie.bin' 'mediatek/WIFI_RAM_CODE_MT7961_1.bin' 'mediatek/BT_RAM_CODE_MT7961_1_2_hdr.bin' \
                 'mrvl/pcie8897_uapsta.bin' 'regulatory.db'; do
            c=0
            for d in /lib/firmware /usr/local/lib/firmware; do for f in $d/$g; do [ -e "$f" ] && c=$((c + 1)); done; done
            echo "firmware $g: $c"
        done
    } > "$R/W4-firmware.txt" 2>&1
    ;;
*)
    # Other phases boot an installed disk. If this stick hook runs there, the stick was booted.
    say "STICK HOOK RAN in phase $PHASE: this boot came from the USB stick"
    echo "stick booted in phase $PHASE" > "$R/stick-booted.txt"
    ;;
esac
finish
