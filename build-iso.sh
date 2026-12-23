#!/usr/bin/env bash
set -uo pipefail

# === Build LASERGRBL OS (Debian 12 + LXDE, target: Core 2 Duo / 2 GB RAM) ===
# Логика установки встроена сюда. ZIP используется ТОЛЬКО как источник данных
# (скрипты, службы, правила udev, тема plymouth). Внутренний setup.sh НЕ запускается.

ZIPFILE="${1:-}"
if [ -z "$ZIPFILE" ]; then
  ZIPFILE=$(ls laseros*.zip 2>/dev/null | head -n1 || true)
fi
if [ -z "$ZIPFILE" ] || [ ! -f "$ZIPFILE" ]; then
  echo "ОШИБКА: не найден ZIP-архив с компонентами LASERGRBL OS"
  exit 1
fi
echo "Использую архив: $ZIPFILE"

WORK=/tmp/laseros-build
ROOTFS=$WORK/rootfs
OUT=output
rm -rf "$WORK"
mkdir -p "$ROOTFS" "$OUT"

echo "=== 1/7 debootstrap Debian 12 ==="
debootstrap --arch=amd64 --variant=minbase bookworm "$ROOTFS" http://deb.debian.org/debian

cp /etc/resolv.conf "$ROOTFS/etc/resolv.conf" || true

mount -t proc proc "$ROOTFS/proc"
mount --bind /dev "$ROOTFS/dev"
mount -t devpts devpts "$ROOTFS/dev/pts"
mount -t sysfs sys "$ROOTFS/sys"
MOUNTED=1

echo "=== 2/7 установка пакетов в chroot (без pip) ==="
chroot "$ROOTFS" bash -c '
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y --no-install-recommends \
  linux-image-amd64 live-boot systemd-sysv locales sudo \
  lxde-core xorg xterm python3 python3-pil python3-serial \
  network-manager pciutils usbutils xz-utils file nano less
apt-get clean
'

echo "=== 3/7 пользователь и локаль ==="
chroot "$ROOTFS" bash -c '
useradd -m -s /bin/bash laser || true
echo "laser:laser" | chpasswd
usermod -aG dialout,video laser || true
echo "laser ALL=(ALL) NOPASSWD: ALL" > /etc/sudoers.d/laser
sed -i "s/^# ru_RU.UTF-8 UTF-8/ru_RU.UTF-8 UTF-8/" /etc/locale.gen || true
locale-gen || true
echo "LANG=ru_RU.UTF-8" > /etc/default/locale || true
echo "laseros" > /etc/hostname
echo "127.0.1.1 laseros" >> /etc/hosts
'

