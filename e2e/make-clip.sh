#!/bin/bash
# A three-second frame-stepping fixture. The moving disc, grid and short test tone
# are generated entirely by FFmpeg. No external recording or sound file is used.
set -euo pipefail
cd "$(dirname "$0")"
ffmpeg -v error -y \
  -f lavfi -i 'color=c=0x172545:s=1280x720:r=60:d=3,drawgrid=w=80:h=80:c=white@0.08' \
  -f lavfi -i 'color=c=0xF4C447:s=64x64:r=60:d=3,format=yuva444p,geq=lum=lum(X\,Y):cb=cb(X\,Y):cr=cr(X\,Y):a=if(lte(hypot(X-32\,Y-32)\,31)\,255\,0)' \
  -f lavfi -i 'sine=frequency=660:sample_rate=48000:duration=3,afade=t=out:st=0.04:d=0.08,volume=0.15' \
  -filter_complex '[0][1]overlay=x=48+360*t:y=560-440*abs(sin(PI*t))[video]' \
  -map '[video]' -map 2:a -map_metadata -1 -c:v libx264 -pix_fmt yuv420p -c:a aac -t 3 coin.mp4
