#!/usr/bin/env bash
# plan-map.py turns a plan + progress file into map data; drive it as PlanMap does.
set -euo pipefail
script="$(cd "$(dirname "$0")/.." && pwd)/qs-shell/plan-map.py"
dir=$(mktemp -d); trap 'rm -rf "$dir"' EXIT
mkdir "$dir/.plans"
SCRIPT="$script" DIR="$dir" python3 - <<'PY'
import json, os, pathlib, subprocess
d = pathlib.Path(os.environ['DIR'])
failed = []
def run():
    out = subprocess.run(['python3', os.environ['SCRIPT'], json.dumps(dict(cwd=str(d), plan='K'))], capture_output=True, text=True)
    if out.returncode != 0:
        failed.append('script exited %d: %s' % (out.returncode, out.stderr.strip().splitlines()[-1:]))
        return {}
    return json.loads(out.stdout)
def cards(doc):
    return [(s['title'], s['status'], [f['path'] for f in s['files']]) for s in doc.get('steps', [])]
def expect(name, got, want):
    if got != want:
        failed.append('%s:\n  got  %r\n  want %r' % (name, got, want))
(d / '.plans/K.md').write_text('# K — T\n\n## The shape\nx\n\n## The flow\n\n1. The API exists already.\n'
    '2. **◆ Fetch data** (files: a.go)\n3. **◆ Store data** (files: b.go)\n4. **◆ Show data** (files: c.go)\n')
prog = d / '.plans/K.progress.json'
def progress(value):
    prog.write_text(value if isinstance(value, str) else json.dumps(value))

progress(dict(flow=[dict(step='Fetch data', status='done', files=['a.go']), dict(step='Store data', status='active'), dict(step='Show data')]))
expect('baseline', cards(run()), [('The API exists already', 'context', []), ('Fetch data', 'done', ['a.go']),
       ('Store data', 'active', ['b.go']), ('Show data', 'pending', ['c.go'])])

progress(dict(flow=[dict(step='Validate input', status='done', files=['v.go']), dict(step='Fetch data', status='done', files=['a.go']),
                    dict(step='Store data in the cache', status='active'), dict(step='Show data')]))
expect('an inserted step keeps statuses on their own cards', cards(run()), [('Validate input', 'done', ['v.go']),
       ('The API exists already', 'context', []), ('Fetch data', 'done', ['a.go']), ('Store data', 'active', ['b.go']),
       ('Show data', 'pending', ['c.go'])])

progress(dict(flow=[dict(step='Show data', status='done'), dict(step='Fetch data', status='active')]))
expect('reordered and dropped steps', cards(run()), [('Show data', 'done', ['c.go']), ('The API exists already', 'context', []),
       ('Fetch data', 'active', ['a.go']), ('Store data', 'pending', ['b.go'])])

progress(dict(flow=[dict(step='Fetch data', status='complete'), dict(step='Persist the records', status='active'), dict(step='Show data')]))
expect('paraphrased steps pair in order with what is left', cards(run())[1:], [('Fetch data', 'done', ['a.go']),
       ('Store data', 'active', ['b.go']), ('Show data', 'pending', ['c.go'])])

progress(dict(flow=[dict(step='one', status='done'), dict(step='two'), dict(step='three')]))
expect('unrelated wording falls back to order', [c[1] for c in cards(run())], ['context', 'done', 'pending', 'pending'])

progress('{"flow":[{"step":"Fe')
doc = run()
expect('half-written progress is stale, not a crash', (doc.get('stale'), 'unreadable' in doc.get('error', '')), (True, True))

progress(dict(flow=['Fetch data', 7, None, dict(step='Store data', status='done', files='b.go')], planned=['a.go', 3], unplanned=[1, 'x.go']))
doc = run()
expect('malformed entries are skipped', cards(doc)[1:3], [('Fetch data', 'pending', ['a.go']), ('Store data', 'done', ['b.go'])])
expect('bare-string files and extras', ([l['path'] for l in doc.get('loose', [])], [o['path'] for o in doc.get('outside', [])]), ([], ['x.go']))

progress(dict(title='Show saved drafts', goal='Drafts survive a reload.', flow=[
    dict(step='Save the draft', status='done', files=['s.go'], detail=['keeps what you typed'], builds_on=['You type in the editor']),
    dict(step='Load it back', status='active', files=['l.go'], then=['The editor shows it'])]))
doc = run()
expect('an explicit map ignores the plan prose', (doc.get('title'), doc.get('goal'), cards(doc)),
       ('Show saved drafts', 'Drafts survive a reload.', [('You type in the editor', 'context', []), ('Save the draft', 'done', ['s.go']),
        ('Load it back', 'active', ['l.go']), ('The editor shows it', 'context', [])]))
expect('explicit detail', [s['detail'] for s in doc['steps']], [[], ['keeps what you typed'], [], []])

progress('[1, 2]')
expect('non-object progress is stale', run().get('stale'), True)

if failed:
    print('FAIL:\n' + '\n'.join(failed))
    raise SystemExit(1)
print('PASS: plan-map data survives drift, reordering and broken progress files')
PY
