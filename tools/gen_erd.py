# -*- coding: utf-8 -*-
"""
model.py 메타데이터로부터 Graphviz(dot) 기반 ERD 를 생성합니다.

  erd/00_conceptual_overview.*      주제영역(도메인) 개요 — 도메인 간 관계
  erd/10_logical_erd_full.*         논리 ERD (전체, 한글 엔터티/속성, 까마귀발 표기)
  erd/20_physical_erd_full.*        물리 ERD (전체, 테이블/컬럼/타입/PK/FK/파티션)
  erd/logical/<schema>.*            도메인별 논리 ERD (참조 엔터티 포함)
  erd/physical/<schema>.*           도메인별 물리 ERD (참조 테이블 포함)

포맷: svg, png, pdf   (요구: graphviz `dot`, Noto Sans CJK 폰트)
"""
import html
import os
import subprocess
import sys
from collections import defaultdict

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import model  # noqa: E402

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), '..'))
OUT = os.path.join(ROOT, 'erd')
FONT = 'Noto Sans CJK KR'
FORMATS = ('svg', 'png', 'pdf')

# 도메인(스키마) 색상: (헤더 배경, 본문 배경)
PALETTE = {
    'common':       ('#607D8B', '#ECEFF1'),
    'customer':     ('#1E88E5', '#E3F2FD'),
    'product':      ('#8E24AA', '#F3E5F5'),
    'sales':        ('#00897B', '#E0F2F1'),
    'underwriting': ('#F4511E', '#FBE9E7'),
    'policy':       ('#3949AB', '#E8EAF6'),
    'billing':      ('#43A047', '#E8F5E9'),
    'claim':        ('#E53935', '#FFEBEE'),
    'commission':   ('#FB8C00', '#FFF3E0'),
    'reinsurance':  ('#6D4C41', '#EFEBE9'),
    'accounting':   ('#546E7A', '#ECEFF1'),
    'service':      ('#00ACC1', '#E0F7FA'),
    'audit':        ('#757575', '#F5F5F5'),
}
SCHEMA_K = {s: k for s, k, _ in model.SCHEMAS}
TM = model.table_map()
RELS = model.relations()


def esc(s):
    return html.escape(str(s), quote=True)


def node_id(full):
    return full.replace('.', '__')


# ---------------------------------------------------------------------------
# 노드 라벨
# ---------------------------------------------------------------------------
def logical_label(t, dim=False):
    hdr, body = PALETTE[t.schema]
    fk_cols = {c.name for c in t.cols if c.fk or c.ref}
    pk = set(t.pk_cols)
    rows = []
    for c in t.cols:
        if dim and c.name not in pk and c.name not in fk_cols:
            continue  # 참조용(외부) 엔터티는 식별자/관계 속성만 표시
        marks = []
        if c.name in pk:
            marks.append('PK')
        if c.name in fk_cols:
            marks.append('FK')
        mark = ','.join(marks) or '&nbsp;'
        name = esc(c.kname)
        if c.name in pk:
            name = f'<B>{name}</B>'
        style = '' if (c.nn or c.pk) else ' COLOR="#777777"'
        rows.append(f'<TR><TD ALIGN="LEFT" WIDTH="22" PORT="{c.name}_w"><FONT POINT-SIZE="7" COLOR="#555555">{mark}</FONT></TD>'
                    f'<TD ALIGN="LEFT" PORT="{c.name}_e"><FONT{style}>{name}</FONT></TD></TR>')
    if dim and len(rows) < len(t.cols):
        rows.append('<TR><TD></TD><TD ALIGN="LEFT"><FONT POINT-SIZE="7" COLOR="#999999">… (외부 참조 엔터티)</FONT></TD></TR>')
    part = ''
    if t.part:
        part = f'<TR><TD COLSPAN="2" BGCOLOR="{hdr}"><FONT POINT-SIZE="7" COLOR="white">이력 · 월별 파티션</FONT></TD></TR>'
    return (f'<<TABLE BORDER="0" CELLBORDER="1" CELLSPACING="0" CELLPADDING="3" BGCOLOR="{body}">'
            f'<TR><TD COLSPAN="2" BGCOLOR="{hdr}"><FONT COLOR="white"><B>{esc(t.kname)}</B></FONT>'
            f'<BR/><FONT POINT-SIZE="7" COLOR="#EEEEEE">{esc(SCHEMA_K[t.schema])}</FONT></TD></TR>{part}' + ''.join(rows) + '</TABLE>>')


