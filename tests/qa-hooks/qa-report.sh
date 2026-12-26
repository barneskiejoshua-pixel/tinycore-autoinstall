#!/bin/sh
# QA harness only. Copied into an INSTALLED test disk's /tce/mydata.tgz after the install. At that system's
# boot it writes where the boot came from to the results disk (label QARESULT), then powers off.
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/usr/sbin:/bin:/usr/bin
export PATH
R=/mnt/qa-results
con() { echo "QA: $*" > /dev/ttyS0; }
i=0
until DEV=$(blkid -L QARESULT); do
    i=$((i + 1)); [ "$i" -gt 90 ] && { con "no results disk (label QARESULT)"; poweroff; exit 1; }
    sleep 1
done
mkdir -p "$R"; mount "$DEV" "$R" || { con "cannot mount $DEV"; poweroff; exit 1; }
PHASE=$(tr -d '\r\n' < "$R/phase.txt")
TCE=$(readlink /etc/sysconfig/tcedir)
MARK=$TCE/tc-auto-install.verify-pending
con "installed-disk report hook, phase $PHASE"
{
    echo "phase: $PHASE"
    echo "tcedir: $TCE"
    echo "cmdline: $(cat /proc/cmdline)"
    echo "marker at start: $([ -e "$MARK" ] && echo yes || echo no)"
    echo "## mounts"; grep '^/dev/' /proc/mounts
    echo "## blkid"; blkid -c /dev/null
    echo "## models"
    for d in /sys/block/sd* /sys/block/nvme*; do [ -e "$d" ] && echo "$(basename $d) $(sed 's/ *$//' $d/device/model)"; done
    echo "## kernel"; dmesg | grep -m1 'Linux version'
    if [ -d /sys/firmware/efi ]; then
        echo "firmware: UEFI"
        su tc -c "tce-load -i efibootmgr" > /dev/null 2>&1
        grep -q ' /sys/firmware/efi/efivars ' /proc/mounts || mount -t efivarfs efivarfs /sys/firmware/efi/efivars
        echo "## efibootmgr -v"; efibootmgr -v
    else
        echo "firmware: BIOS"
    fi
    S=$(blkid -L TINYCOREPUR)
    echo "## USB stick attached: ${S:-no}"
    # The desktop: wait for the X server and the window manager the tc user's autologin starts.
    n=0
    until pidof Xvesa Xfbdev Xorg > /dev/null && pidof flwm > /dev/null; do
        n=$((n + 1)); [ "$n" -gt 240 ] && break
        sleep 1
    done
    echo "X server pid: $(pidof Xvesa Xfbdev Xorg)  (after ${n} s)"
    echo "flwm pid: $(pidof flwm)"
    # First boot: the desktop hook opens a terminal running tc-install-disk --verify (tc-auto-install.tcz).
    n=0
    while [ -e "$MARK" ] && ! grep -q 'VERIFIED' "$TCE/tc-auto-install-verify.log" 2>/dev/null; do
        n=$((n + 1)); [ "$n" -gt 240 ] && break
        sleep 1
    done
    sleep 2
    echo "## auto verify after ${n} s: $TCE/tc-auto-install-verify.log"
    cat "$TCE/tc-auto-install-verify.log" 2>&1
    echo "## processes (aterm, tc-install-disk)"; ps | grep -E 'aterm|tc-install-disk' | grep -v grep
    echo "marker after: $([ -e "$MARK" ] && echo yes || echo no)"
    # tc-wireless runs at desktop start; with no Wi-Fi device it gives up after 20 s.
    n=0
    until grep -qE 'no wireless device|left alone|asking for the Wi-Fi menu|^connected' /tmp/tc-wireless.log 2>/dev/null; do
        n=$((n + 1)); [ "$n" -gt 90 ] && break
        sleep 1
    done
    echo "## tc-wireless after ${n} s"; cat /tmp/tc-wireless.log 2>&1
    echo "bluetoothd pid: $(pidof bluetoothd)"
    # QEMU's network card is up (user networking, DHCP), so no Network check window opens 15 s later.
    sleep 20
    echo "## windows after 20 s"; ps | grep -E 'aterm' | grep -v grep
    echo "## tc-net"; su tc -c tc-net; echo "TCNET_EXIT=$?"
    echo "## explicit verify"
    tc-install-disk --verify < /dev/null
    echo "VERIFY_EXIT=$?"
    echo "## /home"; grep ' /home ' /proc/mounts || echo "/home is not a mount"
    [ "$PHASE" = G ] && { echo "written in phase G, $(date)" > /home/tc/persist.txt; chown tc:staff /home/tc/persist.txt; sync; }
    echo "persist file: $(cat /home/tc/persist.txt 2>&1)"
} > "$R/report.txt" 2>&1
con "report written, powering off"
sync; umount "$R"; poweroff
