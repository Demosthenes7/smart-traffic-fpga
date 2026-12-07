"""Generate the 160x480 static Chinese dashboard ROM (RGB332 + structural codes).

Structural pixel codes reserved for 24-bit RTL dashboard styling:
  0x00: canvas background
  0x01: card interior
  0x02: card border / divider
  0x03: pill interior (RTL highlights active pills)
  0x04: pill border   (RTL highlights active pills)
Text pixels are emitted as grayscale RGB332 levels >= 0x24 so they never collide
with structural codes and remain crisp under RTL active/inactive recoloring.
"""
from pathlib import Path
from PIL import Image, ImageDraw, ImageFont

root = Path(__file__).resolve().parents[1]
W, H = 160, 480

# Structural code map (0..4)
struct = [[0] * W for _ in range(H)]


def fill_rect(x0, y0, x1, y1, code):
    for y in range(max(0, y0), min(H, y1 + 1)):
        row = struct[y]
        for x in range(max(0, x0), min(W, x1 + 1)):
            row[x] = code


def draw_box(x0, y0, x1, y1, fill_code, border_code):
    fill_rect(x0, y0, x1, y1, fill_code)
    fill_rect(x0, y0, x1, y0, border_code)
    fill_rect(x0, y1, x1, y1, border_code)
    fill_rect(x0, y0, x0, y1, border_code)
    fill_rect(x1, y0, x1, y1, border_code)


# Top header bar
fill_rect(0, 0, W - 1, 27, 1)
fill_rect(0, 27, W - 1, 27, 2)

# Card 1: Current timing phase, stage and countdown
draw_box(5, 32, 154, 134, 1, 2)
# 6 phase pills (2 rows x 3 cols)
for x0, x1 in [(9, 54), (57, 102), (105, 150)]:
    draw_box(x0, 52, x1, 69, 3, 4)
    draw_box(x0, 72, x1, 89, 3, 4)
# 4 stage pills (2 rows x 2 cols)
for x0, x1 in [(9, 46), (49, 86)]:
    draw_box(x0, 94, x1, 111, 3, 4)
    draw_box(x0, 113, x1, 130, 3, 4)
# Countdown display recessed well
draw_box(91, 94, 150, 130, 0, 2)

# Card 2: Plan, adaptive mode and priority service level
draw_box(5, 139, 154, 227, 1, 2)
for x0, x1 in [(9, 54), (57, 102), (105, 150)]:
    draw_box(x0, 159, x1, 177, 3, 4)
for x0, x1 in [(9, 78), (81, 150)]:
    draw_box(x0, 181, x1, 199, 3, 4)
for x0, x1 in [(9, 54), (57, 102), (105, 150)]:
    draw_box(x0, 203, x1, 221, 3, 4)

# Card 3: Real-time EW/NS queue estimates + live meters
draw_box(5, 232, 154, 327, 1, 2)
draw_box(10, 275, 149, 283, 0, 2)
draw_box(10, 312, 149, 320, 0, 2)

# Card 4: Pending priority / pedestrian requests (6 individual indicators)
draw_box(5, 332, 154, 399, 1, 2)
for x0, x1 in [(9, 54), (57, 102), (105, 150)]:
    draw_box(x0, 353, x1, 370, 3, 4)
    draw_box(x0, 374, x1, 391, 3, 4)

# Card 5: Board controls & crosswalk legend
draw_box(5, 404, 154, 475, 1, 2)

# Render crisp Chinese text onto grayscale mask
text_mask = Image.new("L", (W, H), 0)
draw = ImageDraw.Draw(text_mask)
font_title = ImageFont.truetype("C:/Windows/Fonts/msyhbd.ttc", 14)
font_sec = ImageFont.truetype("C:/Windows/Fonts/msyh.ttc", 11)
font_pill = ImageFont.truetype("C:/Windows/Fonts/msyh.ttc", 11)
font_dir = ImageFont.truetype("C:/Windows/Fonts/msyhbd.ttc", 12)
font_small = ImageFont.truetype("C:/Windows/Fonts/msyh.ttc", 10)


def center_text(x0, y0, x1, y1, text, font):
    bbox = draw.textbbox((0, 0), text, font=font)
    tw, th = bbox[2] - bbox[0], bbox[3] - bbox[1]
    tx = x0 + (x1 - x0 + 1 - tw) // 2 - bbox[0]
    ty = y0 + (y1 - y0 + 1 - th) // 2 - bbox[1]
    draw.text((tx, ty), text, font=font, fill=255)


