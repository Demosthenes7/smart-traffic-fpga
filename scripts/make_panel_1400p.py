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

# Card 1: Current timing state (px 12..337, py 68..316)
draw.text((22, 74), "当前配时状态", font=font_sec, fill=235)
# 6 phase pills (2 rows x 3 cols, 100x36, gap 6 -> x: 20..119, 126..225, 232..331)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["东西直", "东西左", "东西人"]):
    center_text(x0, 104, x1, 139, label, font_pill)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["南北直", "南北左", "南北人"]):
    center_text(x0, 146, x1, 181, label, font_pill)
# 4 stage pills (2 rows x 2 cols, 80x36, gap 6 -> x: 20..99, 106..185)
center_text(20,  194,  99, 229, "绿灯", font_pill)
center_text(106, 194, 185, 229, "黄灯", font_pill)
center_text(20,  236,  99, 271, "全红", font_pill)
center_text(106, 236, 185, 271, "夜闪", font_pill)
# Big countdown unit inside well (px 196..331, py 194..271)
draw.text((296, 238), "秒", font=font_unit, fill=230)
# Mode status strip (py 282..306)
center_text(20,  282, 171, 306, "人车并行放行", font_tiny)
center_text(178, 282, 331, 306, "夜间静谧巡航", font_tiny)

# Card 2: Plan, adaptive mode and priority service (px 12..337, py 328..518)
draw.text((22, 334), "配时方案 / 控制模式", font=font_sec, fill=235)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["高峰", "平峰", "夜间"]):
    center_text(x0, 364, x1, 401, label, font_pill)
center_text(20,  412, 171, 449, "固定配时", font_pill)
center_text(178, 412, 331, 449, "自适应",   font_pill)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["普通", "一般优先", "紧急优先"]):
    center_text(x0, 460, x1, 497, label, font_pill)

# Card 3: Real-time 4-movement queues (px 12..337, py 530..774)
draw.text((22, 536), "实时排队 / 辆（1:1 真实对应）", font=font_sec, fill=235)
# EW block (py 566..660)
draw.text((40, 570), "东西总计", font=font_dir, fill=255)
for (x0, x1), label in zip([(124, 149), (152, 177), (180, 205), (208, 233)], ["停", "低", "中", "高"]):
    center_text(x0, 571, x1, 594, label, font_tiny)
draw.text((24,  630), "直行", font=font_sub, fill=230)
draw.text((178, 630), "左转", font=font_sub, fill=230)
# NS block (py 670..764)
draw.text((40, 674), "南北总计", font=font_dir, fill=255)
for (x0, x1), label in zip([(124, 149), (152, 177), (180, 205), (208, 233)], ["停", "低", "中", "高"]):
    center_text(x0, 675, x1, 698, label, font_tiny)
draw.text((24,  734), "直行", font=font_sub, fill=230)
draw.text((178, 734), "左转", font=font_sub, fill=230)

# Card 4: Pending priority / pedestrian requests (px 12..337, py 786..912)
draw.text((22, 792), "待处理请求", font=font_sec, fill=235)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["东一般", "南一般", "东行人"]):
    center_text(x0, 822, x1, 857, label, font_pill)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["东紧急", "南紧急", "南行人"]):
    center_text(x0, 864, x1, 899, label, font_pill)

# Card 5: Legend & key hints (px 12..337, py 924..1038)
draw.text((24, 932),  "KEY1 优先请求   KEY2 行人请求", font=font_tiny, fill=230)
draw.text((24, 956),  "KEY3 手动加车（SW3 选方向）",  font=font_tiny, fill=230)
draw.text((24, 980),  "SW1:0 方案  SW6:5/8:7 车流档位", font=font_tiny, fill=230)
draw.text((24, 1004), "斑马线亮绿 = 行人放行（绿闪清场）", font=font_tiny, fill=245)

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
for box in [(12, 68, 337, 316), (12, 328, 337, 518), (12, 530, 337, 774),
            (12, 786, 337, 912), (12, 924, 337, 1038)]:
    pd.rectangle(box, fill=(0x16, 0x24, 0x30), outline=(0x28, 0x3d, 0x4f))
# Composite 2-bit alpha text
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
