#!/usr/bin/env bash
# 坚果 JMGO H70 分区备份：设备端 dd|gzip → adb pull
# 用法: bash backup_jmgo_h70.sh [serial] [outdir]
set -u

ADB="${ADB:-$LOCALAPPDATA/Android/platform-tools/adb.exe}"
S="${1:-192.168.3.25:5555}"
OUT="${2:-D:/Projects/MoVo_PC/backup/JMGO_H70_1.0.71}"

# 分区顺序：小→大，关键→次要（cache/data 不备）
PARTS="bootloader env tee misc boot recovery reserved cri_data crypt logo param instaboot system"

mkdir -p "$OUT"
: > "$OUT/manifest.txt"

echo "== 设备信息 ==" | tee -a "$OUT/manifest.txt"
MSYS2_ARG_CONV_EXCL='*' "$ADB" -s "$S" shell "getprop ro.build.display.id; getprop ro.build.version.incremental; cat /proc/version; ls -l /dev/block/ | grep -E 'mmcblk0p|brw.*(boot|system|data)'" 2>&1 | tr -d '\r' | tee -a "$OUT/manifest.txt"

for p in $PARTS; do
  echo "--- $p ---"
  t0=$(date +%s)
  MSYS2_ARG_CONV_EXCL='*' "$ADB" -s "$S" shell \
    "dd if=/dev/block/$p bs=1048576 2>/dev/null | gzip -1 > /data/local/tmp/$p.img.gz; ls -l /data/local/tmp/$p.img.gz" 2>&1 | tr -d '\r'
  MSYS2_ARG_CONV_EXCL='*' "$ADB" -s "$S" pull "/data/local/tmp/$p.img.gz" "$OUT/$p.img.gz" 2>&1 | tail -1
  MSYS2_ARG_CONV_EXCL='*' "$ADB" -s "$S" shell "rm -f /data/local/tmp/$p.img.gz" >/dev/null 2>&1
  t1=$(date +%s)
  raw=$(MSYS2_ARG_CONV_EXCL='*' "$ADB" -s "$S" shell "cat /sys/class/block/$p/size 2>/dev/null" 2>/dev/null | tr -d '\r')
  gzsz=$(stat -c%s "$OUT/$p.img.gz" 2>/dev/null || echo 0)
  sha=$(sha256sum "$OUT/$p.img.gz" | cut -d' ' -f1)
  printf "%-12s raw=%sKB gz=%sB sha256=%s 用时=%ss\n" "$p" "${raw:-?}" "$gzsz" "$sha" "$((t1-t0))" | tee -a "$OUT/manifest.txt"
done

echo "== 完成 ==" | tee -a "$OUT/manifest.txt"
ls -l "$OUT" | tee -a "$OUT/manifest.txt"
