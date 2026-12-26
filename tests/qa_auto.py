#!/usr/bin/env python3
"""Non-interactive QEMU tests for tc-auto-install.   usage: tests/qa_auto.py [SESSION...]   (default: all, in order)

Nothing is typed into a VM. Each session writes its phase letter to a fresh results disk (FAT, label QARESULT)
and boots; a QA hook in the test image (tests/qa-hooks/: qa-hook.tcz on the test stick and test ISO, mydata.tgz
on an installed disk) runs the phase with the answers piped to stdin, writes to the results disk and powers off. This script then reads the results disk and
the serial log and prints every check as got vs expected. Exit 1 if any check failed.

Run tests/make_fixtures.sh first. Needs qemu-system-x86_64, OVMF (ovmf package), SeaBIOS, mtools, dosfstools.

A  stick + LUKS disk + 1 GB disk: --check, auto dry run, typo hints, refusals, --verify off the disk,
   the stick path; no window opens on a normal boot
M  stick booted with the "Install Tiny Core" menu entry: the guided installer opens by itself
B  stick + LUKS disk: install (auto target, ERASE), SIGHUP to the whole process group in stage 6
C  the installed disk alone: boots via the "Tiny Core" entry, first-boot check window says VERIFIED
D  installed disk + the stick attached: still boots from the disk
R  a copy of that installed disk + the stick's Install entry (a reinstall): nothing loads from the old disk
   (tce dir, extensions, mydata.tgz), and the installer offers it as the target
F  stick + blank disk: --bios --home         G, G2  that disk under SeaBIOS twice: /home/tc survives
H  stick + NVMe disk + ext4 data disk: two candidates; guided install to the NVMe disk
I  the NVMe disk alone                       K  the ISO as a CD under SeaBIOS: install to a blank disk
L  that disk alone under SeaBIOS             W  stick, normal boot, no network card: Wi-Fi and Bluetooth
                                                extensions, drivers, firmware files, bluetoothd, no Wi-Fi window
                                                without a device, the Network check window (tc-net) instead
"""
import glob
import hashlib
import os
import re
import shutil
import subprocess
import sys
import time

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
QA = os.environ.get("QA", os.path.expanduser("~/tc-qa"))
IMG = f"{QA}/img"
TESTISO = f"{IMG}/test.iso"     # the ISO plus the QA hook extension (make_fixtures.sh)
CODE = "/usr/share/OVMF/OVMF_CODE_4M.fd"
FAILS = []
# snapshot: guest writes (installer logs) go to a temporary overlay, so sessions can share the stick image
STICK = {"file": f"{IMG}/stick.img", "usb": True, "snapshot": True}
HP = {"file": f"{IMG}/luks8g.img", "model": "HPQA-LUKS-8G"}
SMALL = {"file": f"{IMG}/small1g.img", "model": "QA-SMALL-1G"}
BIOS8 = {"file": f"{IMG}/bios8g.img", "model": "QA-BIOS-8G"}
NVME = {"file": f"{IMG}/nvme8g.img", "nvme": True}
EXT = {"file": f"{IMG}/ext8g.img", "model": "QA-EXT4-8G"}
ISOK = {"file": f"{IMG}/isok8g.img", "model": "QA-ISO-8G"}


def check(label, got, want):
    ok = got == want
    if not ok:
        FAILS.append(label)
    print(f"{'ok  ' if ok else 'FAIL'} {label}\n       got:      {got!r}\n       expected: {want!r}", flush=True)


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 22), b""):
            h.update(chunk)
    return h.hexdigest()


