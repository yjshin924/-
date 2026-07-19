import os
import re
import sys
import uuid
import zipfile
import shutil
import tempfile
from pathlib import Path, PurePosixPath
import xml.etree.ElementTree as ET
from html import escape

NS_CONTAINER = {'c': 'urn:oasis:names:tc:opendocument:xmlns:container'}
NS_OPF = {'opf': 'http://www.idpf.org/2007/opf', 'dc': 'http://purl.org/dc/elements/1.1/'}


def natural_key(text):
    return [int(x) if x.isdigit() else x.lower() for x in re.split(r'(\d+)', text)]


def episode_key(path):
    name = path.stem
    patterns = [r'(\d+)\s*??, r'episode\s*(\d+)', r'ep\.?\s*(\d+)', r'(\d+)']
    for pattern in patterns:
        m = re.search(pattern, name, re.I)
        if m:
            return (0, int(m.group(1)), natural_key(name))
    return (1, 10**9, natural_key(name))


def sanitize_filename(name):
    name = re.sub(r'[\\/:*?"<>|]', '', name).strip().rstrip('.')
    return name or 'EPUB_?⑸낯'


def common_title(paths):
    names = []
    for p in paths:
        s = re.sub(r'\s*\d+\s*??*$', '', p.stem).strip()
        s = re.sub(r'\s*(episode|ep\.?)[ _-]*\d+.*$', '', s, flags=re.I).strip()
        names.append(s)
    if names and all(x == names[0] for x in names):
        return names[0]
    prefix = os.path.commonprefix(names).strip(' _-')
    return prefix or paths[0].stem


def read_epub_info(epub_path):
    zf = zipfile.ZipFile(epub_path, 'r')
    container = ET.fromstring(zf.read('META-INF/container.xml'))
    rootfile = container.find('.//c:rootfile', NS_CONTAINER)
    if rootfile is None:
        raise ValueError('container.xml?먯꽌 OPF 寃쎈줈瑜?李얠? 紐삵뻽?듬땲??')
    opf_path = rootfile.attrib['full-path']
    opf_dir = str(PurePosixPath(opf_path).parent)
    if opf_dir == '.':
        opf_dir = ''
    opf_root = ET.fromstring(zf.read(opf_path))

    title_node = opf_root.find('.//dc:title', NS_OPF)
    book_title = title_node.text.strip() if title_node is not None and title_node.text else epub_path.stem

    manifest = {}
    for item in opf_root.findall('.//opf:manifest/opf:item', NS_OPF):
        manifest[item.attrib.get('id', '')] = {
            'href': item.attrib.get('href', ''),
            'media_type': item.attrib.get('media-type', 'application/octet-stream'),
            'properties': item.attrib.get('properties', '')
        }

    spine_ids = [x.attrib.get('idref') for x in opf_root.findall('.//opf:spine/opf:itemref', NS_OPF)]
    spine_items = [manifest[x] for x in spine_ids if x in manifest]

    cover_item = None
    for item in manifest.values():
        href_low = item['href'].lower()
        props = item['properties'].lower()
        if 'cover-image' in props or ('cover' in href_low and item['media_type'].startswith('image/')):
            cover_item = item
            break

    if cover_item is None:
        meta_cover = opf_root.find(".//opf:metadata/opf:meta[@name='cover']", NS_OPF)
        if meta_cover is not None:
            cover_item = manifest.get(meta_cover.attrib.get('content', ''))

    return zf, opf_path, opf_dir, manifest, spine_items, cover_item, book_title


def join_posix(base, href):
    return str(PurePosixPath(base) / href) if base else href


def rewrite_refs(text, prefix):
    # 媛??먮낯 EPUB???곷?寃쎈줈媛 ?⑸낯 ?덉쓽 ?섏쐞 ?대뜑瑜?怨꾩냽 媛由ы궎?꾨줉 蹂댁〈?⑸땲??
    # 臾몄꽌? ?먯썝??媛숈? ?섏쐞 ?대뜑???④퍡 蹂듭궗?섎?濡??쇰컲 ?곷?寃쎈줈???섏젙?섏? ?딆뒿?덈떎.
    return text


def media_type_for(path):
    ext = Path(path).suffix.lower()
    return {
        '.xhtml': 'application/xhtml+xml', '.html': 'application/xhtml+xml', '.htm': 'application/xhtml+xml',
        '.css': 'text/css', '.jpg': 'image/jpeg', '.jpeg': 'image/jpeg', '.png': 'image/png',
        '.gif': 'image/gif', '.svg': 'image/svg+xml', '.webp': 'image/webp',
        '.ttf': 'font/ttf', '.otf': 'font/otf', '.woff': 'font/woff', '.woff2': 'font/woff2'
    }.get(ext, 'application/octet-stream')


def chapter_label(filename, fallback):
    stem = Path(filename).stem
    m = re.search(r'(\d+)\s*??, stem)
    return f'{m.group(1)}?? if m else fallback


def merge_epubs(epubs, output_path, merged_title, include_cover=True):
    work = Path(tempfile.mkdtemp(prefix='epub_merge_'))
    try:
        (work / 'META-INF').mkdir(parents=True)
        (work / 'OEBPS').mkdir(parents=True)
        (work / 'mimetype').write_text('application/epub+zip', encoding='ascii')
        (work / 'META-INF' / 'container.xml').write_text(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n'
            '  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>\n'
            '</container>', encoding='utf-8')

        manifest_entries = []
        spine_entries = []
        nav_points = []
        copied_paths = set()
        cover_href = None

        for index, epub_path in enumerate(epubs, 1):
            zf, opf_path, opf_dir, manifest, spine_items, cover_item, source_title = read_epub_info(epub_path)
            prefix = f'book_{index:04d}'
            dest_root = work / 'OEBPS' / prefix
            dest_root.mkdir(parents=True, exist_ok=True)

            # OPF/NCX/container/mimetype瑜??쒖쇅???ㅼ젣 肄섑뀗痢좊? ?먮옒 ?곷?援ъ“ 洹몃?濡?蹂듭궗
            for name in zf.namelist():
                if name.endswith('/'):
                    continue
                if name in ('mimetype', 'META-INF/container.xml', opf_path):
                    continue
                if name.lower().endswith(('.opf', '.ncx')):
                    continue
                if opf_dir:
                    base_prefix = opf_dir.rstrip('/') + '/'
                    if not name.startswith(base_prefix):
                        continue
                    rel = name[len(base_prefix):]
                else:
                    rel = name
                if not rel:
                    continue
                dest = dest_root / Path(*PurePosixPath(rel).parts)
                dest.parent.mkdir(parents=True, exist_ok=True)
                data = zf.read(name)
                dest.write_bytes(data)
                out_href = f'{prefix}/{rel}'
                copied_paths.add(out_href)

            # 泥?EPUB???쒖?瑜??⑸낯 ?쒖?濡??ъ슜
            if index == 1 and include_cover and cover_item:
                src_name = join_posix(opf_dir, cover_item['href'])
                try:
                    cover_bytes = zf.read(src_name)
                    ext = Path(cover_item['href']).suffix.lower() or '.jpg'
                    cover_href = 'cover' + ext
                    (work / 'OEBPS' / cover_href).write_bytes(cover_bytes)
                    copied_paths.add(cover_href)
                except KeyError:
                    cover_href = None

            # 媛?EPUB??spine 臾몄꽌瑜??⑸낯 spine???쒖꽌?濡?異붽?
            chapter_no = 0
            for item in spine_items:
                chapter_no += 1
                rel = item['href']
                merged_href = f'{prefix}/{rel}'
                if merged_href not in copied_paths:
                    continue
                item_id = f'doc_{index:04d}_{chapter_no:03d}'
                manifest_entries.append((item_id, merged_href, item['media_type'] or media_type_for(rel), ''))
                spine_entries.append(item_id)
                label = chapter_label(epub_path.name, source_title)
                if len(spine_items) > 1:
                    label += f' ({chapter_no})'
                nav_points.append((label, merged_href))
            zf.close()

        # 蹂듭궗???섎㉧吏 ?대?吏/CSS/?고듃 ?깆쓣 manifest???깅줉
        registered = {href for _, href, _, _ in manifest_entries}
        asset_count = 0
        for href in sorted(copied_paths):
            if href in registered or href == cover_href:
                continue
            asset_count += 1
            manifest_entries.append((f'asset_{asset_count:05d}', href, media_type_for(href), ''))

        if cover_href:
            manifest_entries.append(('cover-image', cover_href, media_type_for(cover_href), 'cover-image'))
            cover_xhtml = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml"><head><title>?쒖?</title><style>html,body{margin:0;padding:0;text-align:center;}img{max-width:100%;max-height:100vh;}</style></head><body><div><img src="%s" alt="?쒖?"/></div></body></html>''' % escape(cover_href)
            (work / 'OEBPS' / 'cover.xhtml').write_text(cover_xhtml, encoding='utf-8')
            manifest_entries.append(('cover-page', 'cover.xhtml', 'application/xhtml+xml', ''))
            spine_entries.insert(0, 'cover-page')

        # EPUB3 nav
        nav_li = '\n'.join(f'<li><a href="{escape(href)}">{escape(label)}</a></li>' for label, href in nav_points)
        nav_xhtml = f'''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops"><head><title>紐⑹감</title></head><body><nav epub:type="toc" id="toc"><h1>紐⑹감</h1><ol>{nav_li}</ol></nav></body></html>'''
        (work / 'OEBPS' / 'nav.xhtml').write_text(nav_xhtml, encoding='utf-8')
        manifest_entries.append(('nav', 'nav.xhtml', 'application/xhtml+xml', 'nav'))

        # EPUB2 ?명솚 NCX
        navmap = []
        for i, (label, href) in enumerate(nav_points, 1):
            navmap.append(f'<navPoint id="navPoint-{i}" playOrder="{i}"><navLabel><text>{escape(label)}</text></navLabel><content src="{escape(href)}"/></navPoint>')
        ncx = f'''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1"><head><meta name="dtb:uid" content="urn:uuid:{uuid.uuid4()}"/></head><docTitle><text>{escape(merged_title)}</text></docTitle><navMap>{''.join(navmap)}</navMap></ncx>'''
        (work / 'OEBPS' / 'toc.ncx').write_text(ncx, encoding='utf-8')
        manifest_entries.append(('ncx', 'toc.ncx', 'application/x-dtbncx+xml', ''))

        uid = str(uuid.uuid4())
        manifest_xml = []
        for item_id, href, mtype, props in manifest_entries:
            prop_xml = f' properties="{props}"' if props else ''
            manifest_xml.append(f'<item id="{item_id}" href="{escape(href)}" media-type="{mtype}"{prop_xml}/>')
        spine_xml = ''.join(f'<itemref idref="{x}"/>' for x in spine_entries)
        cover_meta = '<meta name="cover" content="cover-image"/>' if cover_href else ''
        opf = f'''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="BookId" version="3.0"><metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="BookId">urn:uuid:{uid}</dc:identifier><dc:title>{escape(merged_title)}</dc:title><dc:language>ko</dc:language>{cover_meta}<meta property="dcterms:modified">2026-07-19T00:00:00Z</meta></metadata><manifest>{''.join(manifest_xml)}</manifest><spine toc="ncx">{spine_xml}</spine></package>'''
        (work / 'OEBPS' / 'content.opf').write_text(opf, encoding='utf-8')

        output_path.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(output_path, 'w') as out:
            out.write(work / 'mimetype', 'mimetype', compress_type=zipfile.ZIP_STORED)
            for file in sorted(work.rglob('*')):
                if file.is_file() and file.name != 'mimetype':
                    out.write(file, file.relative_to(work).as_posix(), compress_type=zipfile.ZIP_DEFLATED)
    finally:
        shutil.rmtree(work, ignore_errors=True)


def main():
    print('==================================================')
    print(' EPUB MERGE')
    print('==================================================')
    default_dir = Path(sys.argv[1]) if len(sys.argv) > 1 and sys.argv[1] else Path.cwd()
    raw = input(f' EPUB folder path\n (Enter = {default_dir}): ').strip().strip('"')
    folder = Path(raw) if raw else default_dir
    if not folder.exists() or not folder.is_dir():
        print(f' [ERROR] Folder not found: {folder}')
        input(' Press Enter to return...')
        return

    epubs = [p for p in folder.glob('*.epub') if '?⑸낯' not in p.stem and '_merged' not in p.stem.lower()]
    epubs.sort(key=episode_key)
    if len(epubs) < 2:
        print(' [ERROR] At least two EPUB files are required.')
        input(' Press Enter to return...')
        return

    print('\n Files to merge:')
    for i, p in enumerate(epubs, 1):
        print(f'  {i:03d}. {p.name}')

    confirm = input(f'\n Merge all {len(epubs)} files? (Y/N): ').strip().lower()
    if confirm not in ('y', 'yes', '??):
        print(' Cancelled.')
        input(' Press Enter to return...')
        return

    default_title = common_title(epubs)
    title = input(f' Merged book title (Enter = {default_title}): ').strip() or default_title
    cover_answer = input(' Use the first EPUB cover? (Y/N, Enter = Y): ').strip().lower()
    include_cover = cover_answer not in ('n', 'no', '??)

    first_num = episode_key(epubs[0])[1]
    last_num = episode_key(epubs[-1])[1]
    if first_num < 10**9 and last_num < 10**9:
        default_filename = f'{title} {first_num}-{last_num}???⑸낯.epub'
    else:
        default_filename = f'{title} ?⑸낯.epub'
    out_name = input(f' Output filename (Enter = {default_filename}): ').strip() or default_filename
    if not out_name.lower().endswith('.epub'):
        out_name += '.epub'
    output_path = folder / sanitize_filename(Path(out_name).stem)
    output_path = output_path.with_suffix('.epub')

    if output_path.exists():
        overwrite = input(f' File already exists. Overwrite? (Y/N): ').strip().lower()
        if overwrite not in ('y', 'yes', '??):
            print(' Cancelled.')
            input(' Press Enter to return...')
            return

    try:
        print('\n [INFO] Merging EPUB files...')
        merge_epubs(epubs, output_path, title, include_cover)
        print(f' [OK] Merge completed: {output_path}')
    except Exception as e:
        print(f' [ERROR] Merge failed: {e}')
    input('\n Press Enter to return to the main menu...')


if __name__ == '__main__':
    main()