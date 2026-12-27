#!/usr/bin/env python3
"""Bundle resized, same-origin Pokemon artwork and stamp the offline app version."""
from concurrent.futures import ThreadPoolExecutor, as_completed
from pathlib import Path
from urllib.request import Request, urlopen
from urllib.error import HTTPError
from PIL import Image
from io import BytesIO
import csv
import hashlib
import json
import re
import time

ROOT = Path(__file__).resolve().parent.parent
SITE = ROOT / 'docs'
ART = SITE / 'art'
TOTAL = 1025
BASE = 'https://raw.githubusercontent.com/PokeAPI/sprites/master/sprites/pokemon/other/'
SPECIES = 'https://raw.githubusercontent.com/PokeAPI/pokeapi/master/data/v2/csv/pokemon_species_names.csv'


def download(url, retries=4):
    for attempt in range(retries):
        try:
            request = Request(url, headers={'User-Agent': 'PocketDex-family-collection-build/1.0'})
            with urlopen(request, timeout=35) as response:
                return response.read()
        except HTTPError as exc:
            if exc.code == 404 or attempt == retries - 1:
                raise
            time.sleep(min(30, 2 ** (attempt + 1)))
        except (OSError, TimeoutError):
            if attempt == retries - 1:
                raise
            time.sleep(min(30, 2 ** (attempt + 1)))


def canonical_names():
    # English is language ID 9 in PokeAPI. Retain the exact fixed National Dex range.
    data = download(SPECIES).decode('utf-8-sig')
    entries = {}
    for row in csv.DictReader(data.splitlines()):
        n = int(row['pokemon_species_id'])
        if int(row['local_language_id']) == 9 and 1 <= n <= TOTAL:
            entries[n] = row['name']
    if set(entries) != set(range(1, TOTAL+1)):
        raise RuntimeError('PokeAPI CSV did not supply all 1,025 English names.')
    names = [entries[i] for i in range(1, TOTAL+1)]
    old = json.loads((SITE/'dex.js').read_text(encoding='utf-8').split('=',1)[1].strip().rstrip(';'))
    if len(old) != TOTAL:
        raise RuntimeError('Bundled name list has incorrect length.')
    differences = [(i+1,a,b) for i,(a,b) in enumerate(zip(old,names)) if a!=b]
    print(f'Verified {TOTAL} names against PokeAPI; {len(differences)} name differences.', flush=True)
    for entry in differences:
        print(entry, flush=True)
    (SITE/'dex.js').write_text('const DEX_NAMES = '+json.dumps(names,ensure_ascii=False,separators=(',',':'))+';\n',encoding='utf-8')


def valid_webp(path):
    if not path.is_file():
        return False
    try:
        with Image.open(path) as im:
            assert im.format == 'WEBP' and 0 < im.width <= 256 and 0 < im.height <= 256
            im.verify()
        return True
    except Exception:
        return False


def build_image(n):
    out = ART / f'{n}.webp'
    if valid_webp(out):
        return n
    last = None
    for folder in ['official-artwork', 'home']:
        try:
            raw = download(f'{BASE}{folder}/{n}.png')
            with Image.open(BytesIO(raw)) as source:
                im = source.convert('RGBA')
                im.thumbnail((256, 256), Image.Resampling.LANCZOS)
                temp = ART / f'{n}.tmp'
                im.save(temp, format='WEBP', quality=83, method=5)
                temp.replace(out)
            if not valid_webp(out):
                raise RuntimeError('Invalid output image')
            return n
        except Exception as exc:
            last = exc
    raise RuntimeError(f'Could not retrieve artwork for #{n}: {last}')


def stamp():
    # A changed source or artwork configuration triggers a new service-worker shell.
    sw = SITE / 'sw.js'
    template = re.sub(r"const VERSION = '[^']*';", "const VERSION = 'BUILD';", sw.read_text(encoding='utf-8'), count=1)
    digest = hashlib.sha256(template.encode())
    for file in sorted(p for p in SITE.iterdir() if p.is_file() and p.name!='sw.js'):
        digest.update(file.name.encode()); digest.update(file.read_bytes())
    version = digest.hexdigest()[:16]
    sw.write_text(template.replace("'BUILD'", repr(version),1),encoding='utf-8')
    return version


def main():
    canonical_names()
    ART.mkdir(exist_ok=True)
    errors = []
    with ThreadPoolExecutor(max_workers=8) as pool:
        futures = {pool.submit(build_image,n):n for n in range(1,TOTAL+1)}
        for count,future in enumerate(as_completed(futures),1):
            try: future.result()
            except Exception as exc:
                errors.append(str(exc)); print(exc,flush=True)
            if count % 50 == 0 or count == TOTAL:
                print(f'Artwork processed: {count}/{TOTAL}', flush=True)
    if errors:
        raise RuntimeError(f'{len(errors)} artwork downloads failed. Re-run the workflow to retry. No partial site was published.')
    for n in range(1,TOTAL+1):
        if not valid_webp(ART/f'{n}.webp'):
            raise RuntimeError(f'Missing or invalid artwork #{n}')
    size = sum((ART/f'{n}.webp').stat().st_size for n in range(1,TOTAL+1))
    (SITE/'art-config.js').write_text('const LOCAL_ART = true;\n',encoding='utf-8')
    print(f'Bundled {TOTAL} images ({size/1024**2:.1f} MiB). Shell version: {stamp()}',flush=True)

if __name__ == '__main__':
    main()
