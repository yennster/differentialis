import subprocess, sys
repo, n = sys.argv[1], int(sys.argv[2])
subprocess.run(['git', 'init', '-q', '-b', 'main', repo], check=True)
s = []
for i in range(1, n + 1):
    m, c = f'Change number {i}', f'let value = {i}\n'
    s.append(f'commit refs/heads/main\nmark :{i}\nauthor T <t@example.com> {1700000000 + i * 60} +0000\ncommitter T <t@example.com> {1700000000 + i * 60} +0000\ndata {len(m)}\n{m}\n' + (f'from :{i-1}\n' if i > 1 else '') + f'M 100644 inline Rocket.swift\ndata {len(c)}\n{c}\n')
subprocess.run(['git', '-C', repo, 'fast-import', '--quiet'], input=''.join(s).encode(), check=True)
subprocess.run(['git', '-C', repo, 'reset', '-q', '--hard'], check=True)
