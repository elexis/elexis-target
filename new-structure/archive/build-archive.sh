#!/usr/bin/env bash
#
# Builds the INDEPENDENT copy of the target platform: a self-contained static p2 repository with everything
# target-definition/elexis.target resolves to (p2 + Maven locations, own bundles, sources, all platforms),
# plus elexis-archive.target, which references nothing but this copy. The directory is uploaded with rsync to
#
#     https://download.elexis.info/elexis/target/<target-name>/        (target-name from ../pom.xml)
#
# Steps
#   1. pre-checks: tools, own Maven artifacts published, the archive URL not yet published (immutable, D6)
#   2. mvn -Parchive clean verify -> target-platform-configuration:mirror-target-platform in target-definition
#                           -> target-definition/target/archive/<target-name>/  (no source bundles: Tycho ignores
#                           sources for eclipse-target-definition projects)
#   3. tools/gen-archive-target.py -> <archive>/elexis-archive.target (copied to target-definition/ at the end,
#      only if all checks passed)
#   4. completeness checks: every p2 unit and every Maven coordinate of elexis.target is in the archive,
#      bundles with unsatisfied mandatory requirements are reported (tools/p2unresolved.py),
#      every artifact file listed in the metadata exists
#   5. offline resolution of the archive target (archive/verify, mvn -o, file:// URL, all 6 environments)
#   6. archive-info.txt (provenance) and the rsync commands
#
# Why p2 and not a Maven repository: the target needs p2 features (*.feature.group) and p2 metadata (platform
# filters, source bundles) from SimRel/JustJ/Nebula/...; a Maven repository cannot carry these. A p2 repository is
# a static file tree as well (rsync, plain HTTP), and consumers can use the URL directly as before.
#
# usage: archive/build-archive.sh [--skip-build] [--no-verify] [--allow-published | --replace] [--url URL] [-h]
#   --skip-build       reuse target-definition/target/archive/<target-name>/ from an earlier run (steps 3-6 only)
#   --no-verify        skip the offline resolution (step 5)
#   --allow-published  build even though the URL already has a published archive (local tests only; no rsync
#                      commands are printed then)
#   --replace          the URL is published, but the archive is still a PRE-RELEASE (no consumer/CI uses it yet,
#                      decision 2026-12-21): build and print rsync commands that overwrite it and delete stale
#                      files. Once consumers/CI use the archive, never replace it - use a new <target-name> (D6).
#   --url URL          publication URL (default https://download.elexis.info/elexis/target/<target-name>/)
# env: DEST  rsync destination (default root@download.elexis.info:/mnt/volume-nbg1-1/download.elexis.info/elexis/target/<target-name>/)
#
set -euo pipefail

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
BASEDIR="$(cd "$(dirname "$SCRIPT")/.." && pwd)"
cd "$BASEDIR"

SKIP_BUILD=false
VERIFY=true
ALLOW_PUBLISHED=false
REPLACE=false
URL=""
while [ $# -gt 0 ]; do
	case "$1" in
	--skip-build) SKIP_BUILD=true ;;
	--no-verify) VERIFY=false ;;
	--allow-published) ALLOW_PUBLISHED=true ;;
	--replace) REPLACE=true ;;
	--url) shift; URL="${1:?--url needs a value}" ;;
	-h | --help) sed -n '2,/^set -euo/p' "$SCRIPT" | sed '$d; s/^# \{0,1\}//'; exit 0 ;;
	*) echo "ERROR: unknown argument $1 (see -h)" >&2; exit 1 ;;
	esac
	shift
done

for tool in mvn python3 curl; do
	command -v "$tool" >/dev/null || { echo "ERROR: $tool not found" >&2; exit 1; }
done

TARGET_NAME=$(python3 -I - "$BASEDIR/pom.xml" <<'EOF'
import sys, xml.etree.ElementTree as ET
ns = {'m': 'http://maven.apache.org/POM/4.0.0'}
print(ET.parse(sys.argv[1]).getroot().findtext('m:properties/m:target-name', namespaces=ns))
EOF
)
if [ -z "$TARGET_NAME" ] || [ "$TARGET_NAME" = "None" ]; then
	echo "ERROR: no <target-name> in pom.xml" >&2
	exit 1
