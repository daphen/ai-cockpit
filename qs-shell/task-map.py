#!/usr/bin/env python3
"""Draft a task map for a planless session: its last three tasks and the blocks that make up each.

stdin: {"sid": str, "turns": [{"ask": str, "said": str, "files": [str]}]}
Writes ~/.cache/cockpit/task-maps/<sid>.json; the map watches that file, so stdout is unused.
"""
import hashlib, json, os, re, subprocess, sys, time
from pathlib import Path

MODEL = 'google-vertex/gemini-3.8-flash'
PROMPT = """You are mapping an engineering chat session so a reader can see what was built without reading code.
Below are the session's recent turns, oldest first: what the user asked, which files the agent edited, and how the agent's reply ended.

Group the turns into the distinct tasks the user worked on and return the LAST THREE tasks (fewer if there are fewer), oldest first.
A task is one feature, fix or investigation; follow-up corrections to the same feature belong to the same task. Skip pure chit-chat.
For each task list its building blocks: the pieces that together make the feature work, in the order the work depends on them.
Write blocks as behaviour, not code: what the piece achieves ("Hidden maps stay built", "Neon reachable through Vertex"), not function names.

Return ONLY JSON, no prose, in exactly this shape:
{"tasks": [{"title": "short task name", "goal": "one or two plain sentences: what the user wanted and where it stands",
  "status": "done" | "active", "blocks": [{"title": "short behaviour", "detail": ["one short line on how it fits with the others"],
  "status": "done" | "active" | "pending", "files": ["paths exactly as given in the turns"]}]}]}
Only the last task may be "active", and only if its work is unfinished. Use 2 to 7 blocks per task. Only use file paths that appear in the turns.

Turns:
"""


def cache_path(sid):
    return Path.home() / '.cache' / 'cockpit' / 'task-maps' / (re.sub(r'[^A-Za-z0-9._-]', '_', sid) + '.json')


def clean(tasks, known):
    out = []
    for t in tasks if isinstance(tasks, list) else []:
        if not isinstance(t, dict) or not isinstance(t.get('title'), str):
            continue
        blocks = []
        for b in t.get('blocks') if isinstance(t.get('blocks'), list) else []:
            if not isinstance(b, dict) or not isinstance(b.get('title'), str):
                continue
            detail = b.get('detail')
            detail = [detail] if isinstance(detail, str) else [d for d in detail or [] if isinstance(d, str)]
            files = [f for f in b.get('files') or [] if isinstance(f, str) and f in known]
            status = b.get('status') if b.get('status') in ('done', 'active', 'pending') else 'done'
            blocks.append(dict(title=b['title'], detail=detail[:3], status=status, files=files))
        if blocks:
            out.append(dict(title=t['title'], goal=str(t.get('goal') or ''), status='active' if t.get('status') == 'active' else 'done', blocks=blocks))
    return out[-3:]


def main():
    data = json.load(sys.stdin)
    sid, turns = str(data['sid']), data['turns'][-60:]
    key = hashlib.sha1(json.dumps(turns, sort_keys=True).encode()).hexdigest()
    path = cache_path(sid)
    try:
        old = json.loads(path.read_text())
    except (OSError, ValueError):
        old = {}
    if old.get('key') == key:
        return
    lines = []
    for i, t in enumerate(turns):
        lines.append(f"[{i + 1}] user: {t.get('ask', '')[:500]}")
        if t.get('files'):
            lines.append('    edited: ' + ', '.join(t['files'][:20]))
        if t.get('said'):
            lines.append('    agent: ' + t['said'][-300:])
    env = dict(os.environ, GOOGLE_CLOUD_PROJECT=os.environ.get('GOOGLE_CLOUD_PROJECT', 'gpt-engineer-dev'),
               GOOGLE_CLOUD_LOCATION=os.environ.get('GOOGLE_CLOUD_LOCATION', 'global'))
    result = dict(old, key=key, at=time.time())
    try:
        run = subprocess.run(['pi', '-p', '--no-session', '--no-extensions', '--no-tools', '--no-skills', '--no-prompt-templates',
                              '--model', MODEL, PROMPT + '\n'.join(lines)],
                             capture_output=True, text=True, timeout=180, env=env, cwd='/tmp')
        reply = re.search(r'\{.*\}', run.stdout, re.S)
        tasks = clean(json.loads(reply.group(0)).get('tasks'), {f for t in turns for f in t.get('files') or []}) if reply else []
        if not tasks:
            raise ValueError((run.stderr or run.stdout).strip()[-200:] or 'empty reply')
        result.update(tasks=tasks, error='')
    except Exception as e:
        result['error'] = "couldn't draft the task map: " + str(e)[:200]
    path.parent.mkdir(parents=True, exist_ok=True)
    tmp = path.with_suffix('.tmp')
    tmp.write_text(json.dumps(result))
    tmp.replace(path)


if __name__ == '__main__':
    main()