def boot(name, phase, drives, vars_from=None, uefi=True, timeout=1200, res_qa=False, nic=True):
    """Boot until the guest powers off (or timeout). Returns (serial text, {results file: text}).
    res_qa: the results disk carries qa/disk-mydata.tgz, the hook qa-test copies onto a disk it installs.
    nic: QEMU's default network card (e1000e, user networking with DHCP); False boots with none."""
    out = f"{QA}/runs/{name}"
    shutil.rmtree(out, ignore_errors=True)
    os.makedirs(out)
    res = f"{out}/results.img"
    subprocess.run(["mkfs.vfat", "-C", "-n", "QARESULT", res, "65536"], check=True, stdout=subprocess.DEVNULL)
    open(f"{out}/phase.txt", "w").write(phase + "\n")
    subprocess.run(["mcopy", "-i", res, f"{out}/phase.txt", "::/phase.txt"], check=True)
    if res_qa:
        subprocess.run(["mmd", "-i", res, "::/qa"], check=True)
        subprocess.run(["mcopy", "-i", res, f"{QA}/mydata-disk.tgz", "::/qa/disk-mydata.tgz"], check=True)
    args = ["qemu-system-x86_64", "-machine", "q35", "-m", "1536", "-smp", "2", "-accel", "tcg",
            "-display", "none", "-vga", "std", "-device", "qemu-xhci,id=xhci", "-no-reboot",
            "-serial", f"file:{out}/serial.log", "-monitor", "none"] + ([] if nic else ["-nic", "none"])
    if uefi:
        shutil.copy(vars_from or "/usr/share/OVMF/OVMF_VARS_4M.fd", f"{out}/vars.fd")
        args += ["-drive", f"if=pflash,format=raw,readonly=on,file={CODE}",
                 "-drive", f"if=pflash,format=raw,file={out}/vars.fd"]
    port = 0
    for i, d in enumerate(drives + [{"file": res, "model": "QA-RESULTS"}]):
        if d.get("cd"):
            args += ["-drive", f"file={d['file']},format=raw,media=cdrom,readonly=on,if=none,id=d{i}"]
        else:
            args += ["-drive", f"file={d['file']},format=raw,if=none,id=d{i}" + (",snapshot=on" if d.get("snapshot") else "")]
        boot_ix = f",bootindex={d['boot']}" if "boot" in d else ""
        if d.get("usb"):
            args += ["-device", f"usb-storage,bus=xhci.0,drive=d{i},removable=on{boot_ix}"]
        elif d.get("nvme"):
            args += ["-device", f"nvme,drive=d{i},serial=QANVME0{i}{boot_ix}"]
        elif d.get("cd"):
            args += ["-device", f"ide-cd,drive=d{i},bus=ide.{port}{boot_ix}"]
            port += 1
        else:
            args += ["-device", f"ide-hd,drive=d{i},bus=ide.{port},model={d['model']}{boot_ix}"]
            port += 1
    open(f"{out}/cmdline.txt", "w").write(" ".join(args) + "\n")
    t0 = time.time()
    q = subprocess.Popen(args, stderr=open(f"{out}/qemu.err", "w"))
    try:
        q.wait(timeout=timeout)
        how = (f"guest powered off, qemu exit {q.returncode}" if q.returncode == 0 else
               f"QEMU FAILED, exit {q.returncode}: {open(f'{out}/qemu.err').read().strip()[:300]}")
    except subprocess.TimeoutExpired:
        q.kill()
        q.wait()
        how = f"TIMEOUT after {timeout} s, qemu killed"
    print(f"[{name}] {how} after {time.time() - t0:.0f} s", flush=True)
    check(f"{name}: the guest powered itself off", how.startswith("guest powered off"), True)
    os.makedirs(f"{out}/results")
    subprocess.run(["mcopy", "-s", "-n", "-i", res, "::/*", f"{out}/results/"], check=False)
    files = {}
    for p in glob.glob(f"{out}/results/**/*", recursive=True):
        if os.path.isfile(p):
            files[os.path.relpath(p, f"{out}/results")] = open(p, encoding="utf-8", errors="replace").read()
    raw = open(f"{out}/serial.log", "rb").read().decode("utf-8", "replace")
    serial = re.sub(r"\x1b\[[0-9;?]*[A-Za-z]|\x1b[()][A-Z0-9]|\r", "", raw)
    return serial, files


def exit_of(text):
    m = re.search(r"^EXIT=(\d+)$", text or "", re.M)
    return int(m.group(1)) if m else None


def bds(serial):
    return [l[l.index("BdsDxe"):].strip() for l in serial.splitlines() if "BdsDxe" in l]


def refused(r, name, text):
    t = r.get(name + ".txt", "")
    check(f"{name}: exit 1, '{text}', nothing written",
          (exit_of(t), text in t, "Nothing was written to any disk." in t), (1, True, True))