fi
URL="${URL:-https://download.elexis.info/elexis/target/$TARGET_NAME/}"
URL="${URL%/}/"
DEST="${DEST:-root@download.elexis.info:/mnt/volume-nbg1-1/download.elexis.info/elexis/target/$TARGET_NAME/}"
ARCHIVE="$BASEDIR/target-definition/target/archive/$TARGET_NAME"
TARGET_FILE="$BASEDIR/target-definition/elexis.target"
# generated into the archive first; copied to target-definition/ only when all checks passed
ARCHIVE_TARGET="$ARCHIVE/elexis-archive.target"
COMMITTED_TARGET="$BASEDIR/target-definition/elexis-archive.target"

echo "target name : $TARGET_NAME"
echo "archive dir : $ARCHIVE"
echo "publish URL : $URL"
echo

http_status() {
	curl -s -o /dev/null -w '%{http_code}' --connect-timeout 15 "$1" || true
}

# ---------------------------------------------------------------- 1. pre-checks
published=false
status=$(http_status "${URL}p2.index")
case "$status" in
200) published=true ;;
404) ;;
*) echo "ERROR: cannot check ${URL}p2.index (HTTP $status) - is the server reachable?" >&2; exit 1 ;;
esac
if $published; then
	if $REPLACE; then
		echo "WARNING: $URL is already published - it will be REPLACED (pre-release, --replace)."
	elif $ALLOW_PUBLISHED; then
		echo "WARNING: $URL is already published - building for local tests only, nothing to upload."
	else
		echo "ERROR: $URL already contains a published archive. Published archives are immutable (D6):" >&2
		echo "       a changed target needs a new <target-name>. Use --allow-published for local tests, or" >&2
		echo "       --replace if the archive is still a pre-release that nobody uses." >&2
		exit 1
	fi
elif $REPLACE; then
	echo "NOTE: --replace given, but $URL is not published yet - normal upload."
	REPLACE=false
fi

# own artifacts (Maven locations with an extra <repositories> entry) must be published, otherwise the build
# resolves them from ~/.m2 only and the archive would not be reproducible from the published sources
python3 -I - "$TARGET_FILE" <<'EOF'
import re, sys, urllib.request, urllib.error
t = open(sys.argv[1], encoding='utf-8').read()
t = re.sub(r'<!--.*?-->', '', t, flags=re.S)
missing = []
for loc in re.findall(r'<location[^>]*type="Maven"[^>]*>.*?</location>', t, flags=re.S):
    repos = re.findall(r'<url>([^<]+)</url>', loc)
    if not repos:
        continue
    for g, a, v in re.findall(r'<groupId>([^<]+)</groupId>\s*<artifactId>([^<]+)</artifactId>\s*<version>([^<]+)</version>', loc):
        ok = False
        for r in repos:
            url = f"{r.rstrip('/')}/{g.replace('.', '/')}/{a}/{v}/{a}-{v}.pom"
            try:
                with urllib.request.urlopen(urllib.request.Request(url, method='HEAD'), timeout=30):
                    ok = True
                    break
            except urllib.error.URLError:
                pass
        if not ok:
            missing.append(f'{g}:{a}:{v}')
if missing:
    print('ERROR: own artifacts not published (run ./static-deploy-bundles.sh first):', file=sys.stderr)
    for m in missing:
        print('  ' + m, file=sys.stderr)
    sys.exit(1)
print('own artifacts : all published')
EOF

# ---------------------------------------------------------------- 2. build (mirror)
has_metadata() {
	compgen -G "$ARCHIVE/content.*" >/dev/null && compgen -G "$ARCHIVE/artifacts.*" >/dev/null
}
if $SKIP_BUILD; then
	has_metadata || { echo "ERROR: --skip-build, but $ARCHIVE has no p2 metadata" >&2; exit 1; }
	echo "build         : skipped, reusing $ARCHIVE"
