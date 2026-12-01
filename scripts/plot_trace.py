"""Draw an SVG timing diagram from actual ModelSim samples (stdlib only)."""
from pathlib import Path
import hashlib, json, html

root=Path(__file__).resolve().parent.parent
trace=root/'logs'/'core_trace.log'
keys=['second','scenario','stage','phase','service','plan','green','yellow','red','ped','countdown']
rows=[dict(zip(keys,map(int,line.split()))) for line in trace.read_text().splitlines()[1:] if line.strip()]
out=root/'evidence';out.mkdir(exist_ok=True)
parts=['<svg xmlns="http://www.w3.org/2000/svg" width="1600" height="1090" viewBox="0 0 1600 1090"><style>text{font-family:Microsoft YaHei,Arial,sans-serif;fill:#213547} .small{font-size:17px;fill:#566779}</style><rect width="1600" height="1090" fill="#f6f8fa"/>']
def rect(x,y,w,h,c,rx=0):parts.append(f'<rect x="{x:.2f}" y="{y:.2f}" width="{w:.2f}" height="{h:.2f}" rx="{rx}" fill="{c}"/>')
def text(x,y,s,size=19,color=None,anchor='start',weight='normal'):
    parts.append(f'<text x="{x}" y="{y}" font-size="{size}" text-anchor="{anchor}" font-weight="{weight}"'+(f' style="fill:{color}"' if color else '')+'>'+html.escape(s)+'</text>')
def runs(data,predicate):
    result=[];start=None
    for i,r in enumerate(data):
        active=predicate(r)
        if active and start is None:start=i
        if start is not None and (not active or i==len(data)-1):
            end=i if not active else i+1;result.append((start,end-start));start=None
    return result

text(70,55,'智能交通灯主体  真实仿真时序节选',32,weight='bold')
text(70,87,'Quartus Standard 17.1  /  ModelSim Starter 10.5b',18,'#687b8d')
for x,c,label in [(70,'#259b68','车辆绿灯'),(330,'#2689b8','行人绿灯'),(590,'#e7af35','黄灯 / 夜间黄闪'),(1010,'#fce3e0','全红清空')]:
    rect(x,112,24,18,c,3);text(x+36,129,label,18)
labels=['东西直行','东西左转','南北直行','南北左转','东西行人','南北行人']
panels=[(4,'紧急请求抢占一般优先服务'),(8,'双向行人排队  两次过街之间插入车辆相位'),(10,'夜间黄闪  紧急通行15秒后恢复夜间方案')]
for index,(scenario,title) in enumerate(panels):
    data=[r for r in rows if r['scenario']==scenario]
    if not data:raise RuntimeError(f'Missing real samples for scenario {scenario}')
    y=174+index*284;left=196;width=1320;unit=width/len(data);lane_h=28
    rect(63,y-14,1476,265,'white',10);text(82,y+18,title,23,weight='bold')
    top=y+36
    for a,b in runs(data,lambda r:r['stage']==2):rect(left+a*unit,top,b*unit,6*lane_h,'#fce3e0')
    for t in range(0,len(data)+1,5):
        parts.append(f'<path d="M {left+t*unit:.2f},{top} v {6*lane_h}" stroke="#dfe6ed" stroke-width="1"/>')
        text(left+t*unit,top+6*lane_h+25,str(t),15,'#708396','middle')
    for lane,label in enumerate(labels):
        ly=top+lane*lane_h;text(left-18,ly+20,label,17,anchor='end')
        mask=1<<(lane if lane<4 else lane-4)
        for a,b in runs(data,lambda r,mask=mask,lane=lane:bool((r['green'] if lane<4 else r['ped'])&mask)):
            rect(left+a*unit,ly+3,b*unit,22,'#259b68' if lane<4 else '#2689b8',2)
            segment=data[a:a+b];label=''
            if lane>=4:label=f'{b} s'
            elif all(r['service']==2 for r in segment):label=f'紧急 {b} s'
            elif all(r['service']==1 for r in segment):label='一般优先'
            if label and b*unit>72:text(left+(a+b/2)*unit,ly+19,label,15,'white','middle')
        if lane<4:
            for a,b in runs(data,lambda r,mask=mask:bool(r['yellow']&mask)):rect(left+a*unit,ly+3,b*unit,22,'#e7af35',2)
    text(left+width,top+6*lane_h+48,'场景内逻辑秒',16,'#708396','end')
text(70,1055,'来源：ModelSim逐秒采样 core_trace.log；图中状态未重新模拟。安全过渡和放行时长由自检断言独立核验。',17,'#526477')
parts.append('</svg>')
(out/'simulation_timeline.svg').write_text(''.join(parts),encoding='utf-8')
(out/'timeline_provenance.json').write_text(json.dumps({'source':str(trace),'sha256':hashlib.sha256(trace.read_bytes()).hexdigest(),'sample_count':len(rows),'scenarios':[x[0] for x in panels]},ensure_ascii=False,indent=2),encoding='utf-8')
print('PLOT_FROM_REAL_MODELSIM_TRACE_PASS',len(rows))
