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


def build(dirs, key):
    folder = next((d for d in dirs if (d / (key + '.md')).exists() or (d / (key + '.progress.json')).exists()), None)
    if folder is None:
        return dict(found=False)
    doc = folder / (key + '.md')
    text = doc.read_text() if doc.exists() else ''
    progress = folder / (key + '.progress.json')
    state = json.loads(progress.read_text()) if progress.exists() else {}
    heading = text.split('\n', 1)[0]
    title = re.sub(r'^#\s+(\S+\s+[—-]\s+)?', '', heading).strip() if heading.startswith('# ') else key
    goal = goal_of(section(text, 'The shape'))
    steps = steps_of(section(text, 'The flow'))
    flow = state.get('flow') or []
    planned_files = [p for p in state.get('planned') or [] if p.get('file')]
    status_of = {p['file']: p.get('status') or 'pending' for p in planned_files}

    def resolve(note):
        if note in status_of:
            return note
        hits = [f for f in status_of if f.endswith('/' + note) or os.path.basename(f) == note]
        return hits[0] if len(hits) == 1 else note

    owned = set()
    planned_steps = [s for s in steps if s['planned']]
    if not planned_steps and flow:
        planned_steps = [dict(title=f.get('step', '').rstrip('.'), planned=True, notes=[], detail=[]) for f in flow]
        steps = planned_steps
    for index, step in enumerate(planned_steps):
        entry = flow[index] if index < len(flow) else {}
        step['status'] = entry.get('status') or 'pending'
        names = entry.get('files') or step['notes']
        step['files'] = []
        for name in names:
            path = resolve(name)
            owned.add(path)
            step['files'].append(dict(path=path, status=status_of.get(path, 'pending' if path in status_of or '/' in path or '.' in path else 'label')))
    for step in steps:
        step.pop('notes', None)
        step.setdefault('status', 'context')
        step.setdefault('files', [])
    loose = [dict(path=f, status=s) for f, s in status_of.items() if f not in owned]
    outside = [dict(path=u['file'], status='done', why=u.get('why', '')) for u in state.get('unplanned') or [] if u.get('file')]
    return dict(found=True, title=title, goal=goal, phase=state.get('phase') or '', steps=steps,
                loose=loose, outside=outside, updated=state.get('updated_at') or '')


def main():
    request = json.loads(sys.argv[1])
    cwd, key = request['cwd'], request.get('plan') or ''
    if request.get('remote'):
        user = os.getenv('COCKPIT_VM_USER') or os.getenv('HEIDR_VM_USER') or 'david_karlsson_lovable_dev'
        vm = os.getenv('COCKPIT_VM') or os.getenv('HEIDR_VM') or 'dev-heidr-2a39'
        host = os.getenv('COCKPIT_VM_HOST') or os.getenv('HEIDR_VM_HOST') or vm + '.workstation.lovable.net'
        local = dict(request, remote=False)
        command = 'python3 - ' + shlex.quote(json.dumps(local))
        print(subprocess.run(['ssh', '-o', 'BatchMode=yes', '-o', 'ConnectTimeout=8', user + '@' + host, command],
                             input=pathlib.Path(__file__).read_text(), text=True, capture_output=True, timeout=30, check=True).stdout)
        return
    vault = pathlib.Path.home() / 'personal/notes/storage/plans'
    dirs = ([vault] if (pathlib.Path.home() / 'personal/notes/.git').is_dir() else []) + [pathlib.Path(cwd) / '.plans']
    doc = build(dirs, key) if key else dict(found=False)
    doc['changes'] = changes_of(cwd) if os.path.isdir(cwd) else {}
    print(json.dumps(doc))


if __name__ == '__main__':
    main()
