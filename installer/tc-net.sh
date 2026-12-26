#!/bin/sh
# tc-net: this computer's network in plain words, and what to do next. Part of tinycore-autoinstall (GPL-2.0).
#
# Reads only, as any user: network devices and their drivers, the cable link, addresses, Wi-Fi hardware
# (PCI Wi-Fi cards, rfkill switches), the default route, DNS, one ping and one name lookup. The desktop opens it
# in a "Network check" window when the computer is still offline after tc-wireless; run it any time with: tc-net
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/usr/sbin:/bin:/usr/bin
export PATH

todo=""
add() { todo="$todo
  - $*"; }
base() { [ -n "$1" ] && basename "$1"; }

model=$(cat /sys/class/dmi/id/product_name 2>/dev/null)
echo "Network check (tc-net)${model:+ on $model}"
echo
echo "Network devices:"
wifi_n=0; wired_n=0
for d in /sys/class/net/*; do
    i=${d##*/}
    [ -e "$d/device" ] || continue                 # lo, dummy0, tunl0 and the like are not hardware
    drv=$(base "$(readlink "$d/device/driver" 2>/dev/null)")
    ip=$(ifconfig "$i" 2>/dev/null | sed -n 's/.*inet addr:\([0-9.]*\).*/\1/p')
    if [ -d "$d/wireless" ] || [ -e "$d/phy80211" ]; then
        wifi_n=$((wifi_n + 1))
        ssid=$(iwgetid -r "$i" 2>/dev/null)
        if [ -n "$ssid" ]; then state="connected to \"$ssid\""; else state="not connected"; fi
        echo "  $i  Wi-Fi  driver ${drv:-?}  $state  address ${ip:-none}"
        [ -z "$ssid" ] && add "Connect to Wi-Fi: sudo wifi.sh  (pick your network by its number, type the password),
    then: filetool.sh -b  (saves it, so it reconnects after a restart)"
    else
        wired_n=$((wired_n + 1))
        case "$(cat "$d/carrier" 2>/dev/null)" in 1) link=yes ;; 0) link=no ;; *) link="no (port is down)" ;; esac
        echo "  $i  wired  driver ${drv:-?}  cable: $link  address ${ip:-none}"
        if [ "$link" != yes ]; then
            add "No cable on $i: plug an Ethernet cable from a router into it (the lights by the port come on).
    A cable straight to another computer works only if that computer shares its internet
    (Windows: Internet Connection Sharing, see the README)."
        elif [ -z "$ip" ]; then
            add "The cable on $i is connected but nothing gave it an address. Run: sudo udhcpc -i $i
    If it only repeats \"broadcasting discover\", the other end hands out no addresses: a router port that
    is off, or a computer that does not share its internet."
        fi
    fi
done
[ "$wifi_n" = 0 ] && [ "$wired_n" = 0 ] && echo "  none"

# Wi-Fi hardware that has no network device: a PCI Wi-Fi card (class 0x0280) without a driver, or a radio
# switched off by a hardware switch or key (rfkill hard block).
pci_wifi=""; pci_nodrv=""
for p in /sys/bus/pci/devices/*; do
    case "$(cat "$p/class" 2>/dev/null)" in
        0x0280*)
            id="$(sed 's/^0x//' "$p/vendor"):$(sed 's/^0x//' "$p/device")"
            drv=$(base "$(readlink "$p/driver" 2>/dev/null)")
            pci_wifi="$pci_wifi $id(driver ${drv:-none})"
            [ -z "$drv" ] && pci_nodrv="$pci_nodrv $id"
            ;;
    esac
done
hard=""
for r in /sys/class/rfkill/rfkill*; do
    [ -e "$r/hard" ] && [ "$(cat "$r/hard")" = 1 ] && hard="$hard $(cat "$r/name")"
done
if [ "$wifi_n" = 0 ]; then
    if [ -n "$pci_wifi" ]; then echo "  Wi-Fi card without a network device:$pci_wifi"
    else echo "  Wi-Fi: none found"; fi
fi
[ -n "$hard" ] && echo "  switched off by a hardware switch or key:$hard"

gw=$(route -n 2>/dev/null | awk '$1 == "0.0.0.0" { print $2; exit }')
dns=$(awk '/^nameserver/ { print $2; exit }' /etc/resolv.conf 2>/dev/null)
ping=no; names=no
if [ -n "$gw" ]; then
    ping -c 1 -W 3 8.8.8.8 > /dev/null 2>&1 && ping=yes
    timeout 6 nslookup tinycorelinux.net > /dev/null 2>&1 && names=yes
fi
echo
echo "Internet:"
echo "  default route: ${gw:-none}   DNS server: ${dns:-none}"
echo "  ping 8.8.8.8: $ping   name lookup (tinycorelinux.net): $names"
echo

if [ "$ping" = yes ] || [ "$names" = yes ]; then
    echo "You are online."
    echo "Apps: tce-ab (the app browser), or tce-load -wi NAME. Names are case-sensitive, e.g. firefox-ESR."
    exit 0
fi
if [ -n "$gw" ]; then
    add "There is a route (via $gw) but nothing answers past it: the router, or the computer sharing its
    internet, is not online itself."
fi
if [ "$wifi_n" = 0 ]; then
    if [ -n "$hard" ]; then
        add "Wi-Fi is switched off by a hardware switch or key (often an airplane key such as F12). Turn it on,
    then run: sudo tc-wireless"
    elif [ -n "$pci_nodrv" ]; then
        add "The Wi-Fi card$pci_nodrv has no driver in Tiny Core. A USB Wi-Fi adapter works around it (chips below)."
    fi
    if [ -z "$pci_wifi" ]; then
        add "No Wi-Fi hardware found: this computer has no Wi-Fi card (common on desktops), or it is turned off
    in the BIOS/UEFI setup. For Wi-Fi, plug in a USB adapter with one of these chips, which work with
    nothing to download: MediaTek MT7612U, MT7610U, MT7601U; Realtek RTL8188EU, RTL8192EU, RTL8188FU
    (not MT7921AU: its firmware is missing). Then run: sudo wifi.sh"
    fi
fi
[ "$wifi_n" = 0 ] && [ "$wired_n" = 0 ] && [ -z "$pci_wifi" ] && add "Tiny Core sees no network hardware at all."
echo "Not online. What to do:$todo"
exit 1
