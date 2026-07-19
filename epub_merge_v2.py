from __future__ import annotations

import os
import re
import shutil
import sys
import tempfile
import uuid
import zipfile
from datetime import datetime, timezone
from html import escape
from pathlib import Path, PurePosixPath
import xml.etree.ElementTree as ET

CONTAINER_NS = {"c": "urn:oasis:names:tc:opendocument:xmlns:container"}
CONTAINER_NS_ALT = {"c": "urn:oasis:tc:opendocument:xmlns:container"}
OPF_NS = {
    "opf": "http://www.idpf.org/2007/opf",
    "dc": "http://purl.org/dc/elements/1.1/",
}


def natural_key(text: str) -> list[object]:
    return [int(part) if part.isdigit() else part.lower() for part in re.split(r"(\d+)", text)]


def episode_number(path: Path) -> int | None:
    name = path.stem
    patterns = (
        r"(\d+)\s*화",
        r"episode\s*(\d+)",
        r"ep\.?\s*(\d+)",
        r"(\d+)",
    )
    for pattern in patterns:
        match = re.search(pattern, name, flags=re.IGNORECASE)
        if match:
            return int(match.group(1))
    return None


def episode_key(path: Path) -> tuple[object, ...]:
    number = episode_number(path)
    if number is None:
        return (1, 10**12, natural_key(path.name))
    return (0, number, natural_key(path.name))


def sanitize_filename(name: str) -> str:
    cleaned = re.sub(r'[\\/:*?"<>|]', "", name).strip().rstrip(".")
    return cleaned or "EPUB_합본"


def common_title(paths: list[Path]) -> str:
    names: list[str] = []
    for path in paths:
        name = re.sub(r"\s*\d+\s*화.*$", "", path.stem).strip()
        name = re.sub(r"\s*(episode|ep\.?)\s*[_-]*\d+.*$", "", name, flags=re.IGNORECASE).strip()
        names.append(name)

    if names and all(name == names[0] for name in names):
        return names[0]

    prefix = os.path.commonprefix(names).strip(" _-")
    return prefix or paths[0].stem


def join_posix(base: str, href: str) -> str:
    return str(PurePosixPath(base) / href) if base else href


def media_type_for(path: str) -> str:
    return {
        ".xhtml": "application/xhtml+xml",
        ".html": "application/xhtml+xml",
        ".htm": "application/xhtml+xml",
        ".css": "text/css",
        ".jpg": "image/jpeg",
        ".jpeg": "image/jpeg",
        ".png": "image/png",
        ".gif": "image/gif",
        ".svg": "image/svg+xml",
        ".webp": "image/webp",
        ".ttf": "font/ttf",
        ".otf": "font/otf",
        ".woff": "font/woff",
        ".woff2": "font/woff2",
        ".js": "text/javascript",
        ".mp3": "audio/mpeg",
        ".mp4": "video/mp4",
    }.get(Path(path).suffix.lower(), "application/octet-stream")