echo "=== 4/7 распаковка ZIP на хосте и раскладка файлов ==="
mkdir -p "$WORK/files"
unzip -o "$ZIPFILE" -d "$WORK/files" >/dev/null
# если внутри есть вложенный архив (laseros-files.zip) — распаковать и его
for f in "$WORK/files"/*.zip; do
  [ -f "$f" ] && unzip -o "$f" -d "$WORK/files" >/dev/null || true
done

mkdir -p "$ROOTFS/etc/udev/rules.d" "$ROOTFS/etc/systemd/system" \
         "$ROOTFS/usr/local/bin" "$ROOTFS/usr/share/plymouth/themes"

# правила udev из архива
find "$WORK/files" -name "*.rules" -exec cp {} "$ROOTFS/etc/udev/rules.d/" \; 2>/dev/null || true
# systemd-службы из архива
find "$WORK/files" -name "*.service" -exec cp {} "$ROOTFS/etc/systemd/system/" \; 2>/dev/null || true
# python-скрипты (конвертер, watcher) из архива
find "$WORK/files" -name "*.py" -exec install -m755 {} "$ROOTFS/usr/local/bin/" \; 2>/dev/null || true
# shell-скрипты (кроме setup*, install*, build*) — в /usr/local/bin
find "$WORK/files" -name "*.sh" \
  ! -name "setup*.sh" ! -name "install*.sh" ! -name "build*.sh" ! -name "build-iso.sh" \
  -exec bash -c 'src="$1"; cp "$src" "$2/usr/local/bin/$(basename "$src")"' _ {} "$ROOTFS" \; 2>/dev/null || true
# тема plymouth из архива (если есть)
find "$WORK/files" -type d -iname "*laseros*" -path "*plymouth*" \
  -exec cp -r {} "$ROOTFS/usr/share/plymouth/themes/" \; 2>/dev/null || true

echo "=== 5/7 встроенная настройка системы ==="
# --- udev-правило для GRBL (если из архива не пришло) ---
if [ ! -f "$ROOTFS/etc/udev/rules.d/99-grbl.rules" ]; then
cat > "$ROOTFS/etc/udev/rules.d/99-grbl.rules" <<'EOF'
SUBSYSTEM=="tty", ATTRS{idVendor}=="2341", SYMLINK+="grbl", MODE="0666"
SUBSYSTEM=="tty", ATTRS{idVendor}=="1a86", SYMLINK+="grbl", MODE="0666"
SUBSYSTEM=="tty", ATTRS{idVendor}=="0403", SYMLINK+="grbl", MODE="0666"
SUBSYSTEM=="tty", ATTRS{idVendor}=="10c4", SYMLINK+="grbl", MODE="0666"
EOF
fi

# --- службы GRBL (если из архива не пришли) ---
if [ ! -f "$ROOTFS/etc/systemd/system/grbl-autostart.service" ]; then
cat > "$ROOTFS/etc/systemd/system/grbl-autostart.service" <<'EOF'
[Unit]
Description=GRBL autostart - wait for Arduino and prepare /dev/grbl
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/usr/local/bin/grbl-autostart.sh
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF
fi

if [ ! -f "$ROOTFS/etc/systemd/system/grbl-watcher.service" ]; then
cat > "$ROOTFS/etc/systemd/system/grbl-watcher.service" <<'EOF'
[Unit]
Description=GRBL watcher - convert images dropped into ~/LaserJobs
After=multi-user.target

[Service]
Type=simple
User=laser
ExecStart=/usr/local/bin/grbl-watcher.sh
Nice=10
MemoryMax=200M
Restart=on-failure
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
fi

# --- встроенные скрипты (если из архива не пришли) ---
if [ ! -f "$ROOTFS/usr/local/bin/grbl-autostart.sh" ]; then
cat > "$ROOTFS/usr/local/bin/grbl-autostart.sh" <<'EOF'
#!/bin/bash
# Ждёт появления GRBL-платы и готовит ссылку /dev/grbl
for i in $(seq 1 60); do
  dev=$(ls /dev/ttyUSB* /dev/ttyACM* 2>/dev/null | head -n1)
  if [ -n "$dev" ]; then
    ln -sf "$dev" /dev/grbl
    echo "GRBL-плата найдена: $dev -> /dev/grbl"
    exit 0
  fi
  sleep 2
done
echo "GRBL-плата не найдена за 120 секунд"
exit 0
EOF
fi

if [ ! -f "$ROOTFS/usr/local/bin/grbl-watcher.sh" ]; then
cat > "$ROOTFS/usr/local/bin/grbl-watcher.sh" <<'EOF'
#!/bin/bash
# Следит за ~/LaserJobs: картинка -> G-code
JOBS=/home/laser/LaserJobs
mkdir -p "$JOBS"
while true; do
  for f in "$JOBS"/*.png "$JOBS"/*.jpg "$JOBS"/*.jpeg "$JOBS"/*.bmp; do
    [ -f "$f" ] || continue
    out="${f%.*}.gcode"
    [ -f "$out" ] && continue
    python3 /usr/local/bin/laser-convert.py "$f" "$out" 2>>/tmp/grbl-converter.log \
      && mv "$f" "$f.done" || true
  done
  sleep 3
done
EOF
fi

if [ ! -f "$ROOTFS/usr/local/bin/laser-convert.py" ]; then
cat > "$ROOTFS/usr/local/bin/laser-convert.py" <<'EOF'
#!/usr/bin/env python3
# Конвертер картинок в G-code (grayscale + порог, экономно по памяти)
import sys
from PIL import Image

def main():
    src, dst = sys.argv[1], sys.argv[2]
    img = Image.open(src).convert("L")
    # ограничим размер для экономии RAM на 2 ГБ
    w, h = img.size
    if max(w, h) > 2000:
        k = 2000 / max(w, h)
        img = img.resize((int(w*k), int(h*k)))
    w, h = img.size
    px = img.load()
    lines = ["G21", "G90", "M3 S1000"]
    step = 0.1  # мм на пиксель
    burn = "M3 S1000"; off = "M5"
    for y in range(h):
        row = []
        for x in range(w):
            if px[x, y] < 128:
                row.append((x, y))
        if not row:
            continue
        # трассировка строки: чередование направления (змея)
        rev = y % 2 == 1
        if rev: row.reverse()
        prev = None
        for x, yy in row:
            X = x*step; Y = yy*step
            if prev is None or (abs(x-prev[0]) > 1):
                lines.append(off); lines.append(f"G0 X{X:.2f} Y{Y:.2f}")
                lines.append(burn)
            else:
                lines.append(f"G1 X{X:.2f} Y{Y:.2f} F1500")
            prev = (x, yy)
        lines.append(off)
    lines.append("M5"); lines.append("M30")
    with open(dst, "w") as f:
        f.write("\n".join(lines))
    print(f"OK: {dst}, строк G-code: {len(lines)}")

if __name__ == "__main__":
    main()
EOF
fi

chmod +x "$ROOTFS/usr/local/bin/"*.sh 2>/dev/null || true
chmod +x "$ROOTFS/usr/local/bin/"*.py 2>/dev/null || true

# --- каталоги и автостарт рабочего стола ---
mkdir -p "$ROOTFS/home/laser/LaserJobs"
chmod 777 "$ROOTFS/home/laser/LaserJobs"

# tty1 автологин (без display manager — экономия ~150 МБ RAM)
mkdir -p "$ROOTFS/etc/systemd/system/getty@tty1.service.d"
cat > "$ROOTFS/etc/systemd/system/getty@tty1.service.d/autologin.conf" <<'EOF'
[Service]
ExecStart=
ExecStart=-/sbin/agetty --autologin laser --noclear %I $TERM
EOF

cat > "$ROOTFS/home/laser/.bash_profile" <<'EOF'
[ -z "$DISPLAY" ] && [ "$(tty)" = "/dev/tty1" ] && exec startx
EOF

cat > "$ROOTFS/home/laser/.xinitrc" <<'EOF'
exec startlxde
EOF
chroot "$ROOTFS" chown -R laser:laser /home/laser

# --- автозапуск bCNC в LXDE (если поставлен) ---
mkdir -p "$ROOTFS/home/laser/.config/autostart"
cat > "$ROOTFS/home/laser/.config/autostart/bcnc.desktop" <<'EOF'
[Desktop Entry]
Type=Application
Name=bCNC
Exec=sh -c 'command -v bcnc >/dev/null && bcnc || true'
X-GNOME-Autostart-enabled=true
EOF
chroot "$ROOTFS" chown -R laser:laser /home/laser/.config

# --- оптимизации под 2 ГБ RAM ---
# zram: сжатый swap в памяти
cat > "$ROOTFS/etc/systemd/system/zram-swap.service" <<'EOF'
[Unit]
Description=Enable zram swap
After=multi-user.target

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'modprobe zram; echo lz4 > /sys/block/zram0/comp_algorithm 2>/dev/null; echo 1073741824 > /sys/block/zram0/disksize; mkswap /dev/zram0; swapon -p 100 /dev/zram0'
RemainAfterExit=yes

[Install]
WantedBy=multi-user.target
EOF

# --- отключаем лишнее (Core 2 Duo / 2 ГБ) ---
chroot "$ROOTFS" bash -c '
systemctl mask cups cups-browsed bluetooth ModemManager avahi-daemon 2>/dev/null || true
systemctl enable NetworkManager grbl-autostart grbl-watcher zram-swap 2>/dev/null || true
'

# --- GRUB ---
mkdir -p "$ROOTFS/etc/default"
cat > "$ROOTFS/etc/default/grub" <<'EOF'
GRUB_CMDLINE_LINUX_DEFAULT="quiet splash"
GRUB_TIMEOUT=3
GRUB_TIMEOUT_STYLE=hidden
EOF

echo "=== 6/7 очистка ==="
umount -l "$ROOTFS/proc" "$ROOTFS/dev/pts" "$ROOTFS/dev" "$ROOTFS/sys" 2>/dev/null || true
MOUNTED=0
chroot "$ROOTFS" apt-get clean
rm -rf "$ROOTFS/var/lib/apt/lists"/* "$ROOTFS/tmp"/* 2>/dev/null || true

echo "=== 7/7 squashfs и ISO ==="
mkdir -p "$WORK/iso/live" "$WORK/iso/boot/grub"
cp "$ROOTFS/boot"/vmlinuz-* "$WORK/iso/live/vmlinuz" 2>/dev/null || true
cp "$ROOTFS/boot"/initrd.img-* "$WORK/iso/live/initrd.img" 2>/dev/null || true
mksquashfs "$ROOTFS" "$WORK/iso/live/filesystem.squashfs" -comp xz -noappend

cat > "$WORK/iso/boot/grub/grub.cfg" <<'EOF'
set default=0
set timeout=5
set timeout_style=hidden
menuentry "LASERGRBL OS" {
  linux /live/vmlinuz boot=live quiet splash lang=ru
  initrd /live/initrd.img
}
menuentry "LASERGRBL OS (safe, nomodeset)" {
  linux /live/vmlinuz boot=live quiet nomodeset
  initrd /live/initrd.img
}
EOF

cat > "$WORK/iso/isolinux.cfg" 2>/dev/null || true

grub-mkrescue -o "$OUT/laseros-os-1.0-amd64.iso" "$WORK/iso" \
  2>/dev/null || grub-mkrescue -o "$OUT/laseros-os-1.0-amd64.iso" "$WORK/iso"

[ -f "$OUT/laseros-os-1.0-amd64.iso" ] || { echo "ОШИБКА: ISO не создан"; exit 1; }
echo "ГОТОВО: $OUT/laseros-os-1.0-amd64.iso"
ls -lh "$OUT"
