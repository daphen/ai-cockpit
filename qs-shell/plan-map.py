import json
import os
import pathlib
import re
import shlex
import subprocess
import sys


def section(text, name):
    match = re.search(r'^## ' + name + r'[^\n]*\n(.*?)(?=^## |\Z)', text, re.S | re.M)
    return match.group(1) if match else ''


def steps_of(flow):
    items, current = [], None
    for line in flow.split('\n'):
        start = re.match(r'^\d+\.\s+(.*)', line)
        if start:
            current = [start.group(1)]
            items.append(current)
        elif current is not None and (line.startswith(' ') or not line.strip()):
            current.append(line.strip())
        else:
            current = None
    steps = []
    for lines in items:
        body = ' '.join(l for l in lines if l)
        bold = re.match(r'\*\*(◆\s*)?(.+?)\*\*', lines[0])
        planned = bool(bold and bold.group(1)) or lines[0].lstrip('*').startswith('◆')
        lead = ' '.join(l for l in lines if l and not l.startswith(('- ', '_('))) if not bold else ''
        title = bold.group(2) if bold else re.split(r'(?<=[.!?])\s', lead)[0]
        title = re.sub(r'\s*→\s*done\.?$', '', title.lstrip('◆ ').strip())
        files = re.search(r'files:\s*([^)]*)\)', body)
        bullets, bullet = [], None
        for l in lines[1:]:
            if l.startswith('- '):
                bullet = [l[2:]]
                bullets.append(bullet)
            elif l and bullet is not None and not l.startswith('_('):
                bullet.append(l)
        detail = [re.sub(r'\s*_\(.*$', '', ' '.join(b)).strip() for b in bullets]
        steps.append(dict(title=title.replace('`', '').rstrip('.'), planned=planned,
                          notes=[f.strip(' `') for f in files.group(1).split(',')] if files else [],
                          detail=[d for d in detail if d]))
    return steps


def git(cwd, *args):
    done = subprocess.run(['git', '-C', cwd, *args], capture_output=True, text=True, timeout=15)
    return done.stdout if done.returncode == 0 else ''


def changes_of(cwd):
    bases = [b for b in (git(cwd, 'merge-base', 'HEAD', ref).strip() for ref in ('origin/main', 'origin/master', 'main', 'master')) if b]
    base = min(bases, key=lambda b: int(git(cwd, 'rev-list', '--count', b + '..HEAD') or 0), default='')
    if not base:
        return {}
    changes = {}
    for line in git(cwd, 'diff', '--name-status', '--no-renames', base).splitlines():
        kind, _, path = line.partition('\t')
        changes[path] = dict(kind=kind[:1], add=0, remove=0)
    for line in git(cwd, 'diff', '--numstat', '--no-renames', base).splitlines():
        add, remove, path = line.split('\t', 2)
        if path in changes and add != '-':
            changes[path].update(add=int(add), remove=int(remove))
    for path in git(cwd, 'ls-files', '--others', '--exclude-standard').splitlines():
        try:
            lines = (pathlib.Path(cwd) / path).read_bytes().count(b'\n')
        except OSError:
            continue
        changes[path] = dict(kind='A', add=lines, remove=0)
    return changes


def goal_of(shape):
    text = ' '.join(shape.split())
    instead = re.search(r'\bInstead,?\s+(.*)', text)
    if not instead:
        return text
    rest = instead.group(1)
    return rest[:1].upper() + rest[1:]


class Stale(Exception):
    pass


def records(value, key):
    out = []
    for item in value if isinstance(value, list) else []:
        if isinstance(item, str):
            item = {key: item}
        if isinstance(item, dict) and isinstance(item.get(key), str) and item[key].strip():
            out.append(item)
    return out


def lines(value):
    return [v.strip() for v in (value if isinstance(value, list) else [value] if isinstance(value, str) else []) if isinstance(v, str) and v.strip()]


def same_step(a, b):
    x, y = (re.sub(r'[^a-z0-9]+', ' ', t.lower()).strip() for t in (a, b))
    return bool(x and y) and ((x + ' ').startswith(y + ' ') or (y + ' ').startswith(x + ' '))


def pair(planned, flow):
    matches, used = {}, set()
    for index, entry in enumerate(flow):
        hit = next((i for i, s in enumerate(planned) if i not in used and same_step(s['title'], entry['step'])), None)
        if hit is not None:
            matches[index] = hit
            used.add(hit)
    rest = [i for i in range(len(planned)) if i not in used]
    matches.update(zip([i for i in range(len(flow)) if i not in matches], rest))
    return matches