def read_epub_info(epub_path: Path) -> dict[str, object]:
    archive = zipfile.ZipFile(epub_path, "r")
    try:
        container_root = ET.fromstring(archive.read("META-INF/container.xml"))
        rootfile = container_root.find(".//c:rootfile", CONTAINER_NS)
        if rootfile is None:
            rootfile = container_root.find(".//c:rootfile", CONTAINER_NS_ALT)
        if rootfile is None:
            rootfile = next((node for node in container_root.iter() if node.tag.split("}")[-1] == "rootfile"), None)
        if rootfile is None or not rootfile.attrib.get("full-path"):
            raise ValueError("container.xml에서 OPF 경로를 찾지 못했습니다.")

        opf_path = rootfile.attrib["full-path"]
        opf_dir_obj = PurePosixPath(opf_path).parent
        opf_dir = "" if str(opf_dir_obj) == "." else str(opf_dir_obj)
        opf_root = ET.fromstring(archive.read(opf_path))

        title_node = opf_root.find(".//dc:title", OPF_NS)
        title = title_node.text.strip() if title_node is not None and title_node.text else epub_path.stem

        creator_node = opf_root.find(".//dc:creator", OPF_NS)
        creator = creator_node.text.strip() if creator_node is not None and creator_node.text else ""

        manifest: dict[str, dict[str, str]] = {}
        for item in opf_root.findall(".//opf:manifest/opf:item", OPF_NS):
            item_id = item.attrib.get("id", "")
            if not item_id:
                continue
            manifest[item_id] = {
                "href": item.attrib.get("href", ""),
                "media_type": item.attrib.get("media-type", "application/octet-stream"),
                "properties": item.attrib.get("properties", ""),
            }

        spine_items: list[dict[str, str]] = []
        for itemref in opf_root.findall(".//opf:spine/opf:itemref", OPF_NS):
            item = manifest.get(itemref.attrib.get("idref", ""))
            if item and item.get("href"):
                spine_items.append(item)

        cover_item = None
        for item in manifest.values():
            href_lower = item["href"].lower()
            props_lower = item["properties"].lower()
            if "cover-image" in props_lower or (
                "cover" in href_lower and item["media_type"].startswith("image/")
            ):
                cover_item = item
                break

        if cover_item is None:
            meta_cover = opf_root.find(".//opf:metadata/opf:meta[@name='cover']", OPF_NS)
            if meta_cover is not None:
                cover_item = manifest.get(meta_cover.attrib.get("content", ""))

        return {
            "archive": archive,
            "opf_path": opf_path,
            "opf_dir": opf_dir,
            "manifest": manifest,
            "spine_items": spine_items,
            "cover_item": cover_item,
            "title": title,
            "creator": creator,
        }
    except Exception:
        archive.close()
        raise


def chapter_label(epub_path: Path, fallback: str) -> str:
    number = episode_number(epub_path)
    return f"{number}화" if number is not None else fallback


