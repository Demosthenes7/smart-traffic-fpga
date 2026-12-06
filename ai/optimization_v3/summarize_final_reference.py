"""Postprocess frozen final EVENT-model metrics, explicitly not RTL evidence."""
from __future__ import annotations
import json,sys
from pathlib import Path
ROOT=Path(__file__).resolve().parent
sys.path.insert(0,str(ROOT/'public_data'))
import analyze_v3
import analyze_external


def main():
    directory=ROOT/'results/final_reference'
    source='Independently checked event-model reference with existing C++ MPC; this performance table is NOT an actual final RTL run.'
    synt_manifest=json.loads((ROOT/'data/final_holdout_manifest.json').read_text(encoding='utf-8-sig'))
    synt=analyze_v3.summarize(analyze_v3.read_metrics(directory/'synthetic_metrics.csv'),synt_manifest)
    synt.update(source=source,evidence_kind='event_model_reference',actual_rtl_crosscheck='precheck_verification.json',
                full_final_rtl_run_claimed=False)
    (directory/'synthetic_summary.json').write_text(json.dumps(synt,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    text=analyze_v3.markdown(synt).replace('# 第三轮多跨度AI闭环五臂评价','# 第三轮冻结版本独立事件模型五臂参考结果',1)
    text=text.replace('合成方向级排队模型与RTL运行','合成方向级排队的独立事件模型运行（本表不等于最终RTL实跑）')
    text=text.replace('\n\n','\n\n本表性能来自冻结版本独立事件模型。实际RTL预检12000行交叉核对另有记录，不能把全量参考结果标为全量RTL结果。\n\n',1)
    (directory/'synthetic_summary.md').write_text(text,encoding='utf-8')
    public_manifest=json.loads((ROOT/'public_data/external_test_manifest.json').read_text(encoding='utf-8-sig'))
    public=analyze_external.summarize_external(analyze_v3.read_metrics(directory/'public_metrics.csv'),public_manifest)
    public.update(source=source,evidence_kind='event_model_reference',actual_rtl_crosscheck='precheck_verification.json',
                  full_final_rtl_run_claimed=False)
    (directory/'public_summary.json').write_text(json.dumps(public,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    text=analyze_external.markdown(public).replace('# 公开城市与日期留出数据的五臂闭环结果','# 公开城市与日期留出数据的独立事件模型五臂参考结果',1)
    text=text.replace('\n\n','\n\n本表性能来自冻结版本独立事件模型，不是全量RTL或实板测量。来源角色和原始数据守恒由独立数据清单检查。\n\n',1)
    (directory/'public_summary.md').write_text(text,encoding='utf-8')
    summary={'source':source,
       'synthetic_main':{k:{f:v[f] for f in ('total_area_improvement_percent','macro_case_improvement_percent','wins','ties','losses')}
                         for k,v in synt['main']['comparisons'].items()},
       'synthetic_all':{k:v['total_area_improvement_percent'] for k,v in synt['all_cases_diagnostic']['comparisons'].items()},
       'public_all':{k:{f:v[f] for f in ('total_area_improvement_percent','wins','ties','losses')}
                         for k,v in public['all_external']['comparisons'].items()},
       'public_groups':{group:{k:v['total_area_improvement_percent'] for k,v in scope['comparisons'].items()}
                         for group,scope in public['source_groups'].items()},
       'synthetic_main_areas':{side:v['queue_area'] for side,v in synt['main']['arms'].items()},
       'public_areas':{side:v['queue_area'] for side,v in public['all_external']['arms'].items()},
       'public_bootstrap_performed':False,'model_or_policy_changed':False}
    (directory/'analysis_metadata.json').write_text(json.dumps(summary,ensure_ascii=False,indent=2)+'\n',encoding='utf-8')
    print(json.dumps(summary,ensure_ascii=False,indent=2))


if __name__=='__main__':main()
