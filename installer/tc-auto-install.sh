#!/bin/sh
# tc-auto-install.sh: install Tiny Core Linux (TinyCorePure64 17.0) from this USB stick or ISO to a whole disk.
# Part of tinycore-autoinstall (GPL-2.0). Unofficial; not made or endorsed by the Tiny Core Linux project.
#
# Booted from the stick, the extension tc-auto-install.tcz puts this script on the PATH as tc-install-disk.
# It is also on the stick as tc-install/tc-auto-install.sh. Run it as root:
#
#   sudo tc-install-disk                report the machine and its disks, pick the target, print the plan
#                                       (a dry run: nothing is written)
#   sudo tc-install-disk --install      the same, then erase the target and install (you type its name first)
#   sudo tc-install-disk --verify       on the installed system: check that it really runs from that disk
#
#   --disk /dev/sdX   choose the target yourself (needed when the machine has more than one internal disk)
#   --check           only the machine and disk report, no plan
#   --home            keep /home and /opt on the disk as well, so files survive a reboot without Backup
#   --bios            also make the disk boot on legacy BIOS (automatic when the stick was booted in BIOS mode)
#   --guided          interactive: asks for the disk when there is a choice and waits at the end
#                     (what the stick's "Install Tiny Core" boot menu entry runs)
#
# What --install writes to the WHOLE target disk (every old partition and signature is wiped first):
#   GPT partition 1: ESP, 256 MiB FAT32: \EFI\BOOT\BOOTX64.EFI (GRUB) and \EFI\BOOT\grub.cfg
#   GPT partition 2: ext4, the rest: /boot/vmlinuz64, /boot/corepure64.gz, /tce/optional/*, /tce/onboot.lst
# grub.cfg boots the kernel with tce=UUID=<ext4 uuid>. It adds a "Tiny Core" UEFI boot entry and deletes
# entries that point at partitions which no longer exist (the old system's boot entry).
#
# Safety: it never picks a USB disk or the disk it booted from by itself, refuses disks under 2 GB, and
# installs only after you type the device name, plus ERASE when the disk holds any filesystem or
# encrypted volume. Every step is logged (tc-install/logs/ on the stick, or /tmp/tc-install-logs).
set -eu

MODE=plan                 # check | plan | install | verify
GUIDED=0
DISK=""
BIOS=0
HOMEP=0
ARGERR=""
WROTE=0                   # 1 once anything on the target has been changed
MNT=/mnt/tc-install-root
EMNT=/mnt/tc-install-esp
MIN_BYTES=2000000000      # 2 GB
MARK=tc-auto-install.verify-pending
LOG=/dev/null
ME=tc-install-disk
case "$0" in */tc-auto-install.sh) ME="sh $0" ;; esac

# Output goes to the log first, then to the screen. Writing to a closed terminal is not an error, so the
# install keeps going when its window is closed (see stage 4).
say() {
    printf '%s\n' "$*" >> "$LOG" 2>/dev/null || true
    printf '%s\n' "$*" 2>/dev/null || true
}
stage() { say ""; say "=== [$1/9] $2"; }
pause_end() {
    [ "$GUIDED" = 1 ] || return 0
    printf '\nPress Enter to close this window. ' 2>/dev/null || true
    read -r _ 2>/dev/null || true
}
die() {
    say ""
    say "ABORT: $*"
    if [ "$WROTE" = 1 ]; then
        say "The target disk was being changed and is now incomplete. Fix the cause and run the install again;"
        say "it starts over from a blank disk."
    elif [ "$MODE" != verify ]; then
        say "Nothing was written to any disk."
    fi
    [ "$LOG" = /dev/null ] || say "Log: $LOG"
    pause_end
    exit 1
}
usage() {
    say "usage: sudo $ME [--install] [--disk /dev/sdX] [--home] [--bios]"
    say "       sudo $ME --check | --verify"
    say "  without --install it only prints what it would do (dry run)"
}

# run CMD ARGS...: print it; in a real run, run it and log its output; stop on failure.
run() {
    say "+ $*"
    [ "$MODE" = install ] || return 0
    out=$(mktemp)
    if "$@" >"$out" 2>&1; then rc=0; else rc=$?; fi
    sed 's/^/    /' "$out" >> "$LOG" 2>/dev/null || true
    sed 's/^/    /' "$out" 2>/dev/null || true
    rm -f "$out"
    [ "$rc" = 0 ] || die "command failed (exit $rc): $*"
}