def merge_epubs(epubs: list[Path], output_path: Path, title: str, include_cover: bool) -> None:
    work = Path(tempfile.mkdtemp(prefix="epub_merge_"))
    try:
        meta_inf = work / "META-INF"
        oebps = work / "OEBPS"
        meta_inf.mkdir(parents=True)
        oebps.mkdir(parents=True)

        (work / "mimetype").write_text("application/epub+zip", encoding="ascii")
        (meta_inf / "container.xml").write_text(
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">\n'
            '  <rootfiles>\n'
            '    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>\n'
            '  </rootfiles>\n'
            '</container>\n',
            encoding="utf-8",
        )

        manifest_entries: list[tuple[str, str, str, str]] = []
        spine_entries: list[str] = []
        nav_points: list[tuple[str, str]] = []
        copied_paths: set[str] = set()
        cover_href: str | None = None
        creator = ""

        for book_index, epub_path in enumerate(epubs, 1):
            info = read_epub_info(epub_path)
            archive = info["archive"]
            assert isinstance(archive, zipfile.ZipFile)
            try:
                opf_path = str(info["opf_path"])
                opf_dir = str(info["opf_dir"])
                spine_items = info["spine_items"]
                assert isinstance(spine_items, list)
                source_title = str(info["title"])
                if not creator and info["creator"]:
                    creator = str(info["creator"])

                prefix = f"book_{book_index:04d}"
                destination_root = oebps / prefix
                destination_root.mkdir(parents=True, exist_ok=True)

                for member_name in archive.namelist():
                    if member_name.endswith("/"):
                        continue
                    if member_name in {"mimetype", "META-INF/container.xml", opf_path}:
                        continue
                    if member_name.lower().endswith((".opf", ".ncx")):
                        continue

                    if opf_dir:
                        base_prefix = opf_dir.rstrip("/") + "/"
                        if not member_name.startswith(base_prefix):
                            continue
                        relative_name = member_name[len(base_prefix):]
                    else:
                        relative_name = member_name

                    if not relative_name:
                        continue

                    destination = destination_root / Path(*PurePosixPath(relative_name).parts)
                    destination.parent.mkdir(parents=True, exist_ok=True)
                    destination.write_bytes(archive.read(member_name))
                    copied_paths.add(f"{prefix}/{relative_name}")

                cover_item = info["cover_item"]
                if book_index == 1 and include_cover and isinstance(cover_item, dict):
                    source_cover = join_posix(opf_dir, cover_item.get("href", ""))
                    if source_cover:
                        try:
                            cover_bytes = archive.read(source_cover)
                            extension = Path(cover_item.get("href", "")).suffix.lower() or ".jpg"
                            cover_href = f"cover{extension}"
                            (oebps / cover_href).write_bytes(cover_bytes)
                            copied_paths.add(cover_href)
                        except KeyError:
                            cover_href = None

                for chapter_index, item in enumerate(spine_items, 1):
                    if not isinstance(item, dict):
                        continue
                    relative_href = item.get("href", "")
                    merged_href = f"{prefix}/{relative_href}"
                    if not relative_href or merged_href not in copied_paths:
                        continue

                    item_id = f"doc_{book_index:04d}_{chapter_index:03d}"
                    manifest_entries.append(
                        (
                            item_id,
                            merged_href,
                            item.get("media_type") or media_type_for(relative_href),
                            "",
                        )
                    )
                    spine_entries.append(item_id)

                    label = chapter_label(epub_path, source_title)
                    if len(spine_items) > 1:
                        label = f"{label} ({chapter_index})"
                    nav_points.append((label, merged_href))
            finally:
                archive.close()

        registered = {href for _, href, _, _ in manifest_entries}
        asset_index = 0
        for href in sorted(copied_paths):
            if href in registered or href == cover_href:
                continue
            asset_index += 1
            manifest_entries.append((f"asset_{asset_index:05d}", href, media_type_for(href), ""))

        if cover_href:
            manifest_entries.append(("cover-image", cover_href, media_type_for(cover_href), "cover-image"))
            cover_page = (
                '<?xml version="1.0" encoding="UTF-8"?>\n'
                '<html xmlns="http://www.w3.org/1999/xhtml">'
                '<head><title>표지</title>'
                '<style>html,body{margin:0;padding:0;text-align:center;}img{max-width:100%;max-height:100vh;}</style>'
                '</head><body><div>'
                f'<img src="{escape(cover_href)}" alt="표지"/>'
                '</div></body></html>'
            )
            (oebps / "cover.xhtml").write_text(cover_page, encoding="utf-8")
            manifest_entries.append(("cover-page", "cover.xhtml", "application/xhtml+xml", ""))
            spine_entries.insert(0, "cover-page")

        nav_items = "\n".join(
            f'<li><a href="{escape(href)}">{escape(label)}</a></li>' for label, href in nav_points
        )
        nav_page = (
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">'
            '<head><title>목차</title></head><body>'
            f'<nav epub:type="toc" id="toc"><h1>목차</h1><ol>{nav_items}</ol></nav>'
            '</body></html>'
        )
        (oebps / "nav.xhtml").write_text(nav_page, encoding="utf-8")
        manifest_entries.append(("nav", "nav.xhtml", "application/xhtml+xml", "nav"))

        ncx_uuid = str(uuid.uuid4())
        nav_map = "".join(
            f'<navPoint id="navPoint-{index}" playOrder="{index}">'
            f'<navLabel><text>{escape(label)}</text></navLabel>'
            f'<content src="{escape(href)}"/></navPoint>'
            for index, (label, href) in enumerate(nav_points, 1)
        )
        ncx = (
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">'
            f'<head><meta name="dtb:uid" content="urn:uuid:{ncx_uuid}"/></head>'
            f'<docTitle><text>{escape(title)}</text></docTitle><navMap>{nav_map}</navMap></ncx>'
        )
        (oebps / "toc.ncx").write_text(ncx, encoding="utf-8")
        manifest_entries.append(("ncx", "toc.ncx", "application/x-dtbncx+xml", ""))

        book_uuid = str(uuid.uuid4())
        manifest_xml = "".join(
            f'<item id="{item_id}" href="{escape(href)}" media-type="{media_type}"'
            + (f' properties="{properties}"' if properties else "")
            + "/>"
            for item_id, href, media_type, properties in manifest_entries
        )
        spine_xml = "".join(f'<itemref idref="{item_id}"/>' for item_id in spine_entries)
        cover_meta = '<meta name="cover" content="cover-image"/>' if cover_href else ""
        creator_xml = f"<dc:creator>{escape(creator)}</dc:creator>" if creator else ""
        modified = datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")

        opf = (
            '<?xml version="1.0" encoding="UTF-8"?>\n'
            '<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="BookId" version="3.0">'
            '<metadata xmlns:dc="http://purl.org/dc/elements/1.1/">'
            f'<dc:identifier id="BookId">urn:uuid:{book_uuid}</dc:identifier>'
            f'<dc:title>{escape(title)}</dc:title>{creator_xml}<dc:language>ko</dc:language>'
            f'{cover_meta}<meta property="dcterms:modified">{modified}</meta>'
            f'</metadata><manifest>{manifest_xml}</manifest>'
            f'<spine toc="ncx">{spine_xml}</spine></package>'
        )
        (oebps / "content.opf").write_text(opf, encoding="utf-8")

        output_path.parent.mkdir(parents=True, exist_ok=True)
        with zipfile.ZipFile(output_path, "w") as output_archive:
            output_archive.write(work / "mimetype", "mimetype", compress_type=zipfile.ZIP_STORED)
            for file_path in sorted(work.rglob("*")):
                if file_path.is_file() and file_path.name != "mimetype":
                    output_archive.write(
                        file_path,
                        file_path.relative_to(work).as_posix(),
                        compress_type=zipfile.ZIP_DEFLATED,
                    )
    finally:
        shutil.rmtree(work, ignore_errors=True)


