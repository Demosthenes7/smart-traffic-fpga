"""Generate the 350x1050 2-bit anti-aliased Chinese dashboard alpha ROM.

Output files:
  assets/panel_1400p.hex  (367500 lines, 1 hex digit 0..3 per pixel)
  assets/panel_1400p.mif  (WIDTH=2; DEPTH=367500; ~72 M10K blocks = 18%)
  assets/panel_1400p.png  (visual preview with structural card/pill layout)
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

root = Path(__file__).resolve().parents[1]
W, H = 350, 1050

# Grayscale text alpha layer (0..255)
text_mask = Image.new("L", (W, H), 0)
draw = ImageDraw.Draw(text_mask)

font_title = ImageFont.truetype("C:/Windows/Fonts/msyhbd.ttc", 24)
font_sec   = ImageFont.truetype("C:/Windows/Fonts/msyhbd.ttc", 16)
font_pill  = ImageFont.truetype("C:/Windows/Fonts/msyh.ttc",   16)
font_dir   = ImageFont.truetype("C:/Windows/Fonts/msyhbd.ttc", 17)
font_sub   = ImageFont.truetype("C:/Windows/Fonts/msyh.ttc",   15)
font_tiny  = ImageFont.truetype("C:/Windows/Fonts/msyh.ttc",   13)
font_unit  = ImageFont.truetype("C:/Windows/Fonts/msyh.ttc",   18)


def center_text(x0, y0, x1, y1, text, font):
    bbox = draw.textbbox((0, 0), text, font=font)
    tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
    tx = x0 + (x1 - x0 + 1 - tw) // 2 - bbox[0]
    ty = y0 + (y1 - y0 + 1 - th) // 2 - bbox[1]
    draw.text((tx, ty), text, font=font, fill=255)


# Header bar (py 0..56)
draw.text((30, 12), "智能路口控制看板", font=font_title, fill=255)

# Card 1: Current timing state (px 12..337, py 72..292)
draw.text((22, 80), "当前配时状态", font=font_sec, fill=235)
# 6 phase pills (2 rows x 3 cols, 100x38, gap 6 -> x: 20..119, 126..225, 232..331)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["东西直", "东西左", "东西人"]):
    center_text(x0, 110, x1, 147, label, font_pill)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["南北直", "南北左", "南北人"]):
    center_text(x0, 154, x1, 191, label, font_pill)
# 4 stage pills (2 rows x 2 cols, 80x36, gap 6 -> x: 20..99, 106..185)
center_text(20,  204,  99, 239, "绿灯", font_pill)
center_text(106, 204, 185, 239, "黄灯", font_pill)
center_text(20,  246,  99, 281, "全红", font_pill)
center_text(106, 246, 185, 281, "夜闪", font_pill)
# Big countdown unit inside well (px 196..331, py 204..281)
draw.text((296, 248), "秒", font=font_unit, fill=230)

# Card 2: Plan, adaptive mode and priority service (px 12..337, py 308..504)
draw.text((22, 316), "配时方案 / 控制模式", font=font_sec, fill=235)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["高峰", "平峰", "夜间"]):
    center_text(x0, 346, x1, 385, label, font_pill)
center_text(20,  396, 171, 435, "固定配时", font_pill)
center_text(178, 396, 331, 435, "自适应",   font_pill)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["普通", "一般优先", "紧急优先"]):
    center_text(x0, 446, x1, 485, label, font_pill)

# Card 3: Real-time 4-movement queues (px 12..337, py 520..768)
draw.text((22, 528), "实时排队 / 辆（1:1 真实对应）", font=font_sec, fill=235)
# EW block
draw.text((40, 561), "东西总计", font=font_dir, fill=255)
for (x0, x1), label in zip([(124, 149), (152, 177), (180, 205), (208, 233)], ["停", "低", "中", "高"]):
    center_text(x0, 562, x1, 585, label, font_tiny)
draw.text((24,  622), "直行", font=font_sub, fill=230)
draw.text((178, 622), "左转", font=font_sub, fill=230)
# NS block
draw.text((40, 667), "南北总计", font=font_dir, fill=255)
for (x0, x1), label in zip([(124, 149), (152, 177), (180, 205), (208, 233)], ["停", "低", "中", "高"]):
    center_text(x0, 668, x1, 691, label, font_tiny)
draw.text((24,  728), "直行", font=font_sub, fill=230)
draw.text((178, 728), "左转", font=font_sub, fill=230)

# Card 4: Pending priority / pedestrian requests (px 12..337, py 784..914)
draw.text((22, 792), "待处理请求", font=font_sec, fill=235)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["东一般", "南一般", "东行人"]):
    center_text(x0, 822, x1, 857, label, font_pill)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["东紧急", "南紧急", "南行人"]):
    center_text(x0, 864, x1, 899, label, font_pill)

# Card 5: Legend & key hints (px 12..337, py 930..1038)
draw.text((24, 938),  "KEY1 优先请求   KEY2 行人请求", font=font_tiny, fill=230)
draw.text((24, 962),  "KEY3 手动加车（SW3 选方向）",  font=font_tiny, fill=230)
draw.text((24, 986),  "SW1:0 方案  SW6:5/8:7 车流档位", font=font_tiny, fill=230)
draw.text((24, 1010), "斑马线亮绿 = 行人放行（绿闪清场）", font=font_tiny, fill=245)

# Quantize grayscale mask to 2-bit alpha (0..3)
raw = list(text_mask.get_flattened_data()) if hasattr(text_mask, "get_flattened_data") else list(text_mask.getdata())
alphas = []
for v in raw:
    if v < 48:
        alphas.append(0)
    elif v < 120:
        alphas.append(1)
    elif v < 192:
        alphas.append(2)
    else:
        alphas.append(3)

(root / "assets/panel_1400p.hex").write_text("".join(f"{a}\n" for a in alphas))
(root / "assets/panel_1400p.mif").write_text(
    "WIDTH=2;\nDEPTH=367500;\nADDRESS_RADIX=UNS;\nDATA_RADIX=HEX;\nCONTENT BEGIN\n"
    + "".join(f"{i} : {a};\n" for i, a in enumerate(alphas))
    + "END;\n"
)

# Render crisp visual preview PNG showing cards + quantized text
prev = Image.new("RGB", (W, H), (0x0f, 0x19, 0x22))
pd = ImageDraw.Draw(prev)
pd.rectangle([0, 0, 349, 56], fill=(0x16, 0x24, 0x30))
pd.rectangle([14, 12, 20, 44], fill=(0x4c, 0xc3, 0xf0))
for box in [(12, 72, 337, 292), (12, 308, 337, 504), (12, 520, 337, 768),
            (12, 784, 337, 914), (12, 930, 337, 1038)]:
    pd.rectangle(box, fill=(0x16, 0x24, 0x30), outline=(0x28, 0x3d, 0x4f))
prev_px = prev.load()
for y in range(H):
    for x in range(W):
        a = alphas[y * W + x]
        if a:
            br, bg, bb = prev_px[x, y]
            t = a / 3.0
            prev_px[x, y] = (
                int(br + (0xf0 - br) * t),
                int(bg + (0xf6 - bg) * t),
                int(bb + (0xfa - bb) * t),
            )
prev.save(root / "assets/panel_1400p.png")
print(f"Generated 350x1050 2-bit panel ROM: {len(alphas)} pixels")