# run_soft: the same, but a failure is only a warning (firmware boot entries; the fallback path still boots).
run_soft() {
    say "+ $*"
    [ "$MODE" = install ] || return 0
    out=$(mktemp)
    if "$@" >"$out" 2>&1; then rc=0; else rc=$?; fi
    sed 's/^/    /' "$out" >> "$LOG" 2>/dev/null || true
    sed 's/^/    /' "$out" 2>/dev/null || true
    rm -f "$out"
    [ "$rc" = 0 ] || say "WARNING: exit $rc from: $* (continuing; the disk still boots through \\EFI\\BOOT\\BOOTX64.EFI)"
    return 0
}

# write_file PATH < CONTENT: print the content; in a real run, write it.
write_file() {
    content=$(cat)
    say "+ write $1:"
    printf '%s\n' "$content" | sed 's/^/    | /' >> "$LOG" 2>/dev/null || true
    printf '%s\n' "$content" | sed 's/^/    | /' 2>/dev/null || true
    [ "$MODE" = install ] || return 0
    printf '%s\n' "$content" > "$1" || die "could not write $1"
}

human() { awk -v b="$1" 'BEGIN { if (b >= 1e9) printf "%.1f GB", b / 1e9; else printf "%.0f MB", b / 1e6 }'; }

# disk_of DEV: the whole-disk name holding DEV (sdb1 -> sdb, nvme0n1p2 -> nvme0n1), from sysfs.
disk_of() {
    d=${1#/dev/}
    [ -n "$d" ] || return 0
    if [ -d "/sys/block/$d" ]; then echo "$d"; return 0; fi
    p=$(readlink -f "/sys/class/block/$d" 2>/dev/null) || return 0
    [ -n "$p" ] && basename "$(dirname "$p")"
    return 0
}

# mount_source PATH: the device mounted at the longest mount point that contains PATH.
mount_source() {
    awk -v p="$1/" '{ m = $2 "/"; if (index(p, m) == 1 && length(m) > best) { best = length(m); dev = $1 } }
                    END { print dev }' /proc/mounts
}

bytes_of() { echo $(( $(cat "/sys/class/block/$1/size") * 512 )); }
parts_of() { ls "/sys/block/$1" | grep "^$1" || true; }
bus_of() {
    case "$(readlink -f "/sys/block/$1" 2>/dev/null)" in
        */usb*) echo usb ;; */nvme*) echo nvme ;; */virtio*) echo virtio ;; */mmc*) echo mmc ;;
        */ata*) echo sata ;; *) echo other ;;
    esac
}
model_of() {
    v=$(sed 's/ *$//' "/sys/block/$1/device/vendor" 2>/dev/null || true)
    m=$(sed 's/ *$//' "/sys/block/$1/device/model" 2>/dev/null || true)
    case "$m" in "") m=unknown ;; esac
    case "$v" in ""|ATA|NVMe) echo "$m" ;; *) echo "$v $m" ;; esac
}
fs_type() { blkid -c /dev/null -o value -s TYPE "/dev/$1" 2>/dev/null || true; }
fs_label() { blkid -c /dev/null -o value -s LABEL "/dev/$1" 2>/dev/null || true; }

# Every real disk the kernel sees (no loop, ram, optical, device-mapper or eMMC boot areas).
all_disks() {
    for d in /sys/block/*; do
        n=${d##*/}
        case "$n" in loop*|ram*|zram*|sr*|fd*|dm-*|md*|nbd*|mmcblk*boot*|mmcblk*rpmb) continue ;; esac
        [ -e "$d/device" ] || continue
        echo "$n"
    done
}

# describe NAME: one line per partition with size, filesystem and label; sets DATA and ENCRYPTED.
describe() {
    DATA=""
    ENCRYPTED=""
    list=$(parts_of "$1")
    [ -n "$list" ] || list=$1          # no partitions: look for a filesystem on the whole disk
    found=0
    for p in $list; do
        t=$(fs_type "$p")
        [ "$p" = "$1" ] && [ -z "$t" ] && continue
        found=1
        l=$(fs_label "$p")
        note=""
        case "$t" in crypto_LUKS|BitLocker) note="  (encrypted)"; ENCRYPTED="$ENCRYPTED /dev/$p" ;; esac
        [ -n "$t" ] && DATA="$DATA /dev/$p($t)"
        say "      /dev/$p  $(human "$(bytes_of "$p")")  ${t:-no filesystem}${l:+  label \"$l\"}$note"
    done
    [ "$found" = 1 ] || say "      (no partitions, no filesystem)"
    return 0
}

is_boot_disk() { for b in $BOOT_DISKS; do [ "$b" = "$1" ] && return 0; done; return 1; }

