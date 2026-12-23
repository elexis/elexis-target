#!/usr/bin/env bash
#
# Builds all modules of bundles/ and deploys the ones that are not yet published into a local
# static Maven repository (plain directory layout), ready to be rsynced to the web server.
#
#   ./static-deploy-bundles.sh [--no-remote-check]
#
#   REPO_URL  public URL of the static repository   (default https://download.elexis.info/maven/)
#   STAGING   local output directory                (default target/static-maven-repo)
#
# Rules:
#   * versions are immutable: a module whose version already exists under REPO_URL is skipped
#   * SNAPSHOT versions are refused
#   * the existing maven-metadata.xml of each artifact is fetched first, so the deployed one is
#     merged and still lists the older versions; versions whose files no longer exist on the server
#     are removed from it (also for already published modules, so a re-run repairs the metadata)
#
# --no-remote-check  skip the checks against REPO_URL (e.g. server not reachable). Then the metadata
#                    lists only the new versions; existing artifacts are still protected by
#                    rsync --ignore-existing.
#
# Requires: bash, mvn (3.9+), python3, curl
set -euo pipefail

cd "$(dirname "$0")"
BASEDIR="$(pwd)"
REPO_URL="${REPO_URL:-https://download.elexis.info/maven/}"
REPO_URL="${REPO_URL%/}/"
STAGING="${STAGING:-target/static-maven-repo}"
case "$STAGING" in /*) ;; *) STAGING="$BASEDIR/$STAGING" ;; esac
REMOTE_CHECK=true

for arg in "$@"; do
	case "$arg" in
		--no-remote-check) REMOTE_CHECK=false ;;
		-h|--help) sed -n '2,23p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*) echo "unknown argument: $arg" >&2; exit 2 ;;
	esac
done

for tool in mvn python3 curl; do
	command -v "$tool" >/dev/null || { echo "ERROR: $tool not found" >&2; exit 1; }
done

# "<module> <groupId> <artifactId> <version>" for every module of bundles/pom.xml
modules() {
	python3 -I - "$BASEDIR/bundles" <<'EOF'
import os, sys, xml.etree.ElementTree as ET
ns = {'m': 'http://maven.apache.org/POM/4.0.0'}
base = sys.argv[1]
agg = ET.parse(os.path.join(base, 'pom.xml')).getroot()
for mod in agg.findall('m:modules/m:module', ns):
    root = ET.parse(os.path.join(base, mod.text, 'pom.xml')).getroot()
    g = root.findtext('m:groupId', namespaces=ns) or root.findtext('m:parent/m:groupId', namespaces=ns)
    a = root.findtext('m:artifactId', namespaces=ns)
    v = root.findtext('m:version', namespaces=ns) or root.findtext('m:parent/m:version', namespaces=ns)
    print(mod.text, g, a, v)
EOF
}

http_status() {
	curl -s -o /dev/null -w '%{http_code}' --connect-timeout 15 "$1" || true
}

# fetch <REPO_URL><path>/maven-metadata.xml into STAGING and drop versions whose pom is gone (404);
# rewrites the checksums if it changed. Exit status: 0 unchanged/absent, 10 changed, other = error
fetch_metadata() {
	local path="$1" a="$2" dir="$STAGING/$1"
	mkdir -p "$dir"
	for f in maven-metadata.xml maven-metadata.xml.sha1 maven-metadata.xml.md5; do
		curl -sf --connect-timeout 15 -o "$dir/$f" "$REPO_URL$path/$f" || rm -f "$dir/$f"
	done
	[ -f "$dir/maven-metadata.xml" ] || return 0
	python3 -I - "$dir/maven-metadata.xml" "$REPO_URL$path" "$a" <<'PYEOF'
import hashlib, re, sys, urllib.error, urllib.request
meta, base, a = sys.argv[1:]
text = open(meta, encoding='utf-8').read()
versions = re.findall(r'<version>([^<]+)</version>', text)
gone = []
for v in versions:
    try:
        urllib.request.urlopen(urllib.request.Request(f'{base}/{v}/{a}-{v}.pom', method='HEAD'), timeout=30)
    except urllib.error.HTTPError as e:
        if e.code != 404:
            sys.exit(f'ERROR: cannot check {base}/{v}/ (HTTP {e.code})')
        gone.append(v)
if not gone:
    sys.exit(0)
for v in gone:
    print(f'metadata: {a} {v} no longer on the server, removed from maven-metadata.xml')
    text = re.sub(r'\s*<version>' + re.escape(v) + r'</version>', '', text)
left = [v for v in versions if v not in gone]
for tag in ('release', 'latest'):
    if left:
        text = re.sub(f'<{tag}>[^<]*</{tag}>', f'<{tag}>{left[-1]}</{tag}>', text)
    else:
        text = re.sub(rf'\s*<{tag}>[^<]*</{tag}>', '', text)
data = text.encode('utf-8')
open(meta, 'wb').write(data)
open(meta + '.sha1', 'w').write(hashlib.sha1(data).hexdigest())
open(meta + '.md5', 'w').write(hashlib.md5(data).hexdigest())
sys.exit(10)
PYEOF
}

if $REMOTE_CHECK; then
	status=$(http_status "$REPO_URL")
	case "$status" in
		2??|3??|403|404) ;;   # server answers (a directory listing may be forbidden or missing)
		*) echo "ERROR: $REPO_URL not reachable (HTTP $status). Use --no-remote-check to build anyway." >&2; exit 1 ;;
	esac
fi

rm -rf "$STAGING"
mkdir -p "$STAGING"

to_deploy=()
skipped=()
metadata_fixed=false
while read -r mod g a v; do
	if [[ "$v" == *SNAPSHOT* ]]; then
		echo "ERROR: $mod has SNAPSHOT version $v - only release versions are published" >&2
		exit 1
	fi
	path="${g//.//}/$a"
	if $REMOTE_CHECK; then
		# existing metadata (and its checksums) -> deploy merges the new version into it
		rc=0; fetch_metadata "$path" "$a" || rc=$?
		case "$rc" in
			0) ;;
			10) metadata_fixed=true ;;
			*) exit 1 ;;
		esac
		status=$(http_status "$REPO_URL$path/$v/$a-$v.pom")
		case "$status" in
			200) skipped+=("$g:$a:$v"); continue ;;
			404) ;;
			*) echo "ERROR: cannot check $REPO_URL$path/$v/ (HTTP $status)" >&2; exit 1 ;;
		esac
	fi
	to_deploy+=("$mod|$g:$a:$v|$path/$v/$a-$v")
done < <(modules)

for s in ${skipped[@]+"${skipped[@]}"}; do
	echo "skip    $s (already published)"
done
if [ ${#to_deploy[@]} -eq 0 ] && ! $metadata_fixed; then
	echo "Nothing to deploy."
	exit 0
fi

if [ ${#to_deploy[@]} -gt 0 ]; then
	projects=$(printf '%s\n' "${to_deploy[@]}" | cut -d'|' -f1 | paste -sd, -)
	echo "deploy  $projects -> $STAGING"
	mvn -B -f bundles/pom.xml -pl "$projects" clean deploy \
		-DaltDeploymentRepository="elexis-static::file://$STAGING"
else
	echo "Nothing to deploy, only repaired maven-metadata.xml (step 2 below is enough)."
fi

# sanity checks on the result
failed=false
for entry in ${to_deploy[@]+"${to_deploy[@]}"}; do
	mod=$(cut -d'|' -f1 <<<"$entry")
	gav=$(cut -d'|' -f2 <<<"$entry")
	prefix="$STAGING/$(cut -d'|' -f3 <<<"$entry")"
	ok=true
	expected=("$prefix.jar" "$prefix.pom" "$prefix.jar.sha1")
	# a sources jar is required from every module that builds one (not from the native-only fragments)
	if grep -q '<id>sources-jar</id>' "$BASEDIR/bundles/$mod/pom.xml"; then
		expected+=("$prefix-sources.jar")
	fi
	for f in "${expected[@]}"; do
		[ -f "$f" ] || { echo "ERROR: $gav: missing ${f#"$STAGING"/}" >&2; ok=false; }
	done
	if [ -f "$prefix.pom" ] && grep -q '<parent>' "$prefix.pom"; then
		echo "ERROR: $gav: published pom references a parent (flatten-maven-plugin not applied)" >&2
		ok=false
	fi
	if $ok; then echo "ok      $gav"; else failed=true; fi
done
$failed && exit 1

DEST="root@download.elexis.info:/mnt/volume-nbg1-1/download.elexis.info/maven/"

cat <<EOF

Static Maven repository created in:
  $STAGING


Publish (DEST = <user>@<host>:<docroot>/maven/, served as $REPO_URL):
  # 1. artifacts - never overwrite a published version
  rsync -av --ignore-existing --exclude 'maven-metadata.xml*' "$STAGING/" $DEST
  # 2. metadata - must be replaced (merged version list)
  rsync -av --include '*/' --include 'maven-metadata.xml*' --exclude '*' "$STAGING/" $DEST

EOF
$REMOTE_CHECK || echo "WARNING: --no-remote-check: maven-metadata.xml lists only the versions deployed now."