# ---------------------------------------------------------------------------------------------------------
def session_A():
    before = {d["file"]: sha256(d["file"]) for d in (HP, SMALL)}
    serial, r = boot("A", "A", [dict(STICK, boot=0), HP, SMALL], res_qa=True)
    after = {f: sha256(f) for f in before}
    print(r.get("qa-test.log", "(no qa-test.log)"))
    check("A: tc-install-disk is on the PATH (tc-auto-install.tcz loaded at boot)",
          r.get("A-which.txt", "").strip(), "tc-install-disk: /usr/local/bin/tc-install-disk")
    t = r.get("A1-check.txt", "")
    print(t)
    check("A1 --check: exit 0, UEFI, memory, CHECK finished", (exit_of(t), "firmware: UEFI" in t,
          bool(re.search(r"memory: +\d+ MB", t)), "CHECK finished." in t), (0, True, True, True))
    check("A1 --check: the stick is marked as the boot disk",
          bool(re.search(r"^  /dev/sd\w+ .* usb .*<- booted from this one, never a target$", t, re.M)), True)
    check("A1 --check: the LUKS partition is shown as encrypted",
          bool(re.search(r"/dev/sd\w+2 .* crypto_LUKS  \(encrypted\)", t)), True)
    check("A1 --check: target is the only internal disk of 2 GB or more",
          bool(re.search(r"target: /dev/sd\w+ \(the only internal disk of 2 GB or more\)", t)), True)
    check("A1 --check: the 1 GB disk is listed as under 2 GB", bool(re.search(r"1\.1 GB .*\(under 2 GB\)", t)), True)
    t = r.get("A2-auto-dry.txt", "")
    check("A2 no options: dry run against the LUKS disk, exit 0", (exit_of(t), "DRY RUN finished. Nothing was changed." in t,
          "target: /dev/sd" in t), (0, True, True))
    check("A2: data warning names the LUKS partition and says encrypted",
          (bool(re.search(r"WARNING: /dev/sd\w+ holds data: /dev/sd\w+1\(vfat\) /dev/sd\w+2\(crypto_LUKS\)", t)),
           "WARNING: encrypted: /dev/sd" in t), (True, True))
    check("A2: would ask for the device name and then ERASE",
          ("--install would ask you to type: /dev/sd" in t, "and then, because the disk holds data: ERASE" in t), (True, True))
    check("A2: plan lists wipefs, sgdisk, mkfs, efibootmgr",
          [s for s in ("+ wipefs -a /dev/", "+ sgdisk -o", "+ mkfs.vfat", "+ mkfs.ext4", "+ efibootmgr -c") if s not in t], [])
    t = r.get("A3-typo.txt", "")
    check("A3 --disk/dev/sdX: exit 1 with the corrected option", (exit_of(t),
          bool(re.search(r"Did you mean: --disk /dev/sd\w+ \(with a space\)\?", t)), "Nothing was written" in t), (1, True, True))
    t = r.get("A4-positional.txt", "")
    check("A4 bare /dev/sdX: exit 1 with the corrected option",
          (exit_of(t), bool(re.search(r"Did you mean: --disk /dev/sd\w+ \?", t))), (1, True))
    refused(r, "A5-no-erase", "ABORT: the typed text was not ERASE.")
    refused(r, "A6-wrong-device", "ABORT: the typed text did not match")
    refused(r, "A7-boot-stick", "is the disk this system booted from")
    refused(r, "A8-1gb-disk", "under the 2 GB minimum. Refusing.")
    refused(r, "A9-partition", "is not a whole disk")
    t = r.get("A10-verify.txt", "")
    check("A10 --verify on the stick: exit 1, not an installed disk",
          (exit_of(t), "not started from an installed disk" in t), (1, True))
    t = r.get("A11-stick-path.txt", "")
    check("A11 sh <stick>/tc-install/tc-auto-install.sh --disk: dry run works", (exit_of(t), "DRY RUN finished" in t), (0, True))
    ps = r.get("A12-ps.txt", "")
    check("A12 normal boot: desktop up, no installer window", (bool(re.search(r"flwm \d+", ps)), "tc-install-disk" in ps), (True, False))
    check("A: target disk images unchanged (sha256)", after, before)


def session_M():
    hpm = f"{IMG}/luksM.img"
    shutil.copy(HP["file"], hpm)
    before = sha256(hpm)
    serial, r = boot("M", "M", [{"file": f"{IMG}/stick-menu.img", "usb": True, "boot": 0, "snapshot": True},
                                {"file": hpm, "model": "HPQA-LUKS-8G"}], res_qa=True)
    print(r.get("qa-test.log", "(no qa-test.log)"))
    ps, log = r.get("M1-ps.txt", ""), r.get("M1-log.txt", "")
    print(ps)
    check("M: the menu entry booted with tcinstall", " tcinstall " in ps.splitlines()[0] + " " if ps else False, True)
    check("M: the desktop opened aterm running the guided installer",
          bool(re.search(r"aterm .*-e sudo /usr/local/bin/tc-install-disk --guided --install", ps)), True)
    check("M: the installer picked the disk and waits at the confirmation",
          (bool(re.search(r"target: /dev/sd\w+ \(the only internal disk", log)), "=== [4/9] Confirmation" in log,
           "plan: wipe all of /dev/sd" in log, "typed:" in log), (True, True, True, False))
    check("M: disk unchanged (sha256)", sha256(hpm), before)
    os.remove(hpm)


