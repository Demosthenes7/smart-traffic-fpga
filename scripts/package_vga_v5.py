"""Package the validated VGA-only V5 project using file contents, without digests."""
from pathlib import Path
import shutil, zipfile, datetime, json, re
root=Path(__file__).resolve().parents[1]
evidence=Path('evidence/revision_20261207_175328')
required={
 'logs/vga_control_revision.log':'VGA_CONTROL_PASS',
 'logs/vga_board_control.log':'VGA_BOARD_CONTROL_PASS',
 'logs/vga_v5_cdc.log':'VGA_V5_CDC_PASS',
 'logs/vga_v5_integration.log':'VGA_V5_INTEGRATION_PASS',
 'logs/vga_v5_demo.log':'VGA_V5_DEMO_PASS',
 'logs/scene_motion.log':'TRAFFIC_SCENE_MOTION_PASS',
 'logs/vga_v5_video.log':'VGA_VIDEO_PASS',
 'logs/vga_v5_full_compile.log':'Quartus Prime Full Compilation was successful. 0 errors',
}
for name,token in required.items():
 text=(root/name).read_text(errors='replace')
 if token not in text or re.search(r'\*\* (?:Fatal|Error):',text):
  raise RuntimeError('Missing successful final evidence: '+name)
timing=(root/'output_files/traffic_smart_vga.sta.summary').read_text()
slacks=[float(v) for v in re.findall(r'^Slack\s*:\s*(-?[0-9.]+)',timing,re.M)]
if not slacks or min(slacks)<0: raise RuntimeError('Timing has not passed')
by_kind={}
for block in timing.split('\n\n'):
 t=re.search(r'Type\s*:\s*(.+)',block);v=re.search(r'Slack\s*:\s*(-?[0-9.]+)',block)
 if t and v:
  kind='setup' if ' Setup ' in t[1] else 'hold' if ' Hold ' in t[1] else 'pulse'
  by_kind.setdefault(kind,[]).append(float(v[1]))

stamp=datetime.datetime.now().strftime('%Y%m%d_%H%M%S')
folder=root/'deliverables'/('VGA_V5_'+stamp)
folder.mkdir(parents=True,exist_ok=False)
files=set()
for name in ['traffic_smart_vga.qpf','traffic_smart_vga.qsf','traffic_smart_vga.sdc',
             'board_pins.tcl','vga_pins.tcl','modelsim.ini','AGENTS.md',
             'VGA_V5_操作说明.txt','VGA_V5_验证记录.txt',
             'compile_vga.cmd','run_vga_sim.cmd','open_vga.cmd',
             'preview/vga-v5.html','preview/intersection.html',
             'evidence/vga-v5-publication.json','evidence/vga-v5-preview-validation.json']:
 files.add(Path(name))
qsf=(root/'traffic_smart_vga.qsf').read_text()
for name in re.findall(r'-name VERILOG_FILE ([^\s]+)',qsf): files.add(Path(name))
for folder_name in ['ip/pixel_pll','assets']:
 for f in (root/folder_name).rglob('*'):
  if f.is_file() and f.suffix in ['.qip','.qsys','.v','.sv','.tcl','.xml','.sdc','.hex','.mif','.png','.svg']:
   files.add(f.relative_to(root))
for f in (root/'scripts').glob('*'):
 if f.is_file() and f.name!='run_vga_v5_legacy_top.do' and ('vga_v5' in f.name or 'scene_motion' in f.name or
   f.name in ['run_vga_control.do','run_vga_board_control.do','verify_vga_board_control.ps1',
              'run_vga_scene_smoke.do','run_vga_scene_vendor.do','build_vga.ps1','verify_vga.ps1']): files.add(f.relative_to(root))
for f in (root/'tb').glob('*'):
 if f.name in ['vga_control_tb.sv','vga_board_control_tb.sv','vga_v5_cdc_tb.sv',
 'vga_v5_integration_tb.sv','vga_v5_demo_tb.sv','traffic_scene_motion_tb.sv',
 'traffic_scene_tb.sv','vga_video_tb.sv']: files.add(f.relative_to(root))
for name in required: files.add(Path(name))
for name in ['vga_v5_integration_before_geometry.log','vga_v5_legacy_top.log','scene_motion_quick.log','scene_motion_ui.log','vga_v5_scene_smoke.log',
             'vga_v5_scene_vendor.log','vga_v5_timing_paths.log']:
 if (root/'logs'/name).is_file(): files.add(Path('logs')/name)
for f in (root/evidence).rglob('*'):
 if f.is_file() and 'before' not in f.relative_to(root/evidence).parts and f.suffix in ['.txt','.csv','.json','.png','.gif','.summary']:
  files.add(f.relative_to(root))
files.add(evidence/'before/rtl/smart_traffic_core.v')
for name in ['traffic_smart_vga.fit.summary','traffic_smart_vga.sta.summary',
             'traffic_smart_vga.sta.rpt','traffic_smart_vga.fit.rpt','traffic_smart_vga.map.rpt',
             'traffic_smart_vga.pin']:
 files.add(Path('output_files')/name)
for rel in sorted(files):
 src=root/rel
 if not src.is_file(): raise FileNotFoundError(src)
 dst=folder/rel;dst.parent.mkdir(parents=True,exist_ok=True);shutil.copyfile(src,dst)
sof_src=root/'output_files/traffic_smart_vga.sof'
sof_dst=folder/'output_files/traffic_smart_vga_v5.sof'
shutil.copyfile(sof_src,sof_dst)
# Quartus project output keeps its normal revision name on any future rebuild.
shutil.copyfile(sof_src,folder/'output_files/traffic_smart_vga.sof')
manifest={'version':'VGA V5','board':'DE1-SoC 5CSEMA5F31C6','created_local':stamp,
 'variant':'pure logic, ENABLE_AI=0, VGA_MODE=1','board_validation':'deferred by user',
 'minimum_all_summary_slack_ns':min(slacks),'setup_slack_ns':min(by_kind['setup']),'hold_slack_ns':min(by_kind['hold']),'pulse_slack_ns':min(by_kind['pulse']),'sof_bytes':sof_dst.stat().st_size,
 'files':sorted(str(f).replace('\\','/') for f in files)}
(folder/'DELIVERY.json').write_text(json.dumps(manifest,ensure_ascii=False,indent=2),encoding='utf-8')
archive=folder.with_suffix('.zip')
with zipfile.ZipFile(archive,'w',compression=zipfile.ZIP_DEFLATED,compresslevel=6) as z:
 for file in sorted(folder.rglob('*')):
  if file.is_file(): z.write(file,folder.name+'/'+str(file.relative_to(folder)))
# Validate the actual bytes in every archive entry against the delivery folder.
with zipfile.ZipFile(archive) as z:
 for file in folder.rglob('*'):
  if file.is_file() and z.read(folder.name+'/'+str(file.relative_to(folder)).replace('\\','/'))!=file.read_bytes():
   raise RuntimeError('Archive content mismatch: '+str(file))
print(json.dumps({'folder':str(folder),'archive':str(archive),'sof':str(sof_dst),
                  'archive_bytes':archive.stat().st_size,'files_verified':sum(1 for f in folder.rglob('*') if f.is_file())},ensure_ascii=False))
