set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD; out=${OUT:-/private/tmp/dfn}; mkdir -p $out
list() { sed -n '/^sources=(/,/^)/p' scripts/test-linux.sh | sed '1d;$d' | while read -r f; do find "$1/$f" -name '*.swift'; done; }
git worktree add -f $out/old origin/main >/dev/null 2>&1
swiftc -swift-version 6 -O -module-name Differentialis -o $out/new $(list "$root/Differentialis") tools/linux-tests/StandIns.swift tmpnfs/main.swift &
(cd $out/old && swiftc -swift-version 6 -O -D OLD -module-name Differentialis -o $out/oldbin $(list "$out/old/Differentialis") tools/linux-tests/StandIns.swift "$root/tmpnfs/main.swift") &
wait
rm -rf $out/share; mkdir -p $out/share $out/mnt; git init -q $out/share/r
for i in $(seq 0 255); do n=$(printf %02x $i); mkdir -p $out/share/r/.git/lfs/objects/$n/{01,02,03,04}; done; mkdir -p $out/share/r/.git/lfs/tmp
echo "== local"; $out/oldbin $out/share/r $out/share/r; $out/new $out/share/r $out/share/r
[ "$(uname)" = Darwin ] || exit 0
echo "$out/share -mapall=$(id -u):$(id -g) localhost" | sudo tee /etc/exports; sudo nfsd checkexports || true; sudo nfsd enable; sudo nfsd start || true; sleep 4; showmount -e localhost || true
for v in 3 4; do
  echo "== NFS $v"
  sudo mount -t nfs -o vers=$v,resvport,nolocks localhost:$out/share $out/mnt 2>&1 || { echo "no mount"; continue; }
  nfsstat -m $out/mnt | head -5 || true
  $out/oldbin $out/mnt/r $out/share/r; $out/new $out/mnt/r $out/share/r
  sudo umount -f $out/mnt || true
done
