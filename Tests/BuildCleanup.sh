#!/bin/bash
# 仅在独立沙箱中模拟成功、失败和显式保留，不触碰历史测试目录。
set -euo pipefail
cd "$(dirname "$0")/.."
root=$PWD
sandbox=$(mktemp -d)
trap 'rm -rf -- "$sandbox"' EXIT
cd "$sandbox"
for keep in 0 1; do
    status=0
    MODORA_KEEP_TEST_BUILDS=$keep bash -eu -c '
        source "$1/Tests/modules.sh"
        modora_test_workspace probe
        echo "$out" > latest
        mkdir "$out/objects" "$out/base" "$out/after"
        touch "$out/before" "$out/results.csv" "$out/report.log"
        exit 23
    ' bash "$root" || status=$?
    dir=$(cat latest)
    [[ $status == 23 && -f "$dir/results.csv" && -f "$dir/report.log" ]]
    for name in objects base before after; do
        if [[ $keep == 1 ]]; then
            [[ -e "$dir/$name" ]]
        else
            [[ ! -e "$dir/$name" ]]
        fi
    done
done

python3 -B - "$root" <<'PY'
import os
from pathlib import Path
import runpy
import sys
from unittest.mock import patch

pods = runpy.run_path(str(Path(sys.argv[1]) / 'Tools/check-pods.py'))
job = pods['build_test_job']
selection = ('Module',)
for keep in (False, True):
    for fail in (False, True):
        folder = Path(f'pod-{keep}-{fail}')
        folder.mkdir()
        outputs = ['intermediates', 'built', pods['client'](selection)]
        records = ['build.log', 'install.log', 'Podfile.lock', 'Pods', 'cache']

        def compile_client(path, selections):
            for name in outputs[:2] + records[-2:]:
                (path / name).mkdir()
            for name in outputs[2:] + records[:-2]:
                (path / name).touch()
            if fail:
                raise RuntimeError('expected failure')

        with patch.dict(job.__globals__, build=compile_client), patch.dict(
            os.environ, MODORA_KEEP_TEST_BUILDS=str(int(keep))
        ):
            try:
                job(folder, [selection])
            except RuntimeError:
                assert fail
            else:
                assert not fail
        assert all((folder / name).exists() == keep for name in outputs)
        assert all((folder / name).exists() for name in records)
PY
echo "PASS build cleanup"