def pause() -> None:
    try:
        input("\n Press Enter to return to the main menu...")
    except EOFError:
        pass


def main() -> int:
    print("==================================================")
    print(" EPUB MERGE")
    print("==================================================")

    folder = Path(sys.argv[1]).expanduser() if len(sys.argv) > 1 else Path.cwd()
    folder = folder.resolve()

    if not folder.exists() or not folder.is_dir():
        print(f" [ERROR] Folder not found: {folder}")
        pause()
        return 1

    epubs = [
        path
        for path in folder.glob("*.epub")
        if "합본" not in path.stem and "_merged" not in path.stem.lower()
    ]
    epubs.sort(key=episode_key)

    if len(epubs) < 2:
        print(" [ERROR] At least two EPUB files are required in the selected folder.")
        pause()
        return 1

    print(f" Selected folder: {folder}")
    print("\n Files to merge:")
    for index, path in enumerate(epubs, 1):
        print(f"  {index:03d}. {path.name}")

    answer = input(f"\n Merge all {len(epubs)} files? (Y/N): ").strip().lower()
    if answer not in {"y", "yes", "ㅛ"}:
        print(" Cancelled.")
        pause()
        return 0

    default_title = common_title(epubs)
    title = input(f" Merged book title (Enter = {default_title}): ").strip() or default_title
    cover_answer = input(" Use the first EPUB cover? (Y/N, Enter = Y): ").strip().lower()
    include_cover = cover_answer not in {"n", "no", "ㅜ"}

    first_number = episode_number(epubs[0])
    last_number = episode_number(epubs[-1])
    if first_number is not None and last_number is not None:
        default_filename = f"{title} {first_number}-{last_number}화 합본.epub"
    else:
        default_filename = f"{title} 합본.epub"

    output_name = input(f" Output filename (Enter = {default_filename}): ").strip() or default_filename
    if not output_name.lower().endswith(".epub"):
        output_name += ".epub"
    output_path = folder / f"{sanitize_filename(Path(output_name).stem)}.epub"

    if output_path.exists():
        overwrite = input(" File already exists. Overwrite? (Y/N): ").strip().lower()
        if overwrite not in {"y", "yes", "ㅛ"}:
            print(" Cancelled.")
            pause()
            return 0

    try:
        print("\n [INFO] Merging EPUB files...")
        merge_epubs(epubs, output_path, title, include_cover)
        print(f" [OK] Merge completed: {output_path}")
        return_code = 0
    except (OSError, ValueError, KeyError, zipfile.BadZipFile, ET.ParseError) as error:
        print(f" [ERROR] Merge failed: {error}")
        return_code = 1
    except Exception as error:
        print(f" [ERROR] Unexpected error: {error}")
        return_code = 1

    pause()
    return return_code


if __name__ == "__main__":
    raise SystemExit(main())
