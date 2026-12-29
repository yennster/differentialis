source tmpshots/lib.sh
python3 -m venv /tmp/v && /tmp/v/bin/pip -q install pillow
cat > /tmp/g.py <<'P'
import sys
from PIL import Image
Image.MAX_IMAGE_PIXELS=None
W,H=12000,12288
im=Image.effect_noise((W//8,H//8),60).resize((W,H),0).convert('RGB')
d='/tmp/f/'
im.save(d+'base.jpg',quality=80); im.save(d+'prog.jpg',quality=80,progressive=True)
im.save(d+'raw.bmp'); im.save(d+'raw.tif'); im.save(d+'lzw.tif',compression='tiff_lzw')
im.save(d+'onestrip.tif',strip_size=1<<31) if True else 0
im.save(d+'plain.png',compress_level=1)
im.convert('P',palette=1).save(d+'pal.gif'); im.save(d+'a.webp',quality=60) if max(W,H)<16383 else 0
P
mkdir -p /tmp/f; /tmp/v/bin/python /tmp/g.py 2>&1 | tail -3
sips -s format heic /tmp/f/base.jpg --out /tmp/f/a.heic >/dev/null 2>&1; sips -s format psd /tmp/f/base.jpg --out /tmp/f/a.psd > /dev/null 2>&1; sips -s format avif /tmp/f/base.jpg --out /tmp/f/a.avif > /dev/null 2>&1; sips -s format jp2 /tmp/f/base.jpg --out /tmp/f/a.jp2 > /dev/null 2>&1
ls -la /tmp/f
for f in /tmp/f/*; do for n in 1 2 3; do log "$(lim 60 /tmp/probe thumb $f $n 2>&1 | cut -c1-140)"; done; log "$(lim 60 /tmp/probe draw $f 1 2>&1 | cut -c1-140)"; done; true
