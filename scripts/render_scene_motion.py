"""Convert actual RTL P6 pixel dumps to PNG and assemble labeled sequence sheets."""
from pathlib import Path
import json
from PIL import Image, ImageDraw, ImageFont

root = Path(__file__).resolve().parents[1]
out = root / "evidence/revision_20261207_175328/motion"
font = ImageFont.truetype("C:/Windows/Fonts/consola.ttf", 15)
manifest = {"source": "traffic_scene RTL with intersection/panel ROM", "frame_rate_hz": 60,
            "frame_updates": "one y=1 pass per frame; all active pixels sampled for exported frames",
            "signals": "controlled lifecycle scenarios; controller integration is tested separately",
            "pedestrian_names": {"EW": "west/east side crosswalks; people move north/south", "NS": "north/south crosswalks; people move east/west"},
            "collision_oracle": "exact car-body pixel-set intersections for every close pair at every update; decorative headlight beams excluded",
            "gif_playback": "slow inspection playback; the PNG frame numbers retain the original 60 Hz times",
            "scenarios": []}
groups = [*(f"vehicle_phase{i}" for i in range(4)), *(f"pedestrian_axis{i}" for i in range(2)), *(f"ui_group{i}" for i in range(6)), "single_waiting_route"]
for name in groups:
    candidates=[p for p in out.glob(name+"_f*.ppm") if p.stem.split("_f")[-1].isdigit()]
    by_frame={}
    for p in candidates:
        frame=int(p.stem.split("_f")[-1])
        if frame not in by_frame or p.stem.split("_f")[-1]==str(frame):by_frame[frame]=p
    files=[by_frame[k] for k in sorted(by_frame)]
    frames = []
    for p in files:
        im = Image.open(p)
        im.load()
        im.save(p.with_suffix(".png"))
        frames.append({"frame": int(p.stem.split("_f")[-1]), "png": p.with_suffix(".png").name})
    sheet = Image.new("RGB", (640 if len(frames)==1 else 1280, ((len(frames)+1)//2)*506), "#111c24")
    draw = ImageDraw.Draw(sheet)
    for n, f in enumerate(frames):
        left, top = (n % 2)*640, (n//2)*506
        frame=f["frame"]
        if name.startswith("vehicle"):
            label=("STOP QUEUE" if frame==0 else "INBOUND ZEBRA" if frame==15 else ("CONTINUOUS ARC" if name in ("vehicle_phase1","vehicle_phase3") else "IN INTERSECTION") if 54<=frame<=60 else "OUTBOUND EXIT" if frame==165 else "FULLY CLEARED")
        elif name.startswith("pedestrian"):
            label=("WAITING" if frame==1 else "FIRST STEP" if frame==10 else "ON ZEBRA" if 71<=frame<=73 else "FAR SIDEWALK" if frame==136 else "NEXT REQUEST" if frame==141 else "COMPLETED")
        elif name=="single_waiting_route":
            label=("STRAIGHT QUEUE" if frame==0 else "LEFT GREEN: HOLD ROUTE" if frame<120 else "STRAIGHT RELEASE" if frame==120 else "TRAVERSING INTERSECTION" if frame==180 else "CLEARED")
        else: label="BOARD COMMAND HELP"
        draw.text((left+10, top+5), f"{name}  f{frame:03d} {frame/60:.2f}s {label}", font=font, fill="#d5e4ee")
        sheet.paste(Image.open(out/f["png"]), (left,top+26))
    sheet.save(out/(name+"_sequence.png"))
    # A slow playback of consecutive exact RTL raster samples helps inspect the
    # circular-arc continuity. PNG files retain the full RGB source pixels.
    if name in ("vehicle_phase1", "vehicle_phase3"):
        consecutive=[f for f in frames if 54<=f["frame"]<=60]
        if len(consecutive)==7:
            ims=[Image.open(out/f["png"]).convert("RGB") for f in consecutive]
            ims[0].save(out/(name+"_arc_slow.gif"),save_all=True,append_images=ims[1:],duration=200,loop=0)
    if name.startswith("pedestrian_axis"):
        consecutive=[f for f in frames if 71<=f["frame"]<=73]
        if len(consecutive)==3:
            ims=[Image.open(out/f["png"]).convert("RGB") for f in consecutive]
            ims[0].save(out/(name+"_walk_slow.gif"),save_all=True,append_images=ims[1:],duration=250,loop=0)
    manifest["scenarios"].append({"name":name,"frames":frames,"sequence":name+"_sequence.png"})
(out/"manifest.json").write_text(json.dumps(manifest,indent=2),encoding="utf-8")
print(f"Rendered {sum(len(s['frames']) for s in manifest['scenarios'])} actual RTL frames in {len(groups)} sequence sheets")