def build(dirs, key):
    folder = next((d for d in dirs if (d / (key + '.md')).exists() or (d / (key + '.progress.json')).exists()), None)
    if folder is None:
        return dict(found=False)
    doc = folder / (key + '.md')
    text = doc.read_text() if doc.exists() else ''
    progress = folder / (key + '.progress.json')
    try:
        state = json.loads(progress.read_text()) if progress.exists() else {}
    except (OSError, ValueError):
        raise Stale(progress.name + ' is unreadable (mid-save?)')
    if not isinstance(state, dict):
        raise Stale(progress.name + ' is not an object')
    flow = records(state.get('flow'), 'step')
    status_of = {p['file']: str(p.get('status') or 'pending') for p in records(state.get('planned'), 'file')}
    explicit = isinstance(state.get('goal'), str) or any('detail' in f or 'builds_on' in f for f in flow)
    heading = text.split('\n', 1)[0]
    title = re.sub(r'^#\s+(\S+\s+[—-]\s+)?', '', heading).strip() if heading.startswith('# ') else key
    if explicit:
        title = str(state.get('title') or title)
        goal = str(state.get('goal') or '')
        steps = []
        for entry in flow:
            steps += [dict(title=t, planned=False, notes=[], detail=[]) for t in lines(entry.get('builds_on'))]
            steps.append(dict(title=entry['step'], planned=True, notes=[], detail=lines(entry.get('detail'))))
        steps += [dict(title=t, planned=False, notes=[], detail=[]) for t in lines(flow[-1].get('then') if flow else [])]
    else:
        goal = goal_of(section(text, 'The shape'))
        steps = steps_of(section(text, 'The flow'))

    def resolve(note):
        if note in status_of:
            return note
        hits = [f for f in status_of if f.endswith('/' + note) or os.path.basename(f) == note]
        return hits[0] if len(hits) == 1 else note

    planned = [s for s in steps if s['planned']]
    if not planned and flow:
        steps = []
    matches = pair(planned, flow)
    before, waiting = {}, []
    for step in steps:
        if step['planned']:
            before[id(step)] = waiting
            waiting = []
        else:
            waiting.append(step)
    ordered = []
    for index, entry in enumerate(flow):
        step = planned[matches[index]] if index in matches else dict(title=entry['step'].rstrip('.'), planned=True, notes=[], detail=[])
        step['entry'] = entry
        ordered += before.get(id(step), []) + [step]
    for step in planned:
        if 'entry' not in step:
            ordered += before[id(step)] + [step]
    steps = ordered + waiting
    owned = set()
    for step in steps:
        entry = step.pop('entry', None)
        names = step.pop('notes', [])
        if not step['planned']:
            step.update(status='context', files=[])
            continue
        step['status'] = {'complete': 'done', 'completed': 'done'}.get(str(entry.get('status')), str(entry.get('status') or 'pending')) if entry else 'pending'
        files = entry.get('files') if entry and isinstance(entry.get('files'), list) else names
        step['files'] = []
        for name in (n for n in files if isinstance(n, str) and n.strip()):
            path = resolve(name)
            owned.add(path)
            step['files'].append(dict(path=path, status=status_of.get(path, 'pending' if path in status_of or '/' in path or '.' in path else 'label')))
    loose = [dict(path=f, status=s) for f, s in status_of.items() if f not in owned]
    outside = [dict(path=u['file'], status='done', why=str(u.get('why') or '')) for u in records(state.get('unplanned'), 'file')]
    return dict(found=True, title=title, goal=goal, phase=str(state.get('phase') or ''), steps=steps,
                loose=loose, outside=outside, updated=str(state.get('updated_at') or ''),
                touched=max(f.stat().st_mtime for f in (doc, progress) if f.exists()))


def main():
    request = json.loads(sys.argv[1])
    cwd, key = request['cwd'], request.get('plan') or ''
    if request.get('remote'):
        user = os.getenv('COCKPIT_VM_USER') or os.getenv('HEIDR_VM_USER') or 'david_karlsson_lovable_dev'
        vm = os.getenv('COCKPIT_VM') or os.getenv('HEIDR_VM') or 'dev-heidr-2a39'
        host = os.getenv('COCKPIT_VM_HOST') or os.getenv('HEIDR_VM_HOST') or vm + '.workstation.lovable.net'
        local = dict(request, remote=False)
        command = 'python3 - ' + shlex.quote(json.dumps(local))
        try:
            done = subprocess.run(['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', user + '@' + host, command],
                                  input=pathlib.Path(__file__).read_text(), text=True, capture_output=True, timeout=30)
            json.loads(done.stdout)
            print(done.stdout)
        except (subprocess.SubprocessError, ValueError):
            print(json.dumps(dict(stale=True, error="couldn't reach the VM")))
        return
    vault = pathlib.Path.home() / 'personal/notes/storage/plans'
    dirs = ([vault] if (pathlib.Path.home() / 'personal/notes/.git').is_dir() else []) + [pathlib.Path(cwd) / '.plans']
    try:
        doc = build(dirs, key) if key else dict(found=False)
        doc['changes'] = changes_of(cwd) if os.path.isdir(cwd) else {}
    except Stale as reason:
        doc = dict(stale=True, error=str(reason))
    except Exception as reason:
        doc = dict(stale=True, error='map script failed: ' + type(reason).__name__)
    print(json.dumps(doc))


if __name__ == '__main__':
    main()