# A disk the script may pick by itself: not the boot disk, 2 GB or more, not USB, not removable.
eligible() {
    is_boot_disk "$1" && return 1
    [ "$(bytes_of "$1")" -ge "$MIN_BYTES" ] || return 1
    [ "$(bus_of "$1")" != usb ] || return 1
    [ "$(cat "/sys/block/$1/removable" 2>/dev/null || echo 0)" = 0 ] || return 1
    return 0
}

# find_ext NAME: the .tcz on the install medium (cde/optional on the ISO, tce/optional on older sticks).
find_ext() {
    for d in "$MEDIUM/cde/optional" "$MEDIUM/tce/optional"; do
        [ -f "$d/$1.tcz" ] && { echo "$d/$1.tcz"; return 0; }
    done
    return 1
}

# load_ext NAME...: load extensions from the medium as the tc user (tce-load refuses root).
load_ext() {
    for e in "$@"; do
        if [ -e "/usr/local/tce.installed/$e" ]; then
            say "  $e is already loaded"
            continue
        fi
        f=$(find_ext "$e") || die "the medium has no $e.tcz"
        run su "$TCUSER" -c "tce-load -i '$f'"
    done
}

# find_medium: the folder holding boot/vmlinuz64, cde/ and tc-install/ (the stick or the ISO).
find_medium() {
    here=$(cd -P "$(dirname "$0")" 2>/dev/null && pwd -P) || here=""
    if [ -n "$here" ] && [ -f "$here/BOOTX64.EFI" ] && [ -f "$here/../boot/vmlinuz64" ]; then
        MEDIUM=$(dirname "$here")
        return 0
    fi
    if [ -s /etc/sysconfig/cde ]; then           # tce-setup writes <medium>/cde/optional there at boot
        m=$(cat /etc/sysconfig/cde)
        m=${m%/}; m=${m%/cde/optional}
        [ -f "$m/tc-install/BOOTX64.EFI" ] && { MEDIUM=$m; return 0; }
    fi
    found=""
    for m in /mnt/*; do
        [ -f "$m/tc-install/BOOTX64.EFI" ] && [ -f "$m/boot/vmlinuz64" ] && found="$found $m"
    done
    set -- $found
    [ $# = 1 ] && { MEDIUM=$1; return 0; }
    return 1
}

# ---------------------------------------------------------------------------------------------------------
while [ $# -gt 0 ]; do
    case "$1" in
        --disk) if [ $# -ge 2 ]; then DISK=$2; shift 2; else ARGERR="--disk needs a device, e.g. --disk /dev/sda"; shift; fi ;;
        --disk=*) DISK=${1#--disk=}; shift ;;
        --install) [ "$MODE" = plan ] && MODE=install; shift ;;
        --dry-run) MODE=dry; shift ;;
        --check) MODE=check; shift ;;
        --verify) MODE=verify; shift ;;
        --guided) GUIDED=1; shift ;;
        --home) HOMEP=1; shift ;;
        --bios) BIOS=1; shift ;;
        -h|--help) usage; exit 0 ;;
        --disk/*) ARGERR="unknown option: $1. Did you mean: --disk ${1#--disk} (with a space)?"; shift ;;
        -disk|-d) ARGERR="unknown option: $1. Did you mean: --disk ${2:-/dev/sdX}?"; shift ;;
        /dev/*) ARGERR="unexpected argument: $1. Did you mean: --disk $1 ?"; shift ;;
        *) ARGERR="unknown option: $1"; shift ;;
    esac
done
[ "$MODE" = dry ] && MODE=plan      # --dry-run wins over --install, whatever the order

# ---------------------------------------------------------------------------------------------------------
# --verify: run on the installed system after it booted from the disk.
verify() {
    TCEDIR=$(readlink /etc/sysconfig/tcedir 2>/dev/null || true)
    if [ -n "$TCEDIR" ] && [ -w "$TCEDIR" ]; then LOG=$TCEDIR/tc-auto-install-verify.log; else LOG=/tmp/tc-auto-install-verify.log; fi
    say "tc-auto-install --verify, $(date)"
    FAILS=0
    pass() { say "  ok    $*"; }
    fail() { say "  FAIL  $*"; FAILS=$((FAILS + 1)); }
    note() { say "  note  $*"; }
    UUID=$(sed -n 's/.*tce=UUID=\([0-9A-Fa-f-]*\).*/\1/p' /proc/cmdline)
    if [ -z "$UUID" ]; then
        fail "this system was not started from an installed disk (no tce=UUID= in /proc/cmdline)"
        say ""; say "NOT VERIFIED. Boot the installed disk (USB stick removed) and run it again."
        say "Log: $LOG"; pause_end; exit 1
    fi
    DEV=$(blkid -c /dev/null -l -t "UUID=$UUID" -o device 2>/dev/null || true)
    [ -n "$DEV" ] && pass "the boot's tce=UUID=$UUID is $DEV" || fail "no partition has the UUID $UUID from the kernel command line"
    MP=$(awk -v d="$DEV" '$1 == d { print $2; exit }' /proc/mounts)
    if [ -n "$DEV" ] && [ "$TCEDIR" = "$MP/tce" ]; then pass "the tce dir in use is $TCEDIR, on $DEV"
    else fail "the tce dir in use is '${TCEDIR:-none}', not $MP/tce on ${DEV:-?}"; fi
    D=$(disk_of "$DEV")
    if [ -n "$D" ]; then
        B=$(bus_of "$D")
        say "        disk: /dev/$D, $(model_of "$D"), $(human "$(bytes_of "$D")"), $B"
        [ "$B" != usb ] && pass "/dev/$D is an internal disk" || note "/dev/$D is a USB disk"
    fi
    if [ -f "$TCEDIR/onboot.lst" ]; then
        missing=""
        for e in $(tr -d '\r' < "$TCEDIR/onboot.lst"); do
            [ -e "/usr/local/tce.installed/${e%.tcz}" ] || missing="$missing $e"
        done
        [ -z "$missing" ] && pass "all $(grep -c . "$TCEDIR/onboot.lst") extensions in onboot.lst are loaded" \
                          || fail "extensions in onboot.lst that did not load:$missing"
    fi
    if [ -d /sys/firmware/efi ]; then
        grep -q ' /sys/firmware/efi/efivars ' /proc/mounts || mount -t efivarfs efivarfs /sys/firmware/efi/efivars 2>/dev/null || true
        command -v efibootmgr >/dev/null || su "$(cat /etc/sysconfig/tcuser 2>/dev/null || echo tc)" -c "tce-load -i efibootmgr" >/dev/null 2>&1 || true
        if command -v efibootmgr >/dev/null; then
            cur=$(efibootmgr 2>/dev/null | sed -n 's/^BootCurrent: *//p')
            label=$(efibootmgr 2>/dev/null | sed -n "s/^Boot$cur[* ] *//p" | sed 's/\t.*//')
            case "$label" in
                "Tiny Core"*) pass "the firmware started the \"Tiny Core\" entry (Boot$cur)" ;;
                *) note "the firmware started Boot$cur \"$label\", not the \"Tiny Core\" entry (the disk still booted)" ;;
            esac
        else
            note "efibootmgr is not available: boot entry not checked"
        fi
    else
        note "started in legacy BIOS mode (extlinux)"
    fi
    case " $(cat /proc/cmdline) " in
        *" home="*) grep -q ' /home ' /proc/mounts && pass "/home is on the disk: files in /home/tc survive a reboot" \
                                                   || fail "home= is set but /home is not mounted from the disk" ;;
        *) note "files in /home/tc survive a reboot only if you pick Backup at shutdown (saved to $TCEDIR/mydata.tgz)" ;;
    esac
    say ""
    if [ "$FAILS" = 0 ]; then
        say "VERIFIED: Tiny Core is running from $DEV on /dev/$D ($(model_of "$D"))."
        rm -f "$TCEDIR/$MARK"
        say "Log: $LOG"; pause_end; exit 0
    fi
    say "NOT VERIFIED: $FAILS check(s) failed (see FAIL above)."
    say "Log: $LOG"; pause_end; exit 1
}
if [ "$MODE" = verify ]; then
    [ "$(id -u)" = 0 ] || { echo "run it as root: sudo $ME --verify"; exit 1; }
    [ -z "$ARGERR" ] || { echo "ABORT: $ARGERR"; exit 1; }
    verify
