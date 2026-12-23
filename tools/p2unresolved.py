#!/usr/bin/env python3
"""List the bundles of a p2 repository whose mandatory requirements nothing in the same repository satisfies.

usage: p2unresolved.py <repository-url-or-directory>
output: one line per bundle: "<id> <version>: <namespace>:<name> <range>, ..."; exit code 0 in any case

Checks the non-optional java.package (Import-Package) and osgi.bundle (Require-Bundle) requirements of every
non-source bundle against the capabilities of all units in the repository (incl. a.jre.javase for JRE packages).
Platform filters are ignored. A bundle listed here cannot be resolved by a consumer that needs it - e.g.
org.eclipse.swt.svg without JSVG broke every build using p2 UI (2026-12-21). Bundles that are only members of an
included feature and that nobody uses are harmless.
"""
import re
import sys

from p2units import iter_units


def _v(s):
    parts = (s.split('.') + ['0', '0', '0'])[:4]
    nums = []
    for x in parts[:3]:
        try:
            nums.append(int(x))
        except ValueError:
            nums.append(0)
    return tuple(nums) + (parts[3],)


def _in_range(version, rng):
    if rng in (None, '0.0.0'):
        return True
    m = re.match(r'([\[(])([^,]+),([^\])]+)([\])])', rng)
    if not m:
        return _v(version) >= _v(rng)
    lo, hi, x = _v(m.group(2)), _v(m.group(3)), _v(version)
    return (x >= lo if m.group(1) == '[' else x > lo) and (x <= hi if m.group(4) == ']' else x < hi)


def unresolved(units):
    """units: <unit> elements -> list of (id, version, [missing requirement strings])"""
    units = list(units)
    provided = {}
    for u in units:
        for p in u.iter('provided'):
            provided.setdefault((p.get('namespace'), p.get('name')), []).append(p.get('version'))
    result = []
    for u in units:
        uid = u.get('id')
        if uid.endswith('.source') or uid.endswith('.feature.group') or uid.endswith('.feature.jar'):
            continue
        missing = []
        for r in u.iter('required'):
            ns = r.get('namespace')
            if ns not in ('java.package', 'osgi.bundle') or r.get('optional') == 'true':
                continue
            if not any(_in_range(v, r.get('range')) for v in provided.get((ns, r.get('name')), [])):
                missing.append(f"{ns}:{r.get('name')} {r.get('range')}")
        if missing:
            result.append((uid, u.get('version'), missing))
    return sorted(result)


if __name__ == '__main__':
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    for uid, ver, missing in unresolved(iter_units(sys.argv[1])):
        print(f"{uid} {ver}: {', '.join(missing)}")
