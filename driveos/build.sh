#!/usr/bin/env bash
set -euo pipefail
sudo apt-get update -qq
sudo apt-get install -y --no-install-recommends linux-image-generic busybox-static grub-pc-bin grub-efi-amd64-bin grub-common xorriso mtools dosfstools qemu-system-x86 ovmf cpio gcc libc6-dev fonts-noto-cjk python3-pil
kernel=$(find /boot -maxdepth 1 -name 'vmlinuz-*-generic' | sort -V | tail -1)
version=${kernel##*/vmlinuz-}
mkdir -p root/{bin,sbin,proc,sys,dev,tmp,etc,run} iso/boot/grub dist
cp /bin/busybox root/bin/
while read -r applet; do
  [[ $applet == busybox ]] || ln -sf busybox "root/bin/$applet"
done < <(/bin/busybox --list)
for mod in hyperv_drm hid_hyperv hid_multitouch evdev psmouse hv_vmbus hyperv_keyboard i8042 atkbd virtio_pci virtio_input xhci_pci ehci_pci uhci_hcd ohci_pci hid_generic usbhid cdc_acm cp210x pl2303 ch341 ftdi_sio; do
  case "$mod" in hyperv_drm|hid_hyperv|evdev|hid_multitouch|psmouse) modinfo -k "$version" "$mod" >/dev/null 2>&1 || continue ;; esac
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
gcc -static -Os -Wall driveos/ui/home.c -o root/bin/home
/usr/bin/python3 - <<'ART'
from PIL import Image, ImageDraw, ImageFont
im=Image.new("RGB",(800,480),"#10202D")
d=ImageDraw.Draw(im)
def label(x,y,s,size,color):
    font=ImageFont.truetype("/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc",size,index=2)
    d.text((x,y),s,font=font,fill=color)
label(32,16,"DriveOS",36,"#FFFFFF")
label(33,72,"车机主页",22,"#91B1C0")
for i,(title,sub) in enumerate([("系统信息","内核与可用内存"),("卫星定位","USB 接收器 · 9600 波特率"),("终端","打开 Linux 命令行"),("电源","关闭系统")]):
    x=[32,409][i%2]; y=[122,268][i//2]
    d.rounded_rectangle((x,y,x+358,y+128),radius=12,fill="#243F50")
    label(x+20,y+18,title,31,"#F1FFFF")
    label(x+21,y+75,sub,18,"#A7C7CF")
label(32,422,"点击选择   /   方向键选择，回车打开   /   数字键 1–4",19,"#A7C7CF")
open("root/etc/home.rgb","wb").write(im.tobytes())
ART
cat > root/init <<'INIT'
#!/bin/sh
export PATH=/bin:/sbin
mount -t devtmpfs devtmpfs /dev
mount -t proc proc /proc
mount -t sysfs sysfs /sys
for m in hyperv_drm hid_hyperv hid_multitouch evdev psmouse hv_vmbus hyperv_keyboard i8042 atkbd virtio_pci virtio_input xhci_pci ehci_pci uhci_hcd ohci_pci hid_generic usbhid cdc_acm cp210x pl2303 ch341 ftdi_sio; do modprobe "$m" 2>/dev/null; done
echo DRIVEOS_READY | tee /dev/ttyS0 2>/dev/null
exec </dev/tty1 >/dev/tty1 2>&1
while :; do
  gui=1
  /bin/home
  choice=$?
  if [ "$choice" -gt 4 ]; then
    gui=0
    printf '\nDriveOS | 1 System info   2 USB GPS   3 Shell   4 Power off\n> '
    read -r choice || continue
  fi
  clear
  case "$choice" in
    1) uname -a; head -n 3 /proc/meminfo; echo DRIVEOS_INFO_SELECTED >/dev/ttyS0 2>/dev/null || : ;;
    2) found=0; for tty in /dev/ttyUSB* /dev/ttyACM*; do
         [ -c "$tty" ] || continue
         found=1; echo "$tty (10 seconds)"
         stty -F "$tty" 9600 raw -echo && timeout 10 cat "$tty"
       done
       [ "$found" = 1 ] || echo 'USB GPS not detected' ;;
    3) setsid cttyhack sh ;;
    4) printf "Power off? [y/N] "; read -r answer; [ "$answer" = y ] && poweroff -f ;;
  esac
  if [ "$gui" = 1 ] && { [ "$choice" = 1 ] || [ "$choice" = 2 ]; }; then printf "\\nPress Enter to return home "; read -r back; fi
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
grub-mkrescue -o dist/DriveOS-GUI-x86_64.iso iso
cp /usr/share/OVMF/OVMF_VARS_4M.fd vars.fd
qemu-system-x86_64 -accel tcg -m 768 -display none -serial file:boot.log -monitor unix:monitor.sock,server=on,wait=off -no-reboot -drive if=pflash,format=raw,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd -drive if=pflash,format=raw,file=vars.fd -cdrom dist/DriveOS-GUI-x86_64.iso -boot d &
vm=$!
trap 'kill "$vm" 2>/dev/null || true' EXIT
for i in {1..120}; do
  if grep -q 'DRIVEOS_GUI_READY' boot.log; then
    python3 - <<'PY'
import socket, time
with socket.socket(socket.AF_UNIX) as monitor:
    monitor.connect("monitor.sock")
    monitor.sendall(b"screendump home.ppm\n")
    time.sleep(1)
    for key in ("1",):
        monitor.sendall(("sendkey " + key + "\n").encode())
        time.sleep(0.4)
PY
    for attempt in {1..15}; do
      grep -q DRIVEOS_INFO_SELECTED boot.log && break
      sleep 1
    done
    grep -q DRIVEOS_INFO_SELECTED boot.log || { tail -100 boot.log; exit 1; }
    /usr/bin/python3 - <<'CHECK'
from PIL import Image
im=Image.open("home.ppm").convert("RGB")
x,y=im.size
assert im.getpixel((x*350//800,y*215//480))==(36,63,80), "Home card not visible"
im.save("dist/DriveOS-home.png")
CHECK
    (cd dist && sha256sum DriveOS-GUI-x86_64.iso > SHA256SUMS)
    exit 0
  fi
  sleep 1
done
tail -100 boot.log
exit 1