def physical_label(t, dim=False):
    hdr, body = PALETTE[t.schema]
    fk_cols = {c.name: (c.fk or c.ref) for c in t.cols if c.fk or c.ref}
    pk = set(t.pk_cols)
    rows = []
    for c in t.cols:
        if dim and c.name not in pk and c.name not in fk_cols:
            continue
        marks = []
        if c.name in pk:
            marks.append('PK')
        if c.name in fk_cols:
            marks.append('FK' if c.fk else 'fk')  # fk = 논리 참조(제약 없음)
        mark = ','.join(marks) or '&nbsp;'
        name = esc(c.name)
        if c.name in pk:
            name = f'<B>{name}</B>'
        nn = '' if (c.nn or c.pk) else ' COLOR="#777777"'
        typ = esc(c.type) + (' ID' if c.identity else '') + (' SEQ' if c.seq else '') + (' GEN' if c.generated else '')
        rows.append(f'<TR><TD ALIGN="LEFT" WIDTH="22" PORT="{c.name}_w"><FONT POINT-SIZE="7" COLOR="#555555">{mark}</FONT></TD>'
                    f'<TD ALIGN="LEFT"><FONT{nn}>{name}</FONT></TD>'
                    f'<TD ALIGN="LEFT" PORT="{c.name}_e"><FONT POINT-SIZE="7" COLOR="#444444">{typ}</FONT></TD></TR>')
    if dim and len(rows) < len(t.cols):
        rows.append('<TR><TD></TD><TD COLSPAN="2" ALIGN="LEFT"><FONT POINT-SIZE="7" COLOR="#999999">… (외부 참조 테이블)</FONT></TD></TR>')
    part = ''
    if t.part:
        p = t.part
        txt = f'PARTITION BY {p.method} ({p.key}) 월별' + (f' → HASH ({p.sub[1]}) x{p.sub[2]}' if p.sub else '')
        part = f'<TR><TD COLSPAN="3" BGCOLOR="{hdr}"><FONT POINT-SIZE="7" COLOR="white">{esc(txt)}</FONT></TD></TR>'
    return (f'<<TABLE BORDER="0" CELLBORDER="1" CELLSPACING="0" CELLPADDING="3" BGCOLOR="{body}">'
            f'<TR><TD COLSPAN="3" BGCOLOR="{hdr}"><FONT COLOR="white"><B>{esc(t.full)}</B></FONT>'
            f'<BR/><FONT POINT-SIZE="7" COLOR="#EEEEEE">{esc(t.kname)}</FONT></TD></TR>{part}' + ''.join(rows) + '</TABLE>>')


# ---------------------------------------------------------------------------
# 그래프 조립
# ---------------------------------------------------------------------------
def edge(child, ccol, parent, pcol, hard, physical):
    ct = TM[child]
    col = [c for c in ct.cols if c.name == ccol][0]
    optional = not (col.nn or col.pk)
    head = 'crow' + ('odot' if optional else 'tee')   # 자식(다) 쪽
    tail = 'teetee'                                     # 부모(1) 쪽
    style = 'solid' if hard else 'dashed'
    color = '#333333' if hard else '#888888'
    tip = f'{child}.{ccol} → {parent}.{pcol}' + ('' if hard else ' (논리 참조)')
    attrs = f'dir=both arrowtail={tail} arrowhead={head} style={style} color="{color}" tooltip="{esc(tip)}"'
    return f'  {node_id(parent)}:{pcol}_e:e -> {node_id(child)}:{ccol}_w:w [{attrs}];'