def session_B():
    serial, r = boot("B", "B", [dict(STICK, boot=0), HP], res_qa=True)
    print(r.get("qa-test.log", "(no qa-test.log)"))
    log = r.get("B1-log.txt", "")
    print(log[-2500:])
    before, after = r.get("B1-ps-before-hup.txt", ""), r.get("B1-ps-after-hup.txt", "")
    # Tiny Core's su and sudo exec the next command, so the installer takes over su's process: there are no
    # separate su or sudo lines. The terminal stand-ins are the sh -c wrapper and the cat reading the output.
    group = lambda ps: ("sh -c printf" in ps, bool(re.search(r"^\s*\d+\s+root\s+cat$", ps, re.M)),
                        "/usr/local/bin/tc-install-disk --install" in ps)
    check("B1: before SIGHUP, wrapper, output reader (cat) and installer were running", group(before), (True, True, True))
    check("B1: after SIGHUP, wrapper and reader were gone and the installer still ran", group(after), (False, False, True))
    check("B1: auto target, confirmed with the device name and ERASE",
          (bool(re.search(r"target: /dev/sd\w+ \(the only internal disk", log)), "typed: 'ERASE'" in log), (True, True))
    check("B1: the install finished after the SIGHUP (log ends Installed.)",
          ("Installed. Remove the USB stick and restart" in log, "ABORT" in log), (True, False))
    check("B1: extensions verified, stale Old Linux entry deleted",
          (bool(re.search(r"all \d+ extensions match their md5", log)), bool(re.search(r"stale entries deleted: [1-9]", log))), (True, True))
    a = r.get("B2-after.txt", "")
    efi = a.split("## sgdisk")[0]
    check("B2: no Old Linux entry left", "Old Linux" in efi, False)
    first = re.search(r"BootOrder: (\w{4})", efi)
    tc = re.search(r"Boot(\w{4})\* Tiny Core", efi)
    check("B2: BootOrder starts with the Tiny Core entry", bool(first and tc and first.group(1) == tc.group(1)), True)
    check("B2: GPT is ESP (EF00) + Linux (8300)",
          bool(re.search(r"^\s+1\s.*EF00\s+EFI system partition$", a, re.M) and re.search(r"^\s+2\s.*8300\s+TinyCore$", a, re.M)), True)
    md5s = re.findall(r"^([0-9a-f]{32}) ", a, re.M)
    check("B2: ESP BOOTX64.EFI md5 = the medium's tc-install/BOOTX64.EFI md5", len(md5s) == 2 and md5s[0] == md5s[1], True)
    check("B2: first-boot marker and tc-auto-install.tcz in onboot.lst",
          ("tc-auto-install.verify-pending" in a, "onboot.lst has tc-auto-install.tcz: 1" in a), (True, True))
    check("B2: the old LUKS signature is gone", "crypto_LUKS" in a, False)
    check("B3: QA hook added to the test disk", "QA hook added" in r.get("B2-qa-hook.txt", ""), True)
    shutil.copy(f"{QA}/runs/B/vars.fd", f"{QA}/runs/vars-after-B.fd")


