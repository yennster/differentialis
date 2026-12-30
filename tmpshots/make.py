import os, subprocess, sys
# make.py <repo> <files> <folders> : second-newest commit adds the files, newest is small, all are then edited
repo, n, d = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
g = lambda *a, **k: subprocess.run(['git', '-C', repo, '-c', 'user.name=t', '-c', 'user.email=t@example.com', '-c', 'gc.auto=0', *a], check=True, stdout=subprocess.DEVNULL, **k)
os.makedirs(repo); g('init', '-b', 'main')
open(f'{repo}/README.md', 'w').write('hello\n'); g('add', '-A'); g('commit', '-m', 'First commit')
per = n // d
def path(i):
    f = i // per
    return f'{repo}/Sources/module{f % 40}/group{f % 400}/folder{f}/FileNumber{i}.swift'
def write(text):
    for i in range(n):
        p = path(i)
        if i % per == 0: os.makedirs(os.path.dirname(p), exist_ok=True)
        open(p, 'w').write(f'let value = "{text}{i}"\n')
write('a'); g('add', '-A'); g('commit', '-m', 'Big commit')
open(f'{repo}/README.md', 'w').write('hello again\n'); g('commit', '-am', 'Small commit')
write('b')