def build_graph(tables, title, physical, rankdir='LR', cluster=True, dim_tables=(), ranksep='1.2', nodesep='0.35'):
    tset = {t.full for t in tables} | {t.full for t in dim_tables}
    lines = [
        'digraph ERD {',
        f'  graph [rankdir={rankdir}, fontname="{FONT}", fontsize=18, labelloc=t, label=<<B>{esc(title)}</B>>, '
        f'         splines=spline, ranksep={ranksep}, nodesep={nodesep}, concentrate=false, pad=0.5, bgcolor="white", tooltip=" "];',
        f'  node  [shape=plain, fontname="{FONT}", fontsize=9];',
        f'  edge  [fontname="{FONT}", fontsize=8, penwidth=1.1, arrowsize=0.9];',
    ]
    by_schema = defaultdict(list)
    for t in tables:
        by_schema[t.schema].append(t)
    for s, k, d in model.SCHEMAS:
        if s not in by_schema:
            continue
        hdr, body = PALETTE[s]
        if cluster:
            lines.append(f'  subgraph cluster_{s} {{ label=<<B>{esc(k)}</B> <FONT POINT-SIZE="10">({s})</FONT>>; '
                         f'style="rounded,filled"; fillcolor="{body}55"; color="{hdr}"; fontname="{FONT}"; fontsize=13; margin=14;')
        for t in by_schema[s]:
            lab = physical_label(t) if physical else logical_label(t)
            lines.append(f'    {node_id(t.full)} [label={lab} tooltip="{esc(t.kname + " - " + t.desc)}"];')
        if cluster:
            lines.append('  }')
    for t in dim_tables:
        lab = physical_label(t, dim=True) if physical else logical_label(t, dim=True)
        lines.append(f'  {node_id(t.full)} [label={lab} style=dashed tooltip="{esc(t.kname)} (외부 참조)"];')
    for child, ccol, parent, pcol, hard in RELS:
        if child in tset and parent in tset:
            lines.append(edge(child, ccol, parent, pcol, hard, physical))
    lines.append('}')
    return '\n'.join(lines)


def build_overview():
    """도메인 개요: 도메인 노드(엔터티 목록) + 도메인 간 관계 수"""
    lines = [
        'digraph OVERVIEW {',
        f'  graph [rankdir=LR, fontname="{FONT}", fontsize=18, labelloc=t, label=<<B>lifeins 생명보험 데모 DB — 주제영역(도메인) 개요</B>>, '
        f'         splines=true, ranksep=1.6, nodesep=0.5, pad=0.5, bgcolor="white"];',
        f'  node  [shape=plain, fontname="{FONT}", fontsize=10];',
        f'  edge  [fontname="{FONT}", fontsize=9, color="#555555", penwidth=1.2, arrowsize=0.8];',
    ]
    for s, k, d in model.SCHEMAS:
        hdr, body = PALETTE[s]
        ents = [t for t in model.TABLES if t.schema == s]
        rows = ''.join(f'<TR><TD ALIGN="LEFT">{esc(t.kname)}' + (' <FONT POINT-SIZE="7" COLOR="#888888">(파티션)</FONT>' if t.part else '') + '</TD></TR>' for t in ents)
        lab = (f'<<TABLE BORDER="0" CELLBORDER="1" CELLSPACING="0" CELLPADDING="4" BGCOLOR="{body}">'
               f'<TR><TD BGCOLOR="{hdr}"><FONT COLOR="white"><B>{esc(k)}</B> <FONT POINT-SIZE="8">({s})</FONT></FONT></TD></TR>{rows}</TABLE>>')
        lines.append(f'  {s} [label={lab} tooltip="{esc(d)}"];')
    agg = defaultdict(int)
    for child, ccol, parent, pcol, hard in RELS:
        cs, ps = child.split('.')[0], parent.split('.')[0]
        if cs != ps:
            agg[(ps, cs)] += 1
    for (ps, cs), n in sorted(agg.items()):
        lines.append(f'  {ps} -> {cs} [label="{n}" dir=both arrowtail=teetee arrowhead=crow];')
    # 랭크 힌트: 기준정보(왼쪽) → 계약 프로세스 → 회계/감사(오른쪽)
    lines.append('  {rank=same; common; product; sales;}')
    lines.append('  {rank=same; customer; underwriting;}')
    lines.append('  {rank=same; billing; claim; commission; reinsurance;}')
    lines.append('  {rank=same; accounting; service; audit;}')
    lines.append('}')
    return '\n'.join(lines)


