#!/usr/bin/env python3
"""List all installable units of a p2 repository (follows composite repositories).

usage: p2units.py <repository-url-or-directory>
output: one line per unit: "<id> <version>"
"""
import io
import lzma
import os
import sys
import urllib.parse
import urllib.request
import xml.etree.ElementTree as ET
import zipfile


def _get(url):
    try:
        if url.startswith('file:'):
            path = urllib.request.url2pathname(urllib.parse.urlparse(url).path)
            if os.path.exists(path):
                with open(path, 'rb') as f:
                    return f.read()
            return None
        with urllib.request.urlopen(url, timeout=120) as r:
            return r.read()
    except Exception:
        return None


def _load(base, kind):
    base = base.rstrip('/') + '/'
    for name, decode in [
        (f'{kind}.xml.xz', lzma.decompress),
        (f'{kind}.jar', lambda b: zipfile.ZipFile(io.BytesIO(b)).read(f'{kind}.xml')),
        (f'{kind}.xml', lambda b: b),
    ]:
        data = _get(base + name)
        if data and not data.lstrip().lower().startswith(b'<!doctype html'):
            try:
                return ET.fromstring(decode(data))
            except Exception:
                pass
    return None


def iter_units(repo, _seen=None):
    """Yield the <unit> elements of a p2 repository, following composites."""
    if not repo.startswith(('http:', 'https:', 'file:')):
        repo = 'file://' + os.path.abspath(repo)
    _seen = set() if _seen is None else _seen
    if repo in _seen:
        return
    _seen.add(repo)
    composite = _load(repo, 'compositeContent')
    if composite is not None:
        for child in composite.iter('child'):
            yield from iter_units(urllib.parse.urljoin(repo.rstrip('/') + '/', child.get('location')), _seen)
        return
    content = _load(repo, 'content')
    if content is None:
        raise IOError(f'cannot read p2 repository {repo}')
    yield from content.iter('unit')


if __name__ == '__main__':
    for unit in iter_units(sys.argv[1]):
        print(unit.get('id'), unit.get('version'))
