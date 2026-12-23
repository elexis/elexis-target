#!/usr/bin/env python3
"""Check a .target file against its remote locations.

  * p2 locations:    every <unit> must exist in its repository; shows the version that resolves
  * Maven locations: every artifact must exist on Maven Central; reports newer versions
                     (newest within the same major version, and newest overall)
  * own artifacts:   groupId info.elexis.target, built from ../bundles/<artifactId>: the version must
                     match the module pom; its <upstream.artifact> property is checked for updates;
                     reports whether it is published in the location's <repositories>

usage: check-target.py [path/to/elexis.target] [--no-p2] [--no-maven] [--updates-only]
"""
import concurrent.futures as cf
import os
import re
import sys
import urllib.error
import urllib.request
import xml.etree.ElementTree as ET

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from p2units import iter_units  # noqa: E402

MAVEN = 'https://repo1.maven.org/maven2'
OWN_GROUP = 'info.elexis.target'
BUNDLES = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'bundles')
POM_NS = {'m': 'http://maven.apache.org/POM/4.0.0'}
UNSTABLE = re.compile(r'(?i)alpha|beta|[.-]rc|-m\d|snapshot|\.cr\d|-b\d|preview|-ea')


def check_p2(repo, units):
    try:
        have = {}
        for u in iter_units(repo):
            have.setdefault(u.get('id'), []).append(u.get('version'))
    except IOError as e:
        return [f'  ERROR   {e}']
    lines = []
    for uid in units:
        if uid in have:
            lines.append(f'  ok      {uid} {sorted(have[uid])[-1]}')
        else:
            lines.append(f'  MISSING {uid}')
    return lines


def check_maven(g, a, v):
    path = f"{MAVEN}/{g.replace('.', '/')}/{a}"
    try:
        meta = urllib.request.urlopen(f'{path}/maven-metadata.xml', timeout=60).read().decode()
    except Exception as e:
        return f'  ERROR   {g}:{a}:{v} {e}'
    versions = re.findall(r'<version>([^<]+)</version>', meta)
    if v not in versions:
        return f'  MISSING {g}:{a}:{v}'
    stable = [x for x in versions if not UNSTABLE.search(x)]
    # ignore date-style versions (e.g. commons-collections 20040616) unless we use one
    if not re.match(r'\d{8}', v):
        stable = [x for x in stable if not re.match(r'\d{8}', x)]
    major = [x for x in stable if x.split('.')[0] == v.split('.')[0]]
    same, latest = (major[-1] if major else v), (stable[-1] if stable else v)
    if same == v and latest == v:
        return f'  ok      {g}:{a}:{v}'
    return f'  UPDATE  {g}:{a}:{v}  -> same major: {same}  latest: {latest}'


def published(g, a, v, repos):
    for repo in repos:
        url = f"{repo.rstrip('/')}/{g.replace('.', '/')}/{a}/{v}/{a}-{v}.pom"
        try:
            urllib.request.urlopen(urllib.request.Request(url, method='HEAD'), timeout=30)
            return 'published'
        except urllib.error.HTTPError as e:
            if e.code != 404:
                return f'publication unknown (HTTP {e.code})'
        except Exception as e:
            return f'publication unknown ({e})'
    return 'NOT PUBLISHED (static-deploy-bundles.sh)' if repos else 'no <repositories> in location'


def check_own(g, a, v, repos=()):
    pom = os.path.join(BUNDLES, a, 'pom.xml')
    if not os.path.exists(pom):
        return f'  MISSING {g}:{a}:{v} (no module bundles/{a})'
    root = ET.parse(pom).getroot()
    version = root.findtext('m:version', namespaces=POM_NS)
    props = {e.tag.split('}')[1]: (e.text or '').strip()
             for e in root.findall('m:properties/*', POM_NS)}
    if version != v:
        return f'  MISMATCH {g}:{a}:{v} but bundles/{a}/pom.xml has {version}'
    upstream = re.sub(r'\$\{([^}]+)\}', lambda m: props.get(m.group(1), m.group(0)), props.get('upstream.artifact', ''))
    state = published(g, a, v, repos)
    head = f'  ok      {g}:{a}:{v} (own, {state})' if state == 'published' else f'  UNPUBL  {g}:{a}:{v} (own, {state})'
    if upstream.count(':') != 2:
        return head
    line = check_maven(*upstream.split(':'))
    return head + ('' if line.startswith('  ok') else f'\n    upstream:{line.strip()[7:]}')


def check_dep(g, a, v, repos=()):
    return check_own(g, a, v, repos) if g == OWN_GROUP else check_maven(g, a, v)


def main():
    args = [a for a in sys.argv[1:] if not a.startswith('--')]
    target = args[0] if args else os.path.join(os.path.dirname(__file__), '..', 'target-definition', 'elexis.target')
    tree = ET.parse(target)
    with cf.ThreadPoolExecutor(8) as ex:
        if '--no-p2' not in sys.argv:
            jobs = []
            for loc in tree.iter('location'):
                if loc.get('type') == 'InstallableUnit':
                    repo = loc.find('repository').get('location')
                    jobs.append((repo, ex.submit(check_p2, repo, [u.get('id') for u in loc.findall('unit')])))
            for repo, job in jobs:
                print(f'p2 {repo}')
                print('\n'.join(job.result()))
        if '--no-maven' not in sys.argv:
            deps = [(d.findtext('groupId'), d.findtext('artifactId'), d.findtext('version'),
                     tuple(r.findtext('url') for r in loc.iter('repository') if r.findtext('url')))
                    for loc in tree.iter('location') if loc.get('type') == 'Maven'
                    for d in loc.iter('dependency')]
            print(f'maven ({len(deps)} artifacts)')
            for line in ex.map(lambda d: check_dep(*d), deps):
                if '--updates-only' not in sys.argv or not line.startswith('  ok') or 'upstream:' in line:
                    print(line)


if __name__ == '__main__':
    main()