else
	echo "build         : mvn -Parchive clean verify (mirror-target-platform in target-definition) ..."
	mvn -B -f "$BASEDIR/pom.xml" -Parchive clean verify
	has_metadata || { echo "ERROR: build finished, but $ARCHIVE has no content.*/artifacts.* (p2 metadata)" >&2; exit 1; }
fi

# the p2 mirror does not write p2.index; without it clients probe several file names (and log 404s)
if [ ! -f "$ARCHIVE/p2.index" ]; then
	{
		echo "version=1"
		if [ -f "$ARCHIVE/content.xml.xz" ]; then
			echo 'metadata.repository.factory.order=content.xml.xz,content.xml,\!'
		else
			echo 'metadata.repository.factory.order=content.xml,\!'
		fi
		if [ -f "$ARCHIVE/artifacts.xml.xz" ]; then
			echo 'artifact.repository.factory.order=artifacts.xml.xz,artifacts.xml,\!'
		else
			echo 'artifact.repository.factory.order=artifacts.xml,\!'
		fi
	} >"$ARCHIVE/p2.index"
fi

# fail fast with a useful message if the mirror did not see the target platform (lazy resolution)
units=$(python3 -I - "$BASEDIR/tools" "$ARCHIVE" <<'EOF'
import sys
sys.path.insert(0, sys.argv[1])
from p2units import iter_units
print(sum(1 for _ in iter_units(sys.argv[2])))
EOF
)
if [ "$units" -lt 100 ]; then
	echo "ERROR: the archive has only $units units - the mirror did not get the complete target platform." >&2
	echo "       Check the mirror-target-platform output in the Maven log (target-definition, -Parchive)." >&2
	exit 1
fi
echo "mirror        : $units units"

# ---------------------------------------------------------------- 3. archive target
python3 -I "$BASEDIR/tools/gen-archive-target.py" "$ARCHIVE" "$URL" "$ARCHIVE_TARGET"

# ---------------------------------------------------------------- 4. completeness checks
python3 -I - "$BASEDIR/tools" "$ARCHIVE" "$TARGET_FILE" <<'EOF'
import os, re, sys, io, lzma, zipfile
import xml.etree.ElementTree as ET
sys.path.insert(0, sys.argv[1])
from p2units import iter_units
from p2unresolved import unresolved
archive, target_file = sys.argv[2], sys.argv[3]
errors, warnings = [], []

units = list(iter_units(archive))
ids = {}
maven = set()
for u in units:
    ids.setdefault(u.get('id'), set()).add(u.get('version'))
    props = {p.get('name'): p.get('value') for p in u.iter('property')}
    # plain bundles carry maven-groupId/..., bundles Tycho wrapped (missingManifest="generate") maven-wrapped-groupId/...
    for prefix in ('maven-', 'maven-wrapped-'):
        if prefix + 'groupId' in props:
            maven.add((props[prefix + 'groupId'], props.get(prefix + 'artifactId'), props.get(prefix + 'version')))
sources = sum(1 for i in ids if i.endswith('.source'))
print(f'archive       : {len(units)} units, {len(ids)} ids, {sources} source bundles')
if not units:
    errors.append('the archive contains no units')
if sources == 0:
    print('note          : no source bundles (Tycho ignores sources when mirroring a target-definition project)')

t = open(target_file, encoding='utf-8').read()
t = re.sub(r'<!--.*?-->', '', t, flags=re.S)

# p2 units of the target definition
for uid, ver in re.findall(r'<unit id="([^"]+)" version="([^"]+)"', t):
    if uid not in ids:
        errors.append(f'p2 unit missing: {uid}')
    elif ver != '0.0.0' and ver not in ids[uid]:
        errors.append(f'p2 unit {uid}: version {ver} missing (archive has {sorted(ids[uid])})')

