#!/usr/bin/env bash
# Run pure-JVM socket/diagnostic checks against the actual compiled Android classes.
# First compile :app:compileDebugKotlin with the selected Android target.
set -euo pipefail
project_dir="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
python3 - "$project_dir" <<'PY'
from pathlib import Path
import os
import re
import subprocess
import sys
import tempfile

root = Path(sys.argv[1])
classes = root / 'build/app/tmp/kotlin-classes/debug'
if not (classes / 'dev/raah/raah/ProbeSockets.class').is_file():
    sys.exit('Compiled Android classes are missing. Run :app:compileDebugKotlin first.')
gradle_cache = Path(os.environ.get('GRADLE_USER_HOME', str(Path.home() / '.gradle'))) / 'caches/modules-2/files-2.1/org.jetbrains.kotlin/kotlin-stdlib'
# Pick the latest cached standard library, excluding source/javadoc archives.
def version_key(path):
    return tuple(int(n) for n in re.findall(r'\d+', path.name))
candidates = []
if gradle_cache.is_dir():
    for version in sorted(gradle_cache.iterdir(), key=version_key, reverse=True):
        candidates += [p for p in version.rglob('*.jar') if p.name == f'kotlin-stdlib-{version.name}.jar']
if not candidates:
    sys.exit('Cached Kotlin standard library not found. Set GRADLE_USER_HOME to the Android build cache.')
classpath = os.pathsep.join([str(classes), str(candidates[0])])
source = root / 'android/app/src/androidTest/java/dev/raah/raah/ProbeSocketJvmCheck.java'
with tempfile.TemporaryDirectory(prefix='raah-probe-jvm-') as output:
    subprocess.run(['javac', '-cp', classpath, '-d', output, str(source)], check=True)
    subprocess.run(['java', '-cp', output + os.pathsep + classpath, 'dev.raah.raah.ProbeSocketJvmCheck'], check=True)
PY
