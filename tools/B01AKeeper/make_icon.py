"""Draw an original translation-stick/Bluetooth app icon; no external assets."""
from pathlib import Path
import subprocess
import numpy as np
from PIL import Image, ImageDraw, ImageFilter


def draw_icon():
    scale = 2
    size = 1024 * scale
    yy, xx = np.mgrid[0:size, 0:size]
    t = np.clip((xx * .3 + yy * .7) / size, 0, 1)[..., None]
    top = np.array([35, 80, 143]); bottom = np.array([11, 26, 56])
    rgb = (top * (1-t) + bottom * t).astype(np.uint8)
    background = Image.fromarray(rgb).convert('RGBA')
    mask = Image.new('L', (size, size))
    ImageDraw.Draw(mask).rounded_rectangle((144, 144, size-144, size-144), radius=390, fill=255)
    background.putalpha(mask)
    d = ImageDraw.Draw(background)

    def box(coords):
        return tuple(int(v*scale) for v in coords)
    def line(points, fill, width):
        pts = [(int(x*scale), int(y*scale)) for x,y in points]
        w = int(width*scale)
        d.line(pts, fill=fill, width=w, joint='curve')
        r=w/2
        for x,y in (pts[0],pts[-1]):
            d.ellipse((x-r,y-r,x+r,y+r),fill=fill)

    # A narrow highlight gives the squircle a native macOS material edge.
    d.rounded_rectangle(box((74,74,950,950)), radius=194*scale, outline=(133,186,255,90), width=2*scale)
    # Soft contact shadow behind the physical recorder.
    shadow = Image.new('RGBA', (size,size))
    ImageDraw.Draw(shadow).rounded_rectangle(box((264,185,570,877)),radius=145*scale,fill=(0,5,25,160))
    background = Image.alpha_composite(background, shadow.filter(ImageFilter.GaussianBlur(24*scale)))
    d = ImageDraw.Draw(background)
    # White B01A-like translation stick: distinct at Dock sizes, no tiny lettering.
    d.rounded_rectangle(box((252,160,550,850)),radius=149*scale,fill=(174,196,224,255))
    d.rounded_rectangle(box((252,153,530,831)),radius=139*scale,fill=(244,249,255,255))
    d.rounded_rectangle(box((270,171,512,810)),radius=121*scale,outline=(255,255,255,220),width=4*scale)
    # Microphone grille.
    for y in [238,263,288]:
        for x in [365,399,433]:
            d.ellipse(box((x-5,y-5,x+5,y+5)),fill=(94,121,151,255))
    # Main physical button and recording indicator.
    d.ellipse(box((325,425,477,577)),fill=(34,69,107,255))
    d.ellipse(box((340,440,462,562)),fill=(248,252,255,255))
    d.ellipse(box((365,465,437,537)),fill=(255,145,62,255))
    d.rounded_rectangle(box((386,674,412,724)),radius=13*scale,fill=(50,181,239,255))
    # Bluetooth rune: separate from the audio waveform, recognisable at 32 px.
    cyan=(105,223,255,255)
    line([(711,228),(711,452)],cyan,17)
    line([(711,228),(783,291),(650,402)],cyan,17)
    line([(711,452),(783,389),(650,278)],cyan,17)
    # Warm speech waveform, large enough to read as audio rather than a utility box.
    orange=(255,158,66,255)
    for x,h in [(618,64),(668,132),(718,218),(768,150),(818,80)]:
        line([(x,660-h/2),(x,660+h/2)],orange,24)
    return background.resize((1024,1024),Image.Resampling.LANCZOS)


def main():
    root=Path(__file__).resolve().parent
    assets=root/'Assets';assets.mkdir(exist_ok=True)
    png=assets/'AppIcon.png';icns=assets/'AppIcon.icns';iconset=assets/'AppIcon.iconset'
    if png.exists() or icns.exists() or iconset.exists():
        raise SystemExit('Icon output already exists; preserve it before regenerating.')
    image=draw_icon();image.save(png)
    iconset.mkdir()
    for logical in [16,32,128,256,512]:
        for retina in [1,2]:
            suffix='@2x' if retina==2 else ''
            image.resize((logical*retina,logical*retina),Image.Resampling.LANCZOS).save(iconset/f'icon_{logical}x{logical}{suffix}.png')
    subprocess.run(['/usr/bin/iconutil','-c','icns',str(iconset),'-o',str(icns)],check=True)
    print('Created original 1024px preview and multi-resolution ICNS.')


if __name__=='__main__':
    main()