# Maven coordinates (best effort: Tycho records maven-groupId/-artifactId/-version on the generated units)
coords = re.findall(r'<groupId>([^<]+)</groupId>\s*<artifactId>([^<]+)</artifactId>\s*<version>([^<]+)</version>', t)
if maven:
    # warning only: the authoritative check is the offline resolution (step 5)
    for g, a, v in coords:
        if (g, a, v) not in maven:
            warnings.append(f'Maven artifact not found by coordinates: {g}:{a}:{v}')
else:
    warnings.append(f'units carry no maven-groupId properties - the {len(coords)} Maven coordinates could not be '
                    'checked individually (the offline resolution in step 5 still covers them)')

# every artifact of the metadata must exist on disk
def load(kind):
    for name, dec in [(f'{kind}.xml.xz', lzma.decompress),
                      (f'{kind}.jar', lambda b: zipfile.ZipFile(io.BytesIO(b)).read(f'{kind}.xml')),
                      (f'{kind}.xml', lambda b: b)]:
        p = os.path.join(archive, name)
        if os.path.exists(p):
            return ET.fromstring(dec(open(p, 'rb').read()))
    return None
arts = load('artifacts')
if arts is None:
    errors.append('no artifacts.xml(.xz|.jar) in the archive')
else:
    n = 0
    for a in arts.iter('artifact'):
        c, i, v = a.get('classifier'), a.get('id'), a.get('version')
        if c == 'osgi.bundle':
            path = os.path.join(archive, 'plugins', f'{i}_{v}.jar')
            alt = os.path.join(archive, 'plugins', f'{i}_{v}')
        elif c == 'org.eclipse.update.feature':
            path = os.path.join(archive, 'features', f'{i}_{v}.jar')
            alt = path
        else:
            path = os.path.join(archive, 'binary', f'{i}_{v}')
            alt = path
        n += 1
        if not (os.path.exists(path) or os.path.exists(alt)):
            errors.append(f'artifact file missing: {os.path.relpath(path, archive)}')
    print(f'artifacts     : {n} listed, files checked')

# bundles whose mandatory requirements nothing in the archive satisfies (warning: harmless if nobody uses them,
# but a consumer that needs one fails to resolve - e.g. org.eclipse.swt.svg without JSVG, 2026-12-21).
# Accepted: members of the platform feature that need what the target deliberately omits (servlet/HTTP service
# - decision "target without servlet API" -, Lucene for the help system, JSch)
ACCEPTED = {'org.eclipse.equinox.http.jetty', 'org.eclipse.equinox.http.registry', 'org.eclipse.equinox.http.servlet',
            'org.eclipse.equinox.jsp.jasper', 'org.eclipse.help.base', 'org.eclipse.help.webapp',
            'org.eclipse.jsch.core', 'org.eclipse.jsch.ui'}
dangling = unresolved(units)
accepted = [u for u in dangling if u[0] in ACCEPTED]
for uid, ver, missing in dangling:
    if uid not in ACCEPTED:
        warnings.append(f"unresolvable bundle {uid} {ver}: {', '.join(missing[:4])}{' ...' if len(missing) > 4 else ''}")
print(f'requirements  : {len(dangling) - len(accepted)} unresolvable bundles ({len(accepted)} accepted: '
      f"{', '.join(sorted(u[0] for u in accepted)) or '-'})")

for w in warnings:
    print('WARNING: ' + w)
if errors:
    print(f'ERROR: archive incomplete ({len(errors)}):', file=sys.stderr)
    for e in errors[:100]:
        print('  ' + e, file=sys.stderr)
    sys.exit(1)
print('completeness  : ok')
EOF

# ---------------------------------------------------------------- 5. offline resolution
if $VERIFY; then
	VERIFY_DIR="$BASEDIR/archive/verify/target"
	mkdir -p "$VERIFY_DIR"
	LOCAL_TARGET="$VERIFY_DIR/local-archive.target"
	# same target, but pointing at the local directory instead of the publication URL
	python3 -I - "$ARCHIVE_TARGET" "$URL" "file://$ARCHIVE/" "$LOCAL_TARGET" <<'EOF'
