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
font_seg   = ImageFont.truetype("C:/Windows/Fonts/msyh.ttc",   15)
font_dir   = ImageFont.truetype("C:/Windows/Fonts/msyhbd.ttc", 18)
font_sub   = ImageFont.truetype("C:/Windows/Fonts/msyh.ttc",   14)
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

# Card 1: Current timing state (px 12..337, py 70..298)
draw.text((22, 78), "当前配时状态", font=font_sec, fill=235)
# 4-segment horizontal stage bar (py 106..134)
for (x0, x1), label in zip([(20, 97), (98, 175), (176, 253), (254, 331)], ["绿灯", "黄灯", "全红", "夜闪"]):
    center_text(x0, 106, x1, 134, label, font_seg)
# Wide hero countdown banner (px 20..331, py 142..198)
draw.text((38, 159), "阶段倒计时", font=font_sub, fill=215)
draw.text((284, 166), "秒", font=font_unit, fill=230)
# Directional release matrix (veh | ped split, with EW-blue / NS-orange dots)
for (x0, x1), label in zip([(34, 122), (128, 216), (232, 331)], ["东西直", "东西左", "东西人"]):
    center_text(x0, 210, x1, 243, label, font_pill)
for (x0, x1), label in zip([(34, 122), (128, 216), (232, 331)], ["南北直", "南北左", "南北人"]):
    center_text(x0, 251, x1, 284, label, font_pill)

# Card 2: Plan, adaptive mode and priority service (px 12..337, py 312..504)
draw.text((22, 320), "配时方案 / 控制模式", font=font_sec, fill=235)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["高峰", "平峰", "夜间"]):
    center_text(x0, 348, x1, 385, label, font_pill)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["固定配时", "纯逻辑", "AI 自适应"]):
    center_text(x0, 396, x1, 433, label, font_pill)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["普通", "一般优先", "紧急优先"]):
    center_text(x0, 444, x1, 481, label, font_pill)

# Card 3: Real-time queues with clear Total > Straight/Left hierarchy (px 12..337, py 518..770)
draw.text((22, 526), "实时排队（辆）", font=font_sec, fill=235)
# EW block
draw.text((40, 561), "东西", font=font_dir, fill=255)
for (x0, x1), label in zip([(92, 117), (120, 145), (148, 173), (176, 201)], ["停", "低", "中", "高"]):
    center_text(x0, 562, x1, 585, label, font_tiny)
draw.text((34,  621), "直行", font=font_tiny, fill=215)
draw.text((190, 621), "左转", font=font_tiny, fill=215)
# NS block
draw.text((40, 669), "南北", font=font_dir, fill=255)
for (x0, x1), label in zip([(92, 117), (120, 145), (148, 173), (176, 201)], ["停", "低", "中", "高"]):
    center_text(x0, 670, x1, 693, label, font_tiny)
draw.text((34,  729), "直行", font=font_tiny, fill=215)
draw.text((190, 729), "左转", font=font_tiny, fill=215)

# Card 4: Pending requests (Row 1 = East-West, Row 2 = North-South; Col = Ped -> Transit -> Emergency)
draw.text((22, 792), "待处理请求", font=font_sec, fill=235)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["东西行人", "东西一般", "东西紧急"]):
    center_text(x0, 822, x1, 857, label, font_pill)
for (x0, x1), label in zip([(20, 119), (126, 225), (232, 331)], ["南北行人", "南北一般", "南北紧急"]):
    center_text(x0, 864, x1, 899, label, font_pill)

# Card 5: Legend & key hints (px 12..337, py 928..1038)
draw.text((24, 937),  "KEY1 优先   KEY2 行人   KEY3 加车", font=font_tiny, fill=230)
draw.text((24, 961),  "SW2 选方向   SW4 紧急   SW3 开AI",  font=font_tiny, fill=230)
draw.text((24, 985),  "SW9 自适应   SW1:0 方案   SW8:5 车流", font=font_tiny, fill=230)
draw.text((24, 1009), "斑马线亮绿 = 行人放行（绿闪清场）", font=font_tiny, fill=245)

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
for box in [(12, 70, 337, 298), (12, 312, 337, 504), (12, 518, 337, 770),
            (12, 784, 337, 914), (12, 928, 337, 1038)]:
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
