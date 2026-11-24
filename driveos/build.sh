#!/usr/bin/env bash
set -euo pipefail
sudo apt-get update -qq
sudo apt-get install -y --no-install-recommends linux-image-generic busybox-static grub-pc-bin grub-efi-amd64-bin grub-common xorriso mtools dosfstools qemu-system-x86 ovmf cpio
kernel=$(find /boot -maxdepth 1 -name 'vmlinuz-*-generic' | sort -V | tail -1)
version=${kernel##*/vmlinuz-}
mkdir -p root/{bin,sbin,proc,sys,dev,tmp,etc,run} iso/boot/grub dist
cp /bin/busybox root/bin/
while read -r applet; do
  [[ $applet == busybox ]] || ln -sf busybox "root/bin/$applet"
done < <(/bin/busybox --list)
for mod in hv_vmbus hyperv_keyboard i8042 atkbd virtio_pci virtio_input xhci_pci ehci_pci uhci_hcd ohci_pci hid_generic usbhid cdc_acm cp210x pl2303 ch341 ftdi_sio; do
  modprobe -S "$version" --show-depends "$mod" | while read -r kind file rest; do
    if [[ $kind == insmod ]]; then cp --parents -L "$file" root/; fi
  done
done
# Ubuntu may print /lib or /usr/lib for module paths.
if [[ -d root/usr/lib/modules ]]; then mkdir -p root/lib; cp -a root/usr/lib/modules root/lib/; rm -r root/usr/lib/modules; fi
find root/lib/modules -name '*.zst' -exec unzstd --rm -q {} \;
cp "/lib/modules/$version/modules.builtin" root/lib/modules/"$version"/
depmod -b "$PWD/root" "$version"
# Resolve against the staged image rather than the runner's modules.
for m in hv_vmbus hyperv_keyboard atkbd; do
  modprobe -d "$PWD/root" -S "$version" --show-depends "$m"
done
cat > root/init <<'INIT'
#!/bin/sh
export PATH=/bin:/sbin
mount -t devtmpfs devtmpfs /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys
for m in hv_vmbus hyperv_keyboard i8042 atkbd virtio_pci virtio_input xhci_pci ehci_pci uhci_hcd ohci_pci hid_generic usbhid cdc_acm cp210x pl2303 ch341 ftdi_sio; do modprobe "$m" 2>/dev/null; done
echo DRIVEOS_READY | tee /dev/ttyS0 2>/dev/null
exec </dev/tty1 >/dev/tty1 2>&1
while :; do
  printf '\nDriveOS Linux (Hyper-V input) | %s\n1 System info   2 USB GPS (9600)   3 Shell   4 Power off\n> ' "$(date)"
  read -r choice || continue
  case "$choice" in
    1) uname -a; head -n 3 /proc/meminfo; echo DRIVEOS_INFO_SELECTED >/dev/ttyS0 2>/dev/null || : ;;
    2) found=0; for tty in /dev/ttyUSB* /dev/ttyACM*; do
         [ -c "$tty" ] || continue
         found=1; echo "$tty (10 seconds)"
         stty -F "$tty" 9600 raw -echo && timeout 10 cat "$tty"
       done
       [ "$found" = 1 ] || echo 'USB GPS not detected' ;;
    3) setsid cttyhack sh ;;
    4) poweroff -f ;;
  esac
done
INIT
chmod 755 root/init
(cd root && find . -print0 | cpio --null -o -H newc --owner=0:0) | gzip -9 > iso/boot/init.gz
sudo cp "$kernel" iso/boot/linux
sudo chmod 644 iso/boot/linux
cat > iso/boot/grub/grub.cfg <<'GRUB'
set timeout=0
set default=0
menuentry 'DriveOS Linux' {
  linux /boot/linux console=ttyS0,115200 console=tty0 rdinit=/init panic=5
  initrd /boot/init.gz
}
GRUB
grub-mkrescue -o dist/DriveOS-HyperV-x86_64.iso iso
cp /usr/share/OVMF/OVMF_VARS_4M.fd vars.fd
qemu-system-x86_64 -accel tcg -m 768 -display none -serial file:boot.log -monitor unix:monitor.sock,server=on,wait=off -no-reboot -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd -drive if=pflash,format=raw,file=vars.fd -cdrom dist/DriveOS-HyperV-x86_64.iso -boot d &
vm=$!
trap 'kill "$vm" 2>/dev/null || true' EXIT
for i in {1..120}; do
  if grep -q '^DRIVEOS_READY' boot.log; then
    python3 - <<'PY'
import socket, time
with socket.socket(socket.AF_UNIX) as monitor:
    monitor.connect("monitor.sock")
    for key in ("1", "ret"):
        monitor.sendall(("sendkey " + key + "\n").encode())
        time.sleep(0.4)
PY
    for attempt in {1..15}; do
      grep -q DRIVEOS_INFO_SELECTED boot.log && break
      sleep 1
    done
    grep -q DRIVEOS_INFO_SELECTED boot.log || { tail -100 boot.log; exit 1; }
    (cd dist && sha256sum DriveOS-HyperV-x86_64.iso > SHA256SUMS)
    exit 0
  fi
  sleep 1
done
tail -100 boot.log
exit 1