def installed_checks(name, serial, r, model, first_boot, uefi=True, stick_attached=False):
    rep = r.get("report.txt", "")
    print(rep)
    if uefi:
        b = bds(serial)
        print("\n".join(b))
        check(f"{name}: firmware started the Tiny Core entry", any('starting Boot' in l and '"Tiny Core"' in l for l in b), True)
    check(f"{name}: serial shows Tiny Core init on the kernel", bool(re.search(r"Running Linux Kernel \S*6\.\S+-tinycore64", serial)), True)
    uuid = re.search(r"tce=UUID=([0-9a-f-]+)", rep)
    tcedir = re.search(r"^tcedir: (\S+)/tce$", rep, re.M)
    dev = tcedir and re.search(rf"^(/dev/\S+) {re.escape(tcedir.group(1))} ", rep, re.M)
    blk = uuid and dev and re.search(rf'^{re.escape(dev.group(1))}: .*UUID="{uuid.group(1)}".*TYPE="ext4"', rep, re.M)
    check(f"{name}: tce dir is on the disk's ext4 (the tce=UUID partition)", bool(blk), True)
    disk = dev and re.sub(r"p?\d+$", "", dev.group(1)[5:])
    check(f"{name}: tce dir device is the {model} disk", bool(disk) and re.search(rf"^{disk} {re.escape(model)}$", rep, re.M) is not None, True)
    check(f"{name}: desktop up (X server and flwm running)",
          bool(re.search(r"^X server pid: \d+", rep, re.M) and re.search(r"^flwm pid: \d+", rep, re.M)), True)
    check(f"{name}: USB stick {'attached' if stick_attached else 'not attached'}", "USB stick attached: /dev/" in rep, stick_attached)
    check(f"{name}: the stick's own test hook did not run", "stick-booted.txt" in r, False)
    if first_boot:
        auto = rep.split("## auto verify")[1].split("## processes")[0] if "## auto verify" in rep else ""
        check(f"{name}: first boot: marker, check window opened by itself, VERIFIED, marker removed",
              ("marker at start: yes" in rep, "VERIFIED: Tiny Core is running from /dev/" in auto, "marker after: no" in rep),
              (True, True, True))
    else:
        check(f"{name}: later boot: no marker", "marker at start: no" in rep, True)
    check(f"{name}: tc-install-disk --verify exits 0", "VERIFY_EXIT=0" in rep, True)
    check(f"{name}: tc-wireless at desktop start: bluetoothd running, no Wi-Fi device, so no Wi-Fi menu",
          ("bluetoothd running" in rep, bool(re.search(r"^bluetoothd pid: \d+", rep, re.M)),
           "no wireless device after 20 s" in rep, "asking for the Wi-Fi menu" in rep), (True, True, True, False))
    win = rep.split("## windows after 20 s")[1].split("## tc-net")[0] if "## windows after 20 s" in rep else None
    check(f"{name}: online over the network card, so no Network check window",
          (win is not None, "Network check" in (win or ""), "opening the Network check window" in rep), (True, False, False))
    check(f"{name}: tc-net: eth0 wired, e1000e, cable yes, a DHCP address; no Wi-Fi hardware",
          (bool(re.search(r"^  eth0  wired  driver e1000e  cable: yes  address 10\.0\.2\.\d+$", rep, re.M)),
           "  Wi-Fi: none found" in rep), (True, True))


def session_C():
    serial, r = boot("C", "C", [HP], vars_from=f"{QA}/runs/vars-after-B.fd")
    installed_checks("C", serial, r, HP["model"], first_boot=True)
    check("C: no failed boot attempt before Tiny Core", [l for l in bds(serial) if "failed" in l.lower()], [])


def session_D():
    serial, r = boot("D", "D", [HP, STICK], vars_from=f"{QA}/runs/vars-after-B.fd")
    installed_checks("D", serial, r, HP["model"], first_boot=False, stick_attached=True)


def install_state(img):
    """An installed disk's content: GPT sectors, the ESP's bytes, the ext4 UUID and label, the /tce listing, and
    onboot.lst and mydata.tgz. Like ext_state, not a whole-image hash: the boot-time scan for a cde dir (when no CD
    is found) mounts every partition, which rewrites the ext4 superblock's mount count and time. That count is
    printed, not compared."""
    sh = lambda c: subprocess.run(c, shell=True, capture_output=True, text=True).stdout
    first = lambda n: int(re.search(r"^First sector: (\d+)", sh(f"sgdisk -i {n} {img}"), re.M).group(1))
    last1 = int(re.search(r"^Last sector: (\d+)", sh(f"sgdisk -i 1 {img}"), re.M).group(1))
    ext = f"'{img}?offset={first(2) * 512}'"
    gpt = sh(f"head -c 17408 {img} | sha256sum; tail -c 16896 {img} | sha256sum")
    esp = sh(f"dd if={img} bs=512 skip={first(1)} count={last1 - first(1) + 1} status=none | sha256sum")
    stats = sh(f"debugfs -R stats {ext} 2>/dev/null")      # dumpe2fs cannot open IMG?offset=N; debugfs can
    fs = "".join(l + "\n" for l in stats.splitlines() if re.match(r"Filesystem (volume name|UUID):", l))
    print("  ext4:", "; ".join(l for l in stats.splitlines() if re.match(r"(Mount count|Last mount time):", l)))
    files = sh(f"debugfs -R 'ls -l /tce' {ext} 2>/dev/null; debugfs -R 'cat /tce/onboot.lst' {ext} 2>/dev/null | sha256sum;"
               f" debugfs -R 'cat /tce/mydata.tgz' {ext} 2>/dev/null | sha256sum")
    return gpt, esp, fs, files