fi

# ---------------------------------------------------------------------------------------------------------
MEDIUM=""
find_medium || true
LOGDIR=/tmp/tc-install-logs
if [ -n "$MEDIUM" ] && mkdir -p "$MEDIUM/tc-install/logs" 2>/dev/null && [ -w "$MEDIUM/tc-install/logs" ]; then
    LOGDIR=$MEDIUM/tc-install/logs
fi
mkdir -p "$LOGDIR"
LOG=$LOGDIR/tc-auto-install-$(date +%Y%m%d-%H%M%S).log
: > "$LOG"

say "tc-auto-install, $(date)"
say "command: $ME $([ "$MODE" = install ] && echo '--install ')$([ "$MODE" = check ] && echo '--check ')${DISK:+--disk $DISK }$([ "$HOMEP" = 1 ] && echo '--home ')$([ "$BIOS" = 1 ] && echo '--bios ')$([ "$GUIDED" = 1 ] && echo '--guided')"
[ -z "$ARGERR" ] || { usage; die "$ARGERR"; }
case "$MODE" in
    plan) say "DRY RUN: every command is printed and none is run. Nothing will be changed. Add --install to install." ;;
    check) say "CHECK: report only. Nothing will be changed." ;;
esac

# ---------------------------------------------------------------------------------------------------------
stage 1 "Checks: root, the install medium, this machine"
[ "$(id -u)" = 0 ] || die "run it as root: sudo $ME ..."
TCUSER=$(cat /etc/sysconfig/tcuser 2>/dev/null || echo tc)
[ -n "$MEDIUM" ] || die "cannot find the install medium (the stick or ISO with tc-install/). Boot from it and run again."
for f in boot/vmlinuz64 boot/corepure64.gz cde/onboot.lst tc-install/BOOTX64.EFI tc-install/BOOTX64.EFI.md5.txt; do
    [ -f "$MEDIUM/$f" ] || die "the medium is missing $f (looked in $MEDIUM)"