import sys
src, url, local, out = sys.argv[1:]
t = open(src, encoding='utf-8').read()
assert f'location="{url}"' in t, 'publication URL not found in the archive target'
open(out, 'w', encoding='utf-8').write(t.replace(f'location="{url}"', f'location="{local}"'))
EOF
	echo "verify        : offline resolution of the archive target (mvn -o) ..."
	# no 'clean': it would delete the generated local target file
	mvn -B -o -f "$BASEDIR/archive/verify/pom.xml" verify -Darchive.target.file="$LOCAL_TARGET"
	echo "verify        : ok - the archive alone resolves the complete target platform"
else
	echo "verify        : skipped (--no-verify)"
fi

# ---------------------------------------------------------------- 6. provenance + rsync
{
	echo "Elexis target platform archive $TARGET_NAME"
	echo "built      : $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "url        : $URL"
	echo "source     : elexis-target $(git -C "$BASEDIR" rev-parse --abbrev-ref HEAD 2>/dev/null || echo '?')" \
		"$(git -C "$BASEDIR" rev-parse --short HEAD 2>/dev/null || echo '?')$(git -C "$BASEDIR" status --porcelain -- . 2>/dev/null | grep -q . && echo ' (uncommitted changes)')"
	echo "definition : new-structure/target-definition/elexis.target (sha256 $(sha256sum "$TARGET_FILE" 2>/dev/null | cut -c1-64 || shasum -a 256 "$TARGET_FILE" | cut -c1-64))"
	echo "usage      : p2 repository; elexis-archive.target lists every unit and references only this URL"
	if $REPLACE; then echo "note       : replaces the pre-release publication of this URL"; fi
} >"$ARCHIVE/archive-info.txt"

cp "$ARCHIVE_TARGET" "$COMMITTED_TARGET"
size=$(du -sh "$ARCHIVE" | cut -f1)
echo
echo "Archive ready: $ARCHIVE ($size)"
echo "Commit target-definition/elexis-archive.target together with the elexis.target it was built from."

if $REPLACE; then
	cat <<EOF

Replace the published pre-release (metadata after the artifacts, stale files deleted last):

# 1. bundles, features, binaries - add new, overwrite changed
rsync -av --checksum --exclude '/content.*' --exclude '/artifacts.*' --exclude '/p2.index' \\
    --exclude '/elexis-archive.target' --exclude '/archive-info.txt' \\
    "$ARCHIVE/" "$DEST"
# 2. p2 metadata, archive target, info - overwrite
rsync -av --checksum --include '/content.*' --include '/artifacts.*' --include '/p2.index' \\
    --include '/elexis-archive.target' --include '/archive-info.txt' --exclude '*' \\
    "$ARCHIVE/" "$DEST"
# 3. delete files that are no longer part of the archive - check the dry run (-n) first, then without -n
rsync -av --delete -n "$ARCHIVE/" "$DEST"

Afterwards: in Eclipse, reload the archive target (Preferences > Target Platform > Reload).
EOF
	exit 0
fi

if $published; then
	echo "Not uploading: $URL is already published."
	exit 0
fi

cat <<EOF

Upload (metadata last, so a half finished upload is never a usable repository):

# 1. bundles, features, binaries - never overwrite anything
rsync -av --ignore-existing --exclude '/content.*' --exclude '/artifacts.*' --exclude '/p2.index' \\
    --exclude '/elexis-archive.target' --exclude '/archive-info.txt' \\
    "$ARCHIVE/" "$DEST"
# 2. p2 metadata, archive target, info
rsync -av --ignore-existing --include '/content.*' --include '/artifacts.*' --include '/p2.index' \\
    --include '/elexis-archive.target' --include '/archive-info.txt' --exclude '*' \\
    "$ARCHIVE/" "$DEST"

Check afterwards: curl -sI ${URL}p2.index
EOF