def session_R():
    # The disk installed in B, as a computer that already runs Tiny Core: tce dir, onboot.lst, extensions. Its
    # mydata.tgz is swapped for one holding a marker file, which shows up in /home/tc only if it was restored.
    old = f"{IMG}/reinstall.img"
    subprocess.run(["cp", "--sparse=always", HP["file"], old], check=True)
    info = subprocess.run(["sgdisk", "-i", "2", old], capture_output=True, text=True, check=True).stdout
    off = int(re.search(r"^First sector: (\d+)", info, re.M).group(1)) * 512
    os.makedirs(f"{QA}/marker/home/tc", exist_ok=True)
    open(f"{QA}/marker/home/tc/qa-restored-marker", "w").write("restored from the old disk's mydata.tgz\n")
    subprocess.run(["tar", "--owner=1001", "--group=50", "-czf", f"{QA}/marker.tgz", "-C", f"{QA}/marker", "home"], check=True)
    open(f"{QA}/marker.cmds", "w").write(f"rm /tce/mydata.tgz\nwrite {QA}/marker.tgz /tce/mydata.tgz\n")
    subprocess.run(["debugfs", "-w", "-f", f"{QA}/marker.cmds", f"{old}?offset={off}"], check=True, capture_output=True)
    ls = subprocess.run(["debugfs", "-R", "ls -l /tce", f"{old}?offset={off}"], capture_output=True, text=True).stdout
    check("R: the old disk has a tce dir with onboot.lst, optional/ and the marker mydata.tgz",
          [n for n in ("onboot.lst", "optional", "mydata.tgz") if not re.search(rf"\s{n}$", ls, re.M)], [])
    before = install_state(old)
    serial, r = boot("R", "R", [{"file": f"{IMG}/stick-menu.img", "usb": True, "boot": 0, "snapshot": True},
                                {"file": old, "model": "HPQA-REINSTALL"}], res_qa=True)
    print(r.get("qa-test.log", "(no qa-test.log)"))
    st, log = r.get("R1-state.txt", ""), r.get("R1-log.txt", "")
    print(st)
    print(log[-2500:])
    check("R: booted with tcinstall tce=/tce norestore", bool(re.search(r"^cmdline: .* tcinstall tce=/tce norestore", st, re.M)), True)
    check("R: tce dir /tmp/tce, not the old disk's", bool(re.search(r"^tcedir: /tmp/tce$", st, re.M)), True)
    mounted = st.split("## mounted from the old disk")[1].split("## end")[0].strip() if "## end" in st else None
    check("R: no partition of the old disk is mounted", mounted, "")
    check("R: the old disk's mydata.tgz was not restored", "restored marker: no" in st, True)
    check("R: tc-auto-install.tcz came from the stick's cde/optional",
          bool(re.search(r"^tc-auto-install.tcz: /mnt/\w+/cde/optional/tc-auto-install.tcz$", st, re.M)), True)
    check("R: the installer offered the old disk and waits at the confirmation (no ABORT)",
          (bool(re.search(r"/dev/sd\w+ .*HPQA-REINSTALL  <- can be the target", log)),
           bool(re.search(r"target: /dev/sd\w+ \(the only internal disk", log)), "=== [4/9] Confirmation" in log, "ABORT" in log),
          (True, True, True, False))
    check("R: old disk unchanged (GPT, ESP, ext4 UUID and label, /tce listing, onboot.lst, mydata.tgz)", install_state(old), before)
    os.remove(old)


def session_F():
    serial, r = boot("F", "F", [dict(STICK, boot=0), BIOS8, SMALL], res_qa=True)
    print(r.get("qa-test.log", "(no qa-test.log)"))
    t = r.get("F1-install.txt", "")
    check("F1 --bios --home: exit 0, extlinux, Installed", (exit_of(t), "+ extlinux --install" in t, "Installed." in t), (0, True, True))
    check("F1: blank disk, so no ERASE asked", "ERASE" in t, False)
    a = r.get("F2-after.txt", "")
    check("F2: grub.cfg and extlinux.conf both have home= and opt= on the disk",
          len(re.findall(r"tce=UUID=([0-9a-f-]+) home=UUID=\1 opt=UUID=\1", a)), 2)
    check("F2: QA hook added", "QA hook added" in r.get("F2-qa-hook.txt", ""), True)


