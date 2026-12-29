#!/bin/sh
# Draw the checked-in Dusk launcher icons. Run from the repository root
# after editing assets/icon/src. Needs rsvg-convert.
set -e
SRC=assets/icon/src
RES=android/app/src/main/res

rsvg-convert -w 1024 -h 1024 $SRC/caldo.svg -o assets/icon/ic_launcher.png

mkdir -p linux/icon
cp $SRC/caldo.svg linux/icon/caldo.svg
rsvg-convert -w 256 -h 256 $SRC/caldo.svg -o linux/icon/caldo.png

# Legacy launchers and Samsung show the same page as Linux. On Samsung
# centre it in the middle 72dp of the 108dp adaptive layer.
for d in mdpi:48 hdpi:72 xhdpi:96 xxhdpi:144 xxxhdpi:192; do
  name=${d%:*}; legacy=${d#*:}
  layer=$((legacy * 108 / 48))
  page=$((legacy * 72 / 48))
  inset=$(((layer - page) / 2))
  mipmap=$RES/mipmap-$name
  drawable=$RES/drawable-$name
  mkdir -p "$mipmap" "$drawable"
  rsvg-convert -w "$legacy" -h "$legacy" $SRC/caldo.svg -o "$mipmap/ic_launcher.png"
  cp "$mipmap/ic_launcher.png" "$mipmap/ic_launcher_free.png"
  rsvg-convert -w "$page" -h "$page" --page-width "$layer" --page-height "$layer" \
    --left "$inset" --top "$inset" $SRC/caldo.svg -o "$drawable/ic_launcher_free_foreground.png"
  rsvg-convert -w "$layer" -h "$layer" $SRC/caldo_fg.svg -o "$drawable/ic_launcher_foreground.png"
  rsvg-convert -w "$layer" -h "$layer" $SRC/caldo_mono.svg -o "$drawable/ic_launcher_monochrome.png"
done