def render(dot_src, path_base, formats=FORMATS, max_png_px=16000):
    os.makedirs(os.path.dirname(path_base), exist_ok=True)
    with open(path_base + '.dot', 'w', encoding='utf-8') as f:
        f.write(dot_src)
    for fmt in formats:
        args = ['dot', f'-T{fmt}', '-o', f'{path_base}.{fmt}', path_base + '.dot']
        if fmt == 'png':
            args = ['dot', '-Tpng', '-Gdpi=110', '-o', f'{path_base}.png', path_base + '.dot']
        r = subprocess.run(args, capture_output=True, text=True)
        if r.returncode != 0:
            print(f'!! {fmt} 실패 {path_base}: {r.stderr[:300]}')
        elif fmt == 'png' and 'too large' in r.stderr:
            print(f'   png 크기 초과, dpi 축소 재시도: {path_base}')
            subprocess.run(['dot', '-Tpng', '-Gdpi=60', '-o', f'{path_base}.png', path_base + '.dot'], capture_output=True, text=True)
    print(f'rendered {os.path.relpath(path_base, ROOT)}.{{{",".join(formats)}}}')


def related_dim_tables(tables):
    tset = {t.full for t in tables}
    dims = set()
    for child, ccol, parent, pcol, hard in RELS:
        if child in tset and parent not in tset:
            dims.add(parent)
        if parent in tset and child not in tset:
            dims.add(child)
    return [TM[x] for x in sorted(dims)]


def main():
    os.makedirs(OUT, exist_ok=True)
    render(build_overview(), os.path.join(OUT, '00_conceptual_overview'))
    render(build_graph(model.TABLES, 'lifeins 생명보험 데모 DB — 논리 ERD (Logical Data Model)', physical=False, rankdir='TB', ranksep='1.4', nodesep='0.5'),
           os.path.join(OUT, '10_logical_erd_full'))
    render(build_graph(model.TABLES, 'lifeins 생명보험 데모 DB — 물리 ERD (Physical Data Model, PostgreSQL 17)', physical=True, rankdir='TB', ranksep='1.6', nodesep='0.5'),
           os.path.join(OUT, '20_physical_erd_full'))
    for i, (s, k, d) in enumerate(model.SCHEMAS, 1):
        tables = [t for t in model.TABLES if t.schema == s]
        dims = related_dim_tables(tables)
        render(build_graph(tables, f'논리 ERD — {k} ({s})', physical=False, rankdir='LR', dim_tables=dims, ranksep='1.0'),
               os.path.join(OUT, 'logical', f'{i:02d}_{s}'))
        render(build_graph(tables, f'물리 ERD — {k} ({s})', physical=True, rankdir='LR', dim_tables=dims, ranksep='1.2'),
               os.path.join(OUT, 'physical', f'{i:02d}_{s}'))
    # 안내 문서
    with open(os.path.join(OUT, 'README.md'), 'w', encoding='utf-8') as f:
        f.write('# ERD 산출물\n\n'
                '| 파일 | 내용 |\n|---|---|\n'
                '| `00_conceptual_overview.*` | 주제영역(13개 도메인) 개요 — 도메인 간 참조 관계 수 |\n'
                '| `10_logical_erd_full.*` | 논리 ERD 전체 (한글 엔터티/속성, 까마귀발 표기, 도메인별 클러스터) |\n'
                '| `20_physical_erd_full.*` | 물리 ERD 전체 (테이블/컬럼/데이터타입/PK/FK/파티션) |\n'
                '| `logical/NN_<schema>.*` | 도메인별 논리 ERD (점선 박스 = 외부 도메인 참조 엔터티) |\n'
                '| `physical/NN_<schema>.*` | 도메인별 물리 ERD |\n\n'
                '- 형식: `.svg`(확대/툴팁 지원, 권장), `.png`, `.pdf`, `.dot`(Graphviz 소스)\n'
                '- 표기: **PK** 기본키, **FK** 외래키 제약, **fk** 논리 참조(대량 이력 파티션 테이블은 성능을 위해 FK 제약 미생성), '
                '회색 속성 = NULL 허용, `ID` = IDENTITY, `SEQ` = 시퀀스 기본값, `GEN` = 생성 컬럼\n'
                '- 관계선: 부모(1) 쪽 `||`, 자식(다) 쪽 까마귀발(`|<` 필수, `o<` 선택), 점선 = 논리 참조\n'
                '- 재생성: `python3 tools/gen_erd.py` (graphviz, Noto Sans CJK 폰트 필요)\n')


if __name__ == '__main__':
    main()