def session_G():
    serial, r = boot("G", "G", [BIOS8], uefi=False)
    installed_checks("G", serial, r, BIOS8["model"], first_boot=True, uefi=False)
    rep = r.get("report.txt", "")
    check("G: BIOS boot, /home bind-mounted from the disk", ("firmware: BIOS" in rep,
          bool(re.search(r"^/dev/sd\w+2 /home ext4", rep, re.M))), (True, True))


def session_G2():
    serial, r = boot("G2", "G", [BIOS8], uefi=False)
    rep = r.get("report.txt", "")
    print(rep)
    check("G2: /home/tc/persist.txt written in the previous boot is still there (no Backup)",
          bool(re.search(r"^persist file: written in phase G, ", rep, re.M)), True)


def ext_state(img):
    """The ext4 data disk as the installer must leave it: same GPT sectors, same ext4 UUID and label, same file.
    (A whole-image hash does not work: Tiny Core's boot-time tce scan mounts every partition, and an ext4 mount
    rewrites the superblock's mount count and time.)"""
    sh = lambda c: subprocess.run(c, shell=True, capture_output=True, text=True).stdout
    info = sh(f"sgdisk -i 1 {img}")
    start, last = (int(re.search(rf"^{k} sector: (\d+)", info, re.M).group(1)) for k in ("First", "Last"))
    gpt = sh(f"head -c 17408 {img} | sha256sum; tail -c 16896 {img} | sha256sum")
    sh(f"dd if={img} of={QA}/ext-p1.tmp bs=512 skip={start} count={last - start + 1} status=none")
    fs = sh(f"dumpe2fs -h {QA}/ext-p1.tmp 2>/dev/null | grep -E 'volume name|Filesystem UUID'")
    keep = sh(f"debugfs -R 'cat /keep.txt' {QA}/ext-p1.tmp 2>/dev/null")
    os.remove(f"{QA}/ext-p1.tmp")
    return gpt, fs, keep


def session_H():
    before = ext_state(EXT["file"])
    serial, r = boot("H", "H", [dict(STICK, boot=0), NVME, EXT], res_qa=True)
    print(r.get("qa-test.log", "(no qa-test.log)"))
    t = r.get("H1-auto.txt", "")
    check("H1 two internal disks, no --disk: exit 1 naming both",
          (exit_of(t), bool(re.search(r"more than one internal disk: (/dev/(nvme0n1|sd\w+) ?){2}\. Pick one", t))), (1, True))
    t = r.get("H2-check.txt", "")
    check("H2 --check: both are candidates, exit 0", (exit_of(t), t.count("<- can be the target")), (0, 2))
    t = r.get("H3-guided.txt", "")
    print(t[-1500:])
    check("H3 --guided: asked which disk, installed to /dev/nvme0n1", (exit_of(t), "typed: '/dev/nvme0n1'" in t,
          "Installed." in t, "+ mkfs.ext4 -F -q -L tinycore -O ^64bit /dev/nvme0n1p2" in t), (0, True, True, True))
    a = r.get("H4-after.txt", "")
    check("H4: nvme0n1p1 vfat + nvme0n1p2 ext4",
          (bool(re.search(r'^/dev/nvme0n1p1: .*TYPE="vfat"', a, re.M)), bool(re.search(r'^/dev/nvme0n1p2: .*TYPE="ext4"', a, re.M))), (True, True))
    check("H: the ext4 data disk was not touched (GPT sectors, ext4 UUID and label, keep.txt)", ext_state(EXT["file"]), before)
    shutil.copy(f"{QA}/runs/H/vars.fd", f"{QA}/runs/vars-after-H.fd")


def session_I():
    serial, r = boot("I", "I", [NVME], vars_from=f"{QA}/runs/vars-after-H.fd")
    rep = r.get("report.txt", "")
    check("I: tce dir on nvme0n1p2", bool(re.search(r"^tcedir: /mnt/nvme0n1p2/tce$", rep, re.M)), True)
    installed_checks("I", serial, r, "QEMU NVMe Ctrl", first_boot=True)


