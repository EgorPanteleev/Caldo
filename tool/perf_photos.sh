#!/bin/sh
# tool/perf_photos.sh [COUNT] — puts COUNT (240) camera-sized photos on the
# device adb sees, for the photo picker's part of the benchmark
# (integration_test/perf_test.dart), which tool/perf.sh lets read them.
# Made once: a folder already there is left as it is.
set -eu
count=${1:-240}
folder=/sdcard/Pictures/CaldoPerf
if [ "$(adb shell ls "$folder" 2>/dev/null | wc -l)" -ge "$count" ]; then
  echo "perf_photos.sh: $folder already holds them"
  exit 0
fi
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
i=0
while [ "$i" -lt "$count" ]; do
  # Noise under a gradient: a JPEG about as hard to shrink as a photo.
  magick -size 2000x1500 "plasma:hsl($((i * 37 % 360)),60%,50%)-hsl($((i * 91 % 360)),60%,40%)" \
    -quality 88 "$dir/perf_$i.jpg"
  i=$((i + 1))
done
adb shell mkdir -p "$folder"
adb push "$dir"/. "$folder" >/dev/null
adb shell content call --method scan_volume --uri content://media --arg external_primary >/dev/null
echo "perf_photos.sh: $count photos in $folder"
