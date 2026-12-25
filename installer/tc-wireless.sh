#!/bin/sh
# tc-wireless: Bluetooth and Wi-Fi at desktop start. Part of tinycore-autoinstall (GPL-2.0).
#
# Run as root by /usr/local/etc/X.d/tc-auto-install (sudo tc-wireless) on every desktop start except the
# installer's own boot. Firmware and kernel modules need nothing from here: the extensions load at boot and
# tce-setup's `udevadm trigger` loads the driver for each device, which asks udev for its firmware.
#   1. rfkill: lift soft blocks through sysfs (a hardware switch still wins)
#   2. Bluetooth: start dbus and bluetoothd; pairings in /var/lib/bluetooth go into Tiny Core's Backup
#   3. Wi-Fi: wait up to 20 s for a wireless device; if the machine is not online already, reconnect to the
#      saved network (wifi.sh -a, the first line of /home/tc/wifi.db)
# Exit 3 asks the caller to open the Wi-Fi menu (`sudo wifi.sh`, which saves the network it connects to);
# every other outcome exits 0. Log: /tmp/tc-wireless.log
LOG=/tmp/tc-wireless.log
exec >> "$LOG" 2>&1
echo "== tc-wireless $(date)"
[ "$(id -u)" = 0 ] || { echo "needs root"; exit 1; }
TCUSER=$(cat /etc/sysconfig/tcuser 2>/dev/null || echo tc)

for f in /sys/class/rfkill/rfkill*/soft; do      # what `rfkill unblock all` does (17.x's rfkill.tcz installs to /local)
    [ -e "$f" ] && echo 0 > "$f" && echo "rfkill: soft block lifted on $(cat "${f%/soft}/name") ($(cat "${f%/soft}/type"))"
done

if [ -x /usr/local/etc/init.d/bluez ]; then
    grep -qx 'var/lib/bluetooth' /opt/.filetool.lst 2>/dev/null || echo 'var/lib/bluetooth' >> /opt/.filetool.lst
    mkdir -p /var/lib/bluetooth
    /usr/local/etc/init.d/bluez start
    n=0
    until pidof bluetoothd > /dev/null || [ "$n" -ge 10 ]; do n=$((n + 1)); sleep 1; done
    pidof bluetoothd > /dev/null && echo "bluetoothd running" || echo "bluetoothd did not start in 10 s"
fi

command -v wifi.sh > /dev/null || { echo "no wifi.sh: Wi-Fi left alone"; exit 0; }
n=0
until ls -d /sys/class/net/*/wireless > /dev/null 2>&1; do
    n=$((n + 1))
    [ "$n" -gt 20 ] && { echo "no wireless device after 20 s"; exit 0; }
    sleep 1
done
echo "wireless device: $(ls -d /sys/class/net/*/wireless | cut -d/ -f5 | tr '\n' ' ')"
if route -n | grep -q '^0\.0\.0\.0 '; then
    echo "already online (default route): Wi-Fi left alone"
    exit 0
fi
if [ -s "/home/$TCUSER/wifi.db" ]; then
    echo "reconnecting to the saved network: wifi.sh -a"
    wifi.sh -a && route -n | grep -q '^0\.0\.0\.0 ' && { echo "connected"; exit 0; }
    echo "the saved network did not connect"
fi
echo "asking for the Wi-Fi menu"
exit 3
