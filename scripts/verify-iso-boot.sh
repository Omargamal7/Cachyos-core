#!/usr/bin/env bash
# Smoke boot the actual ISO via OVMF, without an installation disk or network.
# Tests raw USB and an ISO file held on NTFS, using the ISO's real loopback.cfg.
# This only writes temporary regular image files on the test runner.
set -euo pipefail

if [[ $# != 1 ]]; then echo "usage: $0 /path/to/image.iso" >&2; exit 2; fi
iso=$(realpath "$1")
[[ -r $iso ]]
logs=$(realpath -m boot-evidence)
mkdir -p "$logs"
work=$(mktemp -d)
pid=
cleanup() {
    if [[ -n $pid ]]; then kill "$pid" 2>/dev/null || true; wait "$pid" 2>/dev/null || true; fi
    rm -rf "$work"
}
trap cleanup EXIT

# One GPT USB image with FAT ESP and NTFS data, like a standard multiboot
# stick. Keeping the ISO and loader on the same disk avoids firmware which
# enumerates only the selected boot device. All writes target regular files.
mib=$(( ($(stat -c %s "$iso") + 1048575) / 1048576 + 128 ))
truncate -s "${mib}M" "$work/ntfs.part"
mkfs.ntfs -F -Q -L E2B_TEST "$work/ntfs.part"
ntfscp -f "$work/ntfs.part" "$iso" /cachyos-core.iso
ntfsls -f "$work/ntfs.part" | grep -Fxq cachyos-core.iso

cat > "$work/outer-grub.cfg" <<'GRUB'
set iso_path=/cachyos-core.iso
export iso_path
search --no-floppy --set=root --file "$iso_path"
loopback loop "$iso_path"
set root=(loop)
configfile /boot/grub/loopback.cfg
GRUB
grub-mkstandalone -O x86_64-efi -o "$work/BOOTx64.EFI" \
    --modules="part_gpt part_msdos fat ntfs iso9660 loopback normal search search_fs_file search_fs_uuid probe configfile linux" \
    "boot/grub/grub.cfg=$work/outer-grub.cfg"
truncate -s 64M "$work/esp.part"
mkfs.fat -F 32 "$work/esp.part"
mmd -i "$work/esp.part" ::/EFI ::/EFI/BOOT
mcopy -i "$work/esp.part" "$work/BOOTx64.EFI" ::/EFI/BOOT/BOOTX64.EFI
truncate -s "$((mib+68))M" "$work/multiboot.img"
sgdisk -n 1:2048:+64M -t 1:ef00 -n "2:133120:+${mib}M" -t 2:0700 "$work/multiboot.img"
dd if="$work/esp.part" of="$work/multiboot.img" bs=1M seek=1 conv=sparse,notrunc status=none
dd if="$work/ntfs.part" of="$work/multiboot.img" bs=1M seek=65 conv=sparse,notrunc status=none
rm "$work/esp.part" "$work/ntfs.part"

# If KVM is absent or denied on the hosted runner, QEMU falls back to TCG.
# Haswell is the target system's CPU class and is supported in both modes.
if [[ -e /dev/kvm ]]; then sudo setfacl -m "u:$USER:rw" /dev/kvm || true; fi

run_boot() {
    local mode=$1; shift
    local log="$logs/$mode.log" stderr="$logs/$mode.stderr" elapsed=0
    cp /usr/share/OVMF/OVMF_VARS_4M.fd "$work/$mode-vars.fd"
    : > "$log"
    echo "=== UEFI boot: $mode ==="
    qemu-system-x86_64 -machine q35,accel=kvm:tcg -cpu Haswell,hypervisor=off \
        -m 4096 -smp 2 -no-reboot -display none -monitor "unix:$work/$mode.sock,server=on,wait=off" -serial "file:$log" \
        -nic none -smbios type=1,product=MBA62-ISO-BOOT-SMOKE \
        -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
        -drive "if=pflash,format=raw,file=$work/$mode-vars.fd" \
        -device qemu-xhci,id=xhci "$@" >"$stderr" 2>&1 &
    pid=$!
    while (( elapsed < 300 )); do
        if grep -Fq 'MBA62_LIVE_READY: liveuser created and offline installer media mounted' "$log"; then
            echo "PASS $mode: live userspace, liveuser and real installer source verified"
            cat "$log"
            kill "$pid" 2>/dev/null || true
            wait "$pid" 2>/dev/null || true
            pid=
            return 0
        fi
        if ! kill -0 "$pid" 2>/dev/null; then break; fi
        sleep 3
        elapsed=$((elapsed+3))
    done
    echo "FAIL $mode: did not reach live-session readiness" >&2
    # Preserve the last actual UEFI/kernel screen if the VM is still up.
    python3 - "$work/$mode.sock" "$logs/$mode.ppm" <<'PY' || true
import socket,sys,time
with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as s:
    s.connect(sys.argv[1])
    s.sendall(("screendump " + sys.argv[2] + "\n").encode())
    time.sleep(1)
PY
    if command -v tesseract >/dev/null && [[ -s $logs/$mode.ppm ]]; then
        tesseract "$logs/$mode.ppm" stdout 2>/dev/null || true
    fi
    cat "$log" "$stderr" >&2
    kill "$pid" 2>/dev/null || true
    wait "$pid" 2>/dev/null || true
    pid=
    return 1
}

# These are two genuinely different UEFI paths, not direct -kernel boots.
# Collect separate evidence even when the other mode fails.
result=0
run_boot raw-usb \
    -drive "if=none,id=raw,format=raw,file=$iso,readonly=on" \
    -device usb-storage,bus=xhci.0,drive=raw,removable=on,bootindex=1 || result=1
run_boot ntfs-iso-file \
    -drive "if=none,id=stick,format=raw,file=$work/multiboot.img,readonly=on" \
    -device usb-storage,bus=xhci.0,drive=stick,removable=on,bootindex=1 || result=1
exit "$result"
