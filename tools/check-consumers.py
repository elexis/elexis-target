#!/usr/bin/env python3
"""Find bundle/feature references in the consumer repositories that neither the target nor the repositories provide.

usage: check-consumers.py <target-repository-url-or-directory> <consumer-repo-dir>...
example: check-consumers.py https://download.elexis.info/elexis/target/2026-12-java25/ \\
             ../elexis-3-core ../elexis-3-base ../medelexis-3 ../medelexis-3-application
output: "<missing id> <- <where>, ..." ; exit code 1 if anything is missing

Checked (each against the units of the target repository plus the bundles/features of all given repositories):
  * feature.xml   <plugin id>, <includes id>, <import plugin|feature>
  * pom.xml       <dependency>/<requirement> of type eclipse-plugin/eclipse-feature/p2-installable-unit
                  (extraRequirements, tycho-surefire <dependencies>, ...; Tycho fails on every missing one)
  * MANIFEST.MF   non-optional Require-Bundle
Not checked: Import-Package (the OSGi resolution / build reports these), .launch files (missing entries are ignored).
Note: pom entries in a plugin configuration Maven ignores (e.g. surefire settings inside target-platform-configuration)
are reported as well; modules that are not part of the reactor too - check before editing.
Written 2026-12-21 for the switch to 2026-12-java25 (dead references to removed bundles broke the test runs one by one).
"""
import collections
import glob
import os
import re
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from p2units import iter_units  # noqa: E402

SKIP_DIRS = ('/target/', '/bin/', '/.m2/', '/node_modules/')


def _files(repo, pattern):
    for f in glob.glob(os.path.join(repo, '**', pattern), recursive=True):
        if not any(d in f.replace(os.sep, '/') for d in SKIP_DIRS):
            yield f


def _read(f):
    with open(f, encoding='utf-8', errors='replace') as h:
        return h.read()


def _manifest_header(text, name):
    text = text.replace('\r', '').replace('\n ', '')
    m = re.search(r'^' + re.escape(name) + r':(.*)$', text, re.M)
    return m.group(1) if m else None


def _split_clauses(header):
    out, cur, quoted = [], '', False
    for c in header:
        if c == '"':
            quoted = not quoted
        if c == ',' and not quoted:
            out.append(cur)
            cur = ''
        else:
            cur += c
    out.append(cur)
    return [c.strip() for c in out if c.strip()]


def provided_by_repos(repos):
    ids = set()
    for repo in repos:
        for m in _files(repo, 'MANIFEST.MF'):
            bsn = _manifest_header(_read(m), 'Bundle-SymbolicName')
            if bsn:
                ids.add(bsn.split(';')[0].strip())
        for f in _files(repo, 'feature.xml'):
            m = re.search(r'<feature\b[^>]*?\sid="([^"]+)"', _read(f), re.S)
            if m:
                ids.add(m.group(1) + '.feature.group')
    return ids


def references(repo):
    """Yield (id, where) for every reference in the repository."""
    for f in _files(repo, 'feature.xml'):
        where = os.path.basename(os.path.dirname(f))
        for kind, body in re.findall(r'<(plugin|includes|import)\b([^>]*)>', _read(f), re.S):
            if kind == 'import':
                m = re.search(r'\b(plugin|feature)="([^"]+)"', body)
                if m:
                    yield m.group(2) + ('.feature.group' if m.group(1) == 'feature' else ''), where
            else:
                m = re.search(r'\bid="([^"]+)"', body)
                if m:
                    yield m.group(1) + ('.feature.group' if kind == 'includes' else ''), where
    for f in _files(repo, 'pom.xml'):
        where = os.path.basename(os.path.dirname(f)) + '/pom.xml'
        for typ, aid in re.findall(r'<type>(eclipse-plugin|eclipse-feature|p2-installable-unit)</type>\s*'
                                   r'<(?:artifactId|id)>([^<]+)<', _read(f)):
            yield aid.strip() + ('.feature.group' if typ == 'eclipse-feature' else ''), where
    for m in _files(repo, 'MANIFEST.MF'):
        header = _manifest_header(_read(m), 'Require-Bundle')
        if not header:
            continue
        where = os.path.basename(os.path.dirname(os.path.dirname(m))) + ' (Require-Bundle)'
        for clause in _split_clauses(header):
            if 'resolution:=optional' not in clause.replace(' ', ''):
                yield clause.split(';')[0].strip(), where


def main():
    if len(sys.argv) < 3:
        print(__doc__)
        return 2
    target, repos = sys.argv[1], sys.argv[2:]
    available = {u.get('id') for u in iter_units(target)}
    if len(available) < 100:
        print(f'ERROR: only {len(available)} units in {target}', file=sys.stderr)
        return 2
    available |= provided_by_repos(repos)
    missing = collections.defaultdict(set)
    for repo in repos:
        name = os.path.basename(os.path.abspath(repo))
        for ref, where in references(repo):
            if ref not in available:
                missing[ref].add(f'{name}:{where}')
    for ref in sorted(missing):
        print(f'{ref} <- {", ".join(sorted(missing[ref]))}')
    return 1 if missing else 0


if __name__ == '__main__':
    sys.exit(main())