done
ls "$MEDIUM"/cde/optional/*.tcz >/dev/null 2>&1 || die "the medium has no cde/optional/*.tcz"
for e in gdisk util-linux dosfstools efibootmgr syslinux; do
    find_ext "$e" >/dev/null || die "the medium has no $e.tcz in cde/optional or tce/optional"
done
( cd "$MEDIUM/tc-install" && md5sum -c BOOTX64.EFI.md5.txt >/dev/null 2>&1 ) || die "tc-install/BOOTX64.EFI does not match its md5"
say "  medium:   $MEDIUM (files present, BOOTX64.EFI md5 ok)"
if [ -d /sys/firmware/efi ]; then
    say "  firmware: UEFI (this boot came through UEFI)"
else
    say "  firmware: legacy BIOS (no /sys/firmware/efi)"
    if [ "$BIOS" = 0 ]; then
        BIOS=1
        say "            so the disk gets extlinux as well and boots the same way (--bios is on)"
    fi
fi
say "  memory:   $(awk '/^MemTotal:/ { printf "%d MB", $2 / 1024 }' /proc/meminfo)"

# ---------------------------------------------------------------------------------------------------------
stage 2 "Disks"
MEDIUM_DISK=$(disk_of "$(mount_source "$MEDIUM")")
BOOT_DISKS=$MEDIUM_DISK
# The tce dir in use (tc-config links it) is never a target either. The stick's menu entries boot with
# tce=/tce norestore, so it is /tmp/tce there; a tce dir on another disk means this boot loaded extensions
# from that disk (an older install, found by Tiny Core's tce dir scan), and erasing it would pull them away.
TCEDIR=$(readlink /etc/sysconfig/tcedir 2>/dev/null || true)
TCE_DISK=""
case "$TCEDIR" in /mnt/*) TCE_DISK=$(disk_of "$(mount_source "$TCEDIR")"); BOOT_DISKS="$BOOT_DISKS $TCE_DISK" ;; esac
TCE_HINT="restart from the stick's menu (its entries never load anything from the computer's disks)"
CANDIDATES=""
for n in $(all_disks); do
    tag=""
    if [ -n "$TCE_DISK" ] && [ "$n" = "$TCE_DISK" ] && [ "$n" != "$MEDIUM_DISK" ]; then
        tag="  <- this boot loaded extensions from it ($TCEDIR), so not a target now: $TCE_HINT"
    elif is_boot_disk "$n"; then tag="  <- booted from this one, never a target"
    elif eligible "$n"; then tag="  <- can be the target"; CANDIDATES="$CANDIDATES $n"
    elif [ "$(bytes_of "$n")" -lt "$MIN_BYTES" ]; then tag="  (under 2 GB)"
    else tag="  (USB or removable: only with --disk)"; fi
    say "  /dev/$n  $(human "$(bytes_of "$n")")  $(bus_of "$n")  $(model_of "$n")$tag"
    describe "$n"
done
set -- $CANDIDATES

if [ -n "$DISK" ]; then
    case "$DISK" in /dev/*) ;; *) die "--disk must be a /dev path, got '$DISK'" ;; esac
    NAME=${DISK#/dev/}
    [ -b "$DISK" ] || die "$DISK is not a block device"
    [ -d "/sys/block/$NAME" ] || die "$DISK is not a whole disk (a partition?). Pass the disk itself, e.g. /dev/sda"
    case "$NAME" in loop*|ram*|zram*|sr*|fd*) die "$DISK is not a real disk" ;; esac
    [ -n "$TCE_DISK" ] && [ "$NAME" = "$TCE_DISK" ] && [ "$NAME" != "$MEDIUM_DISK" ] &&
        die "this boot loaded its extensions from $DISK ($TCEDIR), so it cannot be erased now: $TCE_HINT. Refusing."
    is_boot_disk "$NAME" && die "$DISK is the disk this system booted from (the USB stick). Refusing."
    BYTES=$(bytes_of "$NAME")
    [ "$BYTES" -ge "$MIN_BYTES" ] || die "$DISK is $(human "$BYTES") ($BYTES bytes), under the 2 GB minimum. Refusing."
    say ""
    say "  target: $DISK (from --disk)"
elif [ $# = 1 ]; then
    DISK=/dev/$1
    say ""
    say "  target: $DISK (the only internal disk of 2 GB or more)"
elif [ $# = 0 ]; then
    [ -n "$TCE_DISK" ] && [ "$TCE_DISK" != "$MEDIUM_DISK" ] &&
        die "the only internal disk, /dev/$TCE_DISK, holds the tce dir this boot loaded ($TCEDIR): $TCE_HINT."
    die "no internal disk of 2 GB or more was found. If the target is a USB disk, name it: sudo $ME --disk /dev/sdX"
elif [ "$GUIDED" = 1 ] && [ "$MODE" != check ]; then
    say ""
    printf 'More than one disk can be the target. Type the one to install to (%s): ' "$(for c; do printf '/dev/%s ' "$c"; done | sed 's/ $//')"
    read -r answer || answer=""
    say "  typed: '$answer'"
    ok=0
    for c; do [ "$answer" = "/dev/$c" ] && ok=1; done
    [ "$ok" = 1 ] || die "'$answer' is not one of the disks listed."
    DISK=$answer
else
    [ "$MODE" = check ] || die "more than one internal disk:$(for c; do printf ' /dev/%s' "$c"; done). Pick one: sudo $ME --disk /dev/sdX"
    say ""
    say "  target: more than one candidate:$(for c; do printf ' /dev/%s' "$c"; done). Pick one with --disk."
fi

if [ "$MODE" = check ]; then
    say ""
    [ -n "$DISK" ] && say "CHECK finished. Next, the plan (writes nothing): sudo $ME${DISK:+ --disk $DISK}"
    say "Log: $LOG"
    pause_end
    exit 0
fi

NAME=${DISK#/dev/}
BYTES=$(bytes_of "$NAME")
case "$NAME" in *[0-9]) PFX=${DISK}p ;; *) PFX=$DISK ;; esac
ESP=${PFX}1
ROOT=${PFX}2

# ---------------------------------------------------------------------------------------------------------
stage 3 "The target disk as it is now"
say "  device: $DISK"
say "  model:  $(model_of "$NAME") ($(bus_of "$NAME"))"
say "  size:   $(human "$BYTES") ($BYTES bytes)"
say "  partitions (fdisk -l $DISK):"
fdisk -l "$DISK" > /tmp/tc-install-fdisk.txt 2>&1 || true
sed 's/^/    /' /tmp/tc-install-fdisk.txt >> "$LOG" 2>/dev/null || true
sed 's/^/    /' /tmp/tc-install-fdisk.txt 2>/dev/null || true
say "  contents:"
describe "$NAME"
if [ -n "$DATA" ]; then
    say ""
    say "WARNING: $DISK holds data:$DATA"
    [ -n "$ENCRYPTED" ] && say "WARNING: encrypted:$ENCRYPTED. Once its header is wiped nobody can read it again, not even with the passphrase."
    say "WARNING: everything on $DISK will be erased. Back up anything you need first."
fi

# ---------------------------------------------------------------------------------------------------------
stage 4 "Confirmation"
say "  plan: wipe all of $DISK; new GPT with 1) a 256 MiB EFI system partition and 2) ext4 \"tinycore\" on the rest;"
say "        copy the kernel, the initrd and $(ls "$MEDIUM"/cde/optional/*.tcz "$MEDIUM"/tce/optional/*.tcz 2>/dev/null | wc -l) extensions; GRUB$([ "$BIOS" = 1 ] && echo ' and extlinux'); a \"Tiny Core\" boot entry$([ "$HOMEP" = 1 ] && echo '; /home and /opt kept on the disk')"
if [ "$MODE" != install ]; then
    say "  (dry run) --install would ask you to type: $DISK"
    [ -n "$DATA" ] && say "  (dry run) and then, because the disk holds data: ERASE"
else
    printf 'Type the device name to erase it and install Tiny Core (%s): ' "$DISK"
    read -r answer || answer=""
    say "  typed: '$answer'"
    [ "$answer" = "$DISK" ] || die "the typed text did not match $DISK."
    if [ -n "$DATA" ]; then
        printf 'The data on %s will be destroyed. Type ERASE to go on: ' "$DISK"
        read -r answer || answer=""
        say "  typed: '$answer'"
        [ "$answer" = "ERASE" ] || die "the typed text was not ERASE."
    fi
    # From here a closed window (SIGHUP) or a dead pipe (SIGPIPE) must not stop the install halfway.
    # Commands started from now on inherit the ignored signals.
    trap '' HUP PIPE
    say "  confirmed. From here on, closing this window does not stop the install; the log records every step."
fi

# ---------------------------------------------------------------------------------------------------------
stage 5 "Tools from the medium (gdisk, util-linux, dosfstools$([ "$BIOS" = 1 ] && echo ', syslinux')$([ -d /sys/firmware/efi ] && echo ', efibootmgr'))"
load_ext gdisk util-linux dosfstools
[ "$BIOS" = 1 ] && load_ext syslinux
[ -d /sys/firmware/efi ] && load_ext efibootmgr
if [ "$MODE" = install ]; then
    for t in sgdisk wipefs mkfs.vfat mkfs.ext4 blkid; do
        command -v "$t" >/dev/null || die "$t is still missing after loading the extensions"
    done
fi

# ---------------------------------------------------------------------------------------------------------
stage 6 "Wipe $DISK and partition it: GPT, ESP 256 MiB + ext4"
for m in $(awk -v d="$DISK" 'index($1, d) == 1 { print $2 }' /proc/mounts); do run umount "$m"; done
for s in $(awk -v d="$DISK" 'index($1, d) == 1 { print $1 }' /proc/swaps); do run swapoff "$s"; done
[ "$MODE" = install ] && WROTE=1
for p in $(parts_of "$NAME"); do run wipefs -a "/dev/$p"; done
run wipefs -a "$DISK"
run sgdisk -o "$DISK"
run sgdisk -n 1:2048:+256M -t 1:EF00 -c "1:EFI system partition" \
           -n 2:0:0 -t 2:8300 -c "2:TinyCore" "$DISK"
[ "$BIOS" = 1 ] && run sgdisk -A 2:set:2 "$DISK"
run udevadm settle
if [ "$MODE" = install ]; then
    i=0
    while [ ! -b "$ESP" ] || [ ! -b "$ROOT" ]; do
        i=$((i + 1))
        [ "$i" -le 10 ] || die "$ESP and $ROOT did not appear after partitioning"
        sleep 1
    done
fi
run mkfs.vfat -F 32 -n TCEFI "$ESP"
# ^64bit: extlinux cannot read ext4 with the 64bit feature; a disk under 16 TiB does not need it.
run mkfs.ext4 -F -q -L tinycore -O ^64bit "$ROOT"
if [ "$MODE" = install ]; then
    UUID=$(blkid -c /dev/null -o value -s UUID "$ROOT")
    [ -n "$UUID" ] || die "no UUID on $ROOT after mkfs.ext4"
else
    UUID="<uuid of $ROOT>"
fi
say "  ext4 UUID: $UUID"
say ""
run sgdisk -p "$DISK"

# ---------------------------------------------------------------------------------------------------------
stage 7 "Copy Tiny Core to the ext4 partition"
run mkdir -p "$MNT" "$EMNT"
run mount -t ext4 "$ROOT" "$MNT"
run mount -t vfat "$ESP" "$EMNT"
run mkdir -p "$MNT/boot" "$MNT/tce/optional"
run cp "$MEDIUM/boot/vmlinuz64" "$MEDIUM/boot/corepure64.gz" "$MNT/boot/"
run sh -c "cp '$MEDIUM'/cde/optional/* '$MNT/tce/optional/'"
[ -d "$MEDIUM/tce/optional" ] && run sh -c "cp '$MEDIUM'/tce/optional/* '$MNT/tce/optional/'"
tr -d '\r' < "$MEDIUM/cde/onboot.lst" | write_file "$MNT/tce/onboot.lst"
run cmp "$MEDIUM/boot/vmlinuz64" "$MNT/boot/vmlinuz64"
run cmp "$MEDIUM/boot/corepure64.gz" "$MNT/boot/corepure64.gz"
run sh -c "cd '$MNT/tce/optional' && md5sum -c *.md5.txt | grep -vc ': OK\$' | grep -qx 0 && echo \"all \$(ls *.md5.txt | wc -l) extensions match their md5\""
echo "installed $(date) from $MEDIUM; remove this file after a good first boot" | write_file "$MNT/tce/$MARK"

# ---------------------------------------------------------------------------------------------------------
KARGS="loglevel=3 tce=UUID=$UUID"
[ "$HOMEP" = 1 ] && KARGS="$KARGS home=UUID=$UUID opt=UUID=$UUID"
stage 8 "Boot loader: ESP \\EFI\\BOOT\\BOOTX64.EFI + grub.cfg$([ "$BIOS" = 1 ] && echo ', extlinux')"
run mkdir -p "$EMNT/EFI/BOOT"
run cp "$MEDIUM/tc-install/BOOTX64.EFI" "$EMNT/EFI/BOOT/BOOTX64.EFI"
run cmp "$MEDIUM/tc-install/BOOTX64.EFI" "$EMNT/EFI/BOOT/BOOTX64.EFI"
write_file "$EMNT/EFI/BOOT/grub.cfg" <<EOF
# Written by tc-auto-install on $(date). Read by the BOOTX64.EFI next to it, which loads only this file.
# The ext4 partition is found by the UUID mkfs.ext4 gave it, so a USB stick or another disk cannot match.
search --no-floppy --fs-uuid --set=root $UUID
set default=0
set timeout=5
menuentry "Tiny Core Linux 17.0 (installed disk)" {
    linux  /boot/vmlinuz64 $KARGS
    initrd /boot/corepure64.gz
}
EOF
if [ "$BIOS" = 1 ]; then
    run mkdir -p "$MNT/boot/extlinux"
    run extlinux --install "$MNT/boot/extlinux"
    write_file "$MNT/boot/extlinux/extlinux.conf" <<EOF
DEFAULT tinycore
PROMPT 0
TIMEOUT 50
LABEL tinycore
    KERNEL /boot/vmlinuz64
    INITRD /boot/corepure64.gz
    APPEND $KARGS vga=791
EOF
    run dd if=/usr/local/share/syslinux/gptmbr.bin of="$DISK" bs=440 count=1 conv=notrunc
fi

# ---------------------------------------------------------------------------------------------------------
stage 9 "Firmware boot entries"
if [ ! -d /sys/firmware/efi ]; then
    say "  this system was booted in BIOS mode: no UEFI boot entries to change"
else
    grep -q ' /sys/firmware/efi/efivars ' /proc/mounts || run_soft mount -t efivarfs efivarfs /sys/firmware/efi/efivars
    run_soft efibootmgr -v
    run_soft efibootmgr -c -d "$DISK" -p 1 -L "Tiny Core" -l '\EFI\BOOT\BOOTX64.EFI'
    # An entry whose HD(...,GPT,<partition guid>,...) names a partition that no longer exists on any disk is
    # stale: the old system's boot manager pointed at the old ESP, which the new GPT replaced. Entries
    # without a GPT partition (USB, network, the firmware's own) are left alone.
    if [ "$MODE" != install ]; then
        say "  (dry run) then: delete every entry whose GPT partition GUID is not on any disk any more"
    else
        live=$(blkid -c /dev/null -o value -s PARTUUID | tr 'A-F' 'a-f')
        stale=0
        for n in $(efibootmgr -v 2>/dev/null | sed -n 's/^Boot\([0-9A-Fa-f]\{4\}\).*HD([0-9]*,GPT,\([0-9A-Fa-f-]*\),.*/\1:\2/p'); do
            num=${n%%:*}
            guid=$(echo "${n#*:}" | tr 'A-F' 'a-f')
            if ! echo "$live" | grep -qx "$guid"; then
                say "  Boot$num points at partition $guid, which no longer exists: deleting it"
                run_soft efibootmgr -b "$num" -B
                stale=$((stale + 1))
            fi
        done
        say "  stale entries deleted: $stale"
        run_soft efibootmgr -v
    fi
fi

# ---------------------------------------------------------------------------------------------------------
say ""
say "=== Finish"
[ "$MODE" = install ] && { cp "$LOG" "$MNT/tce/tc-auto-install.log" 2>/dev/null || true; }
run sync
run umount "$EMNT"
run umount "$MNT"
if [ "$MODE" != install ]; then
    say "DRY RUN finished. Nothing was changed. To install: sudo $ME --install${DISK:+ --disk $DISK}$([ "$HOMEP" = 1 ] && echo ' --home')"
    say "Log: $LOG"
    pause_end
    exit 0
fi
say "Installed. Remove the USB stick and restart; the firmware boots $DISK through \\EFI\\BOOT\\BOOTX64.EFI."
say "On the first boot a window checks that Tiny Core runs from the disk (or run: sudo tc-install-disk --verify)."
[ "$HOMEP" = 1 ] || say "Files in /home/tc are kept only if you pick Backup at shutdown (or reinstall with --home)."
say "Log: $LOG"
if [ "$GUIDED" = 1 ]; then
    printf '\nRemove the USB stick, then press Enter to restart (or close this window to stay here). ' 2>/dev/null || true
    if read -r _ 2>/dev/null; then reboot; fi
fi
exit 0
