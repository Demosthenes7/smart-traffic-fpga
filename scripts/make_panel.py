"""Static Chinese captions; live numeric fields are drawn by RTL."""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont
root=Path(__file__).resolve().parents[1]
im=Image.new('RGB',(160,480),'#18252e'); d=ImageDraw.Draw(im)
font=ImageFont.truetype('C:/Windows/Fonts/msyh.ttc',14)
for xy,text in [((10,20),'智能路口'),((10,65),'剩余时间 / 秒'),((10,135),'相位编号'),((10,195),'方案 0峰 1平 2夜'),((10,255),'东西排队 / 辆'),((10,315),'南北排队 / 辆'),((10,375),'待处理请求'),((10,425),'KEY1 优先'),((10,445),'KEY2 行人')]:
    d.text(xy,text,font=font,fill='#e5eeed')
pixels=[((r>>5)<<5)|((g>>5)<<2)|(b>>6) for r,g,b in im.getdata()]
(root/'assets/panel.hex').write_text(''.join(f'{p:02x}\n' for p in pixels))
(root/'assets/panel.mif').write_text('WIDTH=8;\nDEPTH=76800;\nADDRESS_RADIX=UNS;\nDATA_RADIX=HEX;\nCONTENT BEGIN\n'+''.join(f'{i} : {p:02x};\n' for i,p in enumerate(pixels))+'END;\n')
im.save(root/'assets/panel.png')
