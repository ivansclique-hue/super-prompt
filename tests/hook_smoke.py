import json
from pathlib import Path
import subprocess
import sys
import tempfile

package = Path(__file__).resolve().parents[1]
skill = package / 'skills/super-prompt'
hook = package / 'hooks/super_prompt.py'
routes = json.loads((skill / 'references/routes.json').read_text(encoding='utf8'))['modes']
passed = 0
with tempfile.TemporaryDirectory() as base:
    for name in ('bike-shop', 'second-workspace'):
        cwd = Path(base) / name
        cwd.mkdir()
        for row in routes:
            objective = 'Fictional fixture objective'
            event = {'hook_event_name': 'UserPromptSubmit', 'prompt': row['prefix'] + ' ' + objective}
            proc = subprocess.run([sys.executable, str(hook), '--skill-root', str(skill)],
                cwd=cwd, input=json.dumps(event), capture_output=True, text=True, encoding='utf-8', timeout=5, check=True)
            context = json.loads(proc.stdout)['hookSpecificOutput']['additionalContext']
            if 'Selected mode: ' + row['id'] + '.' not in context or objective in proc.stdout:
                raise SystemExit('Routing or privacy failure in ' + row['id'])
            passed += 1
print(f'{passed} subprocess checks passed. Native host dispatch remains untested.')
