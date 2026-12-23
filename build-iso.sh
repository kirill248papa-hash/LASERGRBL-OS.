#!/bin/bash
# ==========================================================
#  LASERGRBL OS - build script (Debian 12 base, Core 2 Duo)
#  Usage: sudo bash build-iso.sh laseros-core2-duo.zip
# ==========================================================
set -e

ZIP_FILE="${1:-laseros-core2-duo.zip}"
ROOT="chroot-root"
OUT="out"
ISO="laseros-os-1.0-amd64.iso"

[ "$(id -u)" -eq 0 ] || { echo "Запусти через sudo"; exit 1; }
[ -f "$ZIP_FILE" ] || { echo "Нет файла $ZIP_FILE"; exit 1; }

echo "== 1. Инструменты сборки =="
apt-get update
apt-get install -y debootstrap squashfs-tools xorriso grub-pc-bin mtools dosfstools

echo "== 2. Базовая Debian 12 =="
debootstrap --arch=amd64 bookworm "$ROOT" http://deb.debian.org/debian

mount --bind /dev "$ROOT/dev"
mount --bind /proc "$ROOT/proc"
mount --bind /sys "$ROOT/sys"
trap "umount $ROOT/dev $ROOT/proc $ROOT/sys 2>/dev/null" EXIT

echo "== 3. Компоненты LASERGRBL OS внутрь =="
mkdir -p "$ROOT/tmp/laseros"
cp "$ZIP_FILE" "$ROOT/tmp/laseros/"

echo "== 4. Установка системы в chroot =="
cat > "$ROOT/tmp/laseros/setup.sh" << 'CHROOT'
#!/bin/bash
set -e
export DEBIAN_FRONTEND=noninteractive
cd /tmp/laseros

# база + лёгкий рабочий стол
apt-get update
apt-get install -y --no-install-recommends \
  linux-image-amd64 grub-pc lxde-core xorg \
  plymouth plymouth-themes \
  python3 python3-pil python3-serial \
  git sudo nano \
  network-manager xdg-user-dirs

# bCNC
pip3 install --break-system-packages bcnc 2>/dev/null || \
  (apt-get install -y python3-pip && pip3 install bcnc) || \
  echo "bCNC: поставить вручную после первого старта"

# пользователь
useradd -m -G dialout,video -s /bin/bash grbluser || true
echo "grbluser:laseros" | chpasswd
echo "grbluser ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/grbluser

# распаковка и установка наших компонентов
unzip -o laseros-core2-duo.zip -d /tmp/laseros/unpacked
for s in /tmp/laseros/unpacked/plymouth-theme/install-plymouth.sh \
         /tmp/laseros/unpacked/grbl-autostart/install.sh \
         /tmp/laseros/unpacked/img2gcode/install-gcode.sh \
         /tmp/laseros/unpacked/utils/setup-grblos.sh; do
  [ -f "$s" ] && bash "$s" || true
done

# zram и low-spec твики
if [ -f /tmp/laseros/unpacked/tweaks/low-spec.sh ]; then
  bash /tmp/laseros/unpacked/tweaks/low-spec.sh
fi

# автологин для LXDE
mkdir -p /etc/lightdm/lightdm.conf.d
cat > /etc/lightdm/lightdm.conf.d/50-autologin.conf << CONF
[Seat:*]
autologin-user=grbluser
autologin-user-timeout=0
CONF

# GRUB: quiet splash для plymouth-анимации
sed -i 's/GRUB_CMDLINE_LINUX_DEFAULT=.*/GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"/' /etc/default/grub || true
echo 'GRUB_TIMEOUT=1' >> /etc/default/grub

apt-get clean
CHROOT
chmod +x "$ROOT/tmp/laseros/setup.sh"

chroot "$ROOT" /bin/bash -c "mount -t devpts none /dev/pts 2>/dev/null; /tmp/laseros/setup.sh"

echo "== 5. Squashfs =="
mkdir -p "$OUT/squashfs" "$OUT/iso"
umount "$ROOT/dev" "$ROOT/proc" "$ROOT/sys" 2>/dev/null || true
mksquashfs "$ROOT" "$OUT/squashfs/filesystem.squashfs" -comp xz -b 1M -noappend

echo "== 6. ISO-структура =="
mkdir -p "$OUT/iso/isolinux" "$OUT/iso/boot/grub"
cp "$ROOT/boot/vmlinuz"* "$OUT/iso/isolinux/vmlinuz" 2>/dev/null || \
  cp "$ROOT/vmlinuz" "$OUT/iso/isolinux/vmlinuz" 2>/dev/null || true
INITRD=$(ls "$ROOT/boot/"initrd.img-* 2>/dev/null | head -1)
[ -n "$INITRD" ] && cp "$INITRD" "$OUT/iso/isolinux/initrd"
cp "$OUT/squashfs/filesystem.squashfs" "$OUT/iso/isolinux/"

cat > "$OUT/iso/boot/grub/grub.cfg" << GRUB
set timeout=1
set default=0
menuentry "LASERGRBL OS" {
    linux /isolinux/vmlinuz boot=live quiet splash
    initrd /isolinux/initrd
}
GRUB

echo "== 7. Сборка ISO =="
xorriso -as mkisofs \
  -o "$OUT/$ISO" \
  -isohybrid-mbr /usr/lib/ISOLINUX/isohdpfx.bin 2>/dev/null || \
xorriso -as mkisofs \
  -o "$OUT/$ISO" \
  -b isolinux/vmlinuz -c isolinux/boot.cat \
  -no-emul-boot -boot-load-size 4 -boot-info-table \
  -eltorito-alt-boot -e boot/grub/efi.img -no-emul-boot 2>/dev/null || \
xorriso -as mkisofs -o "$OUT/$ISO" -V "LASERGRBL_OS" "$OUT/iso"

echo "== ГОТОВО: $OUT/$ISO =="
