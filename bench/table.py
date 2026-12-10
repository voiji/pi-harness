"""Print one row per run: grade, time, turns, tokens by model, tool calls. Usage: python3 -I table.py <bench dir>"""
import collections, glob, json, os, sys

B = sys.argv[1]
home = os.path.expanduser('~')


def grade(r):
    g = {}
    for line in open(f'{r}/grade.txt'):
        if '=' in line and not line.startswith(' '):
            k, v = line.strip().split('=', 1)
            g[k] = v
    return g


def claude(r):
    d = json.load(open(f'{r}/out.json'))
    models = {m: (u['inputTokens'], u['cacheReadInputTokens'], u['cacheCreationInputTokens'], u['outputTokens'], u['costUSD'])
              for m, u in d['modelUsage'].items()}
    tools = collections.Counter()
    proj = glob.glob(f"{home}/.claude-work/projects/*{os.path.basename(r)}-repo")
    for f in glob.glob(proj[0] + '/**/*.jsonl', recursive=True) if proj else []:
        for l in open(f):
            e = json.loads(l)
            if e.get('type') == 'assistant':
                for x in e['message'].get('content') or []:
                    if x.get('type') == 'tool_use':
                        tools[x['name']] += 1
    return d.get('num_turns'), models, tools


def pi(r):
    models = collections.defaultdict(lambda: [0, 0, 0, 0, 0.0])
    tools = collections.Counter()
    turns = 0
    for f in glob.glob(f'{r}/sessions/**/*.jsonl', recursive=True):
        for l in open(f):
            m = json.loads(l).get('message') or {}
            if m.get('role') == 'assistant':
                turns += 1
                u = m.get('usage') or {}
                row = models[m.get('model', '?')]
                for i, k in enumerate(['input', 'cacheRead', 'cacheWrite', 'output']):
                    row[i] += u.get(k) or 0
                row[4] += ((u.get('cost') or {}).get('total') or 0)
                for x in m.get('content') or []:
                    if x.get('type') == 'toolCall':
                        tools[x['name']] += 1
            if m.get('role') == 'toolResult' and m.get('toolName') == 'advisor':
                row = models['advisor']
                for a in (m.get('details') or {}).get('attempts', []):
                    u = a['usage']
                    for i, k in enumerate(['input', 'cacheRead', 'cacheWrite', 'output']):
                        row[i] += u[k]
                    row[4] += u['cost']['total']
    return turns, dict(models), tools


for r in sorted(glob.glob(f'{B}/runs/*-*-*')):
    name = os.path.basename(r)
    if not os.path.exists(f'{r}/grade.txt'):
        print(name, 'no grade yet')
        continue
    g = grade(r)
    tool = name.split('-')[1]
    turns, models, tools = claude(r) if tool == 'claude' else pi(r)
    ok = 'PASS' if g.get('hidden') == '0' and g.get('verify', g.get('full')) == '0' and g.get('commits') == '1' and g.get('dirty') == '0' else 'FAIL'
    print(f"{name:16} {ok} hidden={g.get('hidden')} full={g.get('verify', g.get('full'))} commits={g.get('commits')} dirty={g.get('dirty')} "
          f"sec={open(r + '/seconds').read().strip()} turns={turns} | {g.get('diffstat', '').strip()}")
    for m, (i, cr, cw, o, c) in models.items():
        print(f"    {m:18} in={i:>8} cr={cr:>9} cw={cw:>8} out={o:>6} ${c:.2f}")
    print('    tools', dict(tools))