# Header
draw.text((14, 4), "智能交通监控", font=font_title, fill=255)

# Card 1 labels
draw.text((11, 34), "当前配时状态", font=font_sec, fill=230)
center_text(9, 52, 54, 69, "东西直", font_pill)
center_text(57, 52, 102, 69, "东西左", font_pill)
center_text(105, 52, 150, 69, "东西人", font_pill)
center_text(9, 72, 54, 89, "南北直", font_pill)
center_text(57, 72, 102, 89, "南北左", font_pill)
center_text(105, 72, 150, 89, "南北人", font_pill)
center_text(9, 94, 46, 111, "绿灯", font_pill)
center_text(49, 94, 86, 111, "黄灯", font_pill)
center_text(9, 113, 46, 130, "全红", font_pill)
center_text(49, 113, 86, 130, "夜闪", font_pill)
draw.text((135, 112), "秒", font=font_sec, fill=210)

# Card 2 labels
draw.text((11, 141), "配时方案 / 模式", font=font_sec, fill=230)
center_text(9, 159, 54, 177, "高峰", font_pill)
center_text(57, 159, 102, 177, "平峰", font_pill)
center_text(105, 159, 150, 177, "夜间", font_pill)
center_text(9, 181, 78, 199, "固定配时", font_pill)
center_text(81, 181, 150, 199, "自适应", font_pill)
center_text(9, 203, 54, 221, "普通", font_pill)
center_text(57, 203, 102, 221, "一般优", font_pill)
center_text(105, 203, 150, 221, "紧急优", font_pill)

# Card 3 labels
draw.text((11, 234), "实时排队 / 辆", font=font_sec, fill=230)
draw.text((24, 253), "东西", font=font_dir, fill=255)
draw.text((24, 290), "南北", font=font_dir, fill=255)

# Card 4 labels
draw.text((11, 335), "待处理请求", font=font_sec, fill=230)
center_text(9, 353, 54, 370, "东一般", font_pill)
center_text(57, 353, 102, 370, "南一般", font_pill)
center_text(105, 353, 150, 370, "东行人", font_pill)
center_text(9, 374, 54, 391, "东紧急", font_pill)
center_text(57, 374, 102, 391, "南紧急", font_pill)
center_text(105, 374, 150, 391, "南行人", font_pill)

# Card 5 labels
draw.text((11, 408), "KEY1 优先  KEY2 行人", font=font_small, fill=225)
draw.text((11, 424), "KEY3 手动加车 (SW3)", font=font_small, fill=225)
draw.text((11, 440), "SW1:0 方案  SW9 自适", font=font_small, fill=225)
draw.text((11, 456), "斑马线亮绿 = 行人放行", font=font_small, fill=245)

# Encode ROM bytes and write preview PNG matching RTL structural colors
STRUCT_RGB = {
    0: (0x11, 0x1c, 0x24),
    1: (0x19, 0x29, 0x35),
    2: (0x2b, 0x41, 0x52),
    3: (0x20, 0x32, 0x40),
    4: (0x30, 0x48, 0x5a),
}
mask_data = list(text_mask.getdata())
pixels = []
preview = Image.new("RGB", (W, H))
preview_px = []

for y in range(H):
    for x in range(W):
        alpha = mask_data[y * W + x]
        code = struct[y][x]
        if alpha >= 56:
            level = max(1, min(7, (alpha + 18) // 36))
            p = (level << 5) | (level << 2) | (level >> 1)
            pixels.append(p)
            v = int(level * 255 / 7)
            preview_px.append((v, v, v))
        else:
            pixels.append(code)
            preview_px.append(STRUCT_RGB[code])

preview.putdata(preview_px)
(root / "assets/panel.hex").write_text("".join(f"{p:02x}\n" for p in pixels))
(root / "assets/panel.mif").write_text(
    "WIDTH=8;\nDEPTH=76800;\nADDRESS_RADIX=UNS;\nDATA_RADIX=HEX;\nCONTENT BEGIN\n"
    + "".join(f"{i} : {p:02x};\n" for i, p in enumerate(pixels))
    + "END;\n"
)
preview.save(root / "assets/panel.png")
print(f"Generated panel ROM: {len(pixels)} pixels")