def session_K():
    serial, r = boot("K", "K", [{"file": TESTISO, "cd": True, "boot": 0}, ISOK], uefi=False, res_qa=True)
    print(r.get("qa-test.log", "(no qa-test.log)"))
    t = r.get("K1-auto-dry.txt", "")
    check("K1: BIOS boot turns on --bios, logs go to /tmp (read-only medium)", (exit_of(t),
          "firmware: legacy BIOS" in t, "(--bios is on)" in t, "Log: /tmp/tc-install-logs/" in t, "+ extlinux --install" in t),
          (0, True, True, True, True))
    t = r.get("K2-install.txt", "")
    check("K2: install from the CD: exit 0, Installed, no UEFI entries in BIOS mode", (exit_of(t), "Installed." in t,
          "no UEFI boot entries to change" in t), (0, True, True))
    check("K3: QA hook added", "QA hook added" in r.get("K3-qa-hook.txt", ""), True)


def session_L():
    serial, r = boot("L", "L", [ISOK], uefi=False)
    installed_checks("L", serial, r, ISOK["model"], first_boot=True, uefi=False)


def session_W():
    serial, r = boot("W", "W", [dict(STICK, boot=0)], res_qa=True, nic=False)
    print(r.get("qa-test.log", "(no qa-test.log)"))
    w1, w2, w3, w4 = (r.get(f, "") for f in ("W1-wireless.txt", "W2-extensions.txt", "W3-modules.txt", "W4-firmware.txt"))
    print(w1, w2, w3, w4, sep="\n")
    check("W1: tc-wireless ran: bluetoothd running, no Wi-Fi device after 20 s, no Wi-Fi menu asked",
          ("bluetoothd running" in w1, "no wireless device after 20 s" in w1, "asking for the Wi-Fi menu" in w1), (True, True, False))
    check("W1: bluetoothd and dbus-daemon processes, no Wi-Fi setup window",
          (bool(re.search(r"^bluetoothd pid: \d+", w1, re.M)), "dbus-daemon" in w1, "Wi-Fi setup" in w1), (True, True, False))
    check("W1: bluetoothctl reaches bluetoothd (no controller in QEMU)", "No default controller available" in w1, True)
    check("W1: offline, so the desktop opened the Network check window running tc-net",
          ("opening the Network check window" in w1, bool(re.search(r"aterm .*-title Network check -e sh -c tc-net", w1))), (True, True))
    check("W1: tc-net: no network devices, no Wi-Fi hardware, not online (exit 1), says what to do",
          ("Network devices:\n  none\n" in w1, "  Wi-Fi: none found" in w1, "TCNET_EXIT=1" in w1,
           "No Wi-Fi hardware found" in w1, "Tiny Core sees no network hardware at all." in w1), (True, True, True, True, True))
    check("W1: /var/lib/bluetooth is in the Backup list", "filetool.lst has var/lib/bluetooth: 1" in w1, True)
    entries = re.search(r"onboot.lst: \S+, (\d+) entries", w2)
    check("W2: onboot.lst has the base, Wi-Fi/Bluetooth and installer entries (more than 60)", bool(entries) and int(entries.group(1)) > 60, True)
    check("W2: every onboot.lst extension loaded", re.findall(r"NOT LOADED: \S+", w2), [])
    check("W2: kernel-module and Wi-Fi dependencies loaded", re.findall(r"dependency \S+: MISSING", w2), [])
    check("W2: wifi.sh, wpa_supplicant, iwconfig, iwlist, bluetoothctl on the PATH", re.findall(r"^(\S+): $", w2, re.M), [])
    check("W3: every Wi-Fi and Bluetooth driver tried loads", re.findall(r"modprobe (\S+): FAILED", w3), [])
    check("W4: firmware for each family is in /lib/firmware or /usr/local/lib/firmware",
          re.findall(r"^firmware (\S+): 0$", w4, re.M), [])
    check("W4: 17 firmware families checked", len(re.findall(r"^firmware \S+: \d+$", w4, re.M)), 17)


ORDER = ["A", "M", "B", "C", "D", "R", "F", "G", "G2", "H", "I", "K", "L", "W"]

if __name__ == "__main__":
    for s in sys.argv[1:] or ORDER:
        print(f"\n######## session {s}", flush=True)
        globals()[f"session_{s}"]()
    print(f"\n{len(FAILS)} failed: {FAILS}" if FAILS else "\nall checks passed")
    sys.exit(1 if FAILS else 0)
