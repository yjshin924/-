# 설정 파일 불러오기
. "$PSScriptRoot\config.ps1"
. "$PSScriptRoot\common.ps1"

$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::InputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

$currentDir = $PSScriptRoot
$pyScript = Join-Path $currentDir "kakaopage_epub.py"

# 1. 세션 폴더 이름 Kakaopage_Session 고정
$sessionFolder = Join-Path $currentDir "Kakaopage_Session"

# 3. 다운로드 경로 Downloads\Kakaopage_Epub 고정
$BASE_DOWNLOAD_DIR = $global:KAKAO_EPUB_DIR
if (-not (Test-Path $BASE_DOWNLOAD_DIR)) { New-Item -ItemType Directory -Path $BASE_DOWNLOAD_DIR -Force | Out-Null }

# 매니저로부터 전달받은 headless 인자 (True = Hidden, False = Visible)
$headless_mode = if ($args.Count -gt 0) { $args[0] } else { "True" }

$code = @"
import sys
import os
import time
import json
import re
import html
import zipfile
import hashlib
from urllib.parse import urlparse
from datetime import datetime
from playwright.sync_api import sync_playwright

# 2. 파워쉘에서 인자 전달받음 (1:mode, 2:session_dir, 3:url, 4:count, 5:headless)
session_dir = sys.argv[2]
output_root = r'$BASE_DOWNLOAD_DIR'
# 인자가 5개 이상일 때만 sys.argv[5]를 읽고, 아니면 False(Visible)를 기본값으로 사용
headless = (sys.argv[5] == 'True') if len(sys.argv) > 5 else False
# 6번째 인자: EPUB 표지 포함 여부 (True/False)
include_cover = (sys.argv[6] == 'True') if len(sys.argv) > 6 else True

novel_chunks = {}
novel_images = {}
novel_title = "Kakao_Novel_Book"
cover_url = None
cover_data = None
cover_ext = None
next_product_id = None
current_output_dir = output_root
debug_events = []
current_chapter_url = None
current_packet_dir = None
packet_index = 0

def debug_log(message):
    stamp = datetime.now().strftime("%H:%M:%S")
    line = f"[{stamp}] {message}"
    debug_events.append(line)
    print(" [DEBUG] " + message)


def save_debug_log(series_id, product_id):
    try:
        debug_dir = os.path.join(output_root, "_debug")
        os.makedirs(debug_dir, exist_ok=True)
        stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
        path = os.path.join(debug_dir, f"kakaopage_epub_{series_id}_{product_id}_{stamp}.log")
        with open(path, "w", encoding="utf-8") as f:
            f.write("\n".join(debug_events))
        print(f" [INFO] Debug log saved: {path}")
    except Exception as e:
        print(f" [WARN] Debug log save failed: {e}")


def summarize_json(data):
    if isinstance(data, dict):
        return "dict keys=" + ", ".join(list(data.keys())[:30])
    if isinstance(data, list):
        return f"list length={len(data)}"
    return type(data).__name__

SENSITIVE_KEYS = (
    "token", "authorization", "cookie", "session", "credential", "password",
    "accesskey", "access_key", "secret", "refresh", "jwt", "signature"
)

def redact_sensitive(value):
    if isinstance(value, dict):
        cleaned = {}
        for key, item in value.items():
            lowered = str(key).lower().replace("-", "_")
            if any(term in lowered for term in SENSITIVE_KEYS):
                cleaned[key] = "[REDACTED]"
            else:
                cleaned[key] = redact_sensitive(item)
        return cleaned
    if isinstance(value, list):
        return [redact_sensitive(item) for item in value]
    return value

def packet_filename(url, index):
    parsed = urlparse(url)
    path = (parsed.netloc + parsed.path).strip("/") or "response"
    safe = re.sub(r"[^A-Za-z0-9._-]+", "_", path)[:120]
    digest = hashlib.sha1(url.encode("utf-8", errors="ignore")).hexdigest()[:10]
    return f"{index:04d}_{safe}_{digest}.json"

def save_json_packet(response, data):
    global packet_index
    if not current_packet_dir:
        return
    try:
        packet_index += 1
        payload = {
            "captured_at": datetime.now().isoformat(timespec="seconds"),
            "status": response.status,
            "url": response.url,
            "content_type": response.headers.get("content-type", ""),
            "data": redact_sensitive(data),
        }
        path = os.path.join(current_packet_dir, packet_filename(response.url, packet_index))
        with open(path, "w", encoding="utf-8") as f:
            json.dump(payload, f, ensure_ascii=False, indent=2)
        debug_log(f"JSON saved: {os.path.basename(path)} | {summarize_json(data)}")
    except Exception as e:
        debug_log(f"JSON save failed: {e}")

def find_cover_url(data):
    """카카오 응답 데이터에서 작품 표지로 보이는 이미지 주소를 찾음."""
    preferred_keys = (
        "coverimage", "cover_image", "coverurl", "cover_url", "cover",
        "thumbnailurl", "thumbnail_url", "thumbnail", "mainimage", "main_image"
    )

    def walk(node):
        if isinstance(node, dict):
            for key, value in node.items():
                normalized = re.sub(r'[^a-z0-9_]', '', str(key).lower())
                if any(token in normalized for token in preferred_keys):
                    if isinstance(value, str) and value.startswith(("http://", "https://")):
                        return value
                    if isinstance(value, dict):
                        for sub_key in ("url", "src", "imageUrl", "image_url", "originUrl", "origin_url"):
                            sub_value = value.get(sub_key)
                            if isinstance(sub_value, str) and sub_value.startswith(("http://", "https://")):
                                return sub_value
            for value in node.values():
                found = walk(value)
                if found:
                    return found
        elif isinstance(node, list):
            for value in node:
                found = walk(value)
                if found:
                    return found
        return None

    return walk(data)

def download_cover(page, url):
    """브라우저 로그인 세션을 그대로 사용해 표지 이미지를 다운로드함."""
    if not url:
        return None, None
    try:
        response = page.request.get(url, timeout=30000)
        if not response.ok:
            return None, None
        data = response.body()
        if data.startswith(b'\x89PNG\r\n\x1a\n'):
            return data, ".png"
        if data.startswith(b'\xff\xd8'):
            return data, ".jpg"
        if data.startswith(b'RIFF') and b'WEBP' in data[:16]:
            return data, ".webp"
        content_type = response.headers.get("content-type", "").lower()
        if "png" in content_type:
            return data, ".png"
        if "webp" in content_type:
            return data, ".webp"
        if "jpeg" in content_type or "jpg" in content_type:
            return data, ".jpg"
    except:
        pass
    return None, None


def find_cover_from_series_page(context, series_id):
    """작품 상세 페이지의 메타태그와 세로형 이미지에서 표지를 찾음."""
    cover_page = None
    try:
        cover_page = context.new_page()
        cover_page.goto(f"https://page.kakao.com/content/{series_id}", wait_until="domcontentloaded", timeout=60000)
        time.sleep(4)

        # 1순위: 작품 상세 페이지가 제공하는 대표 이미지 메타태그
        selectors = [
            'meta[property="og:image"]',
            'meta[name="twitter:image"]',
            'meta[property="twitter:image"]',
            'link[rel="image_src"]'
        ]
        for selector in selectors:
            node = cover_page.query_selector(selector)
            if node:
                value = node.get_attribute("content") or node.get_attribute("href")
                if value and value.startswith(("http://", "https://")):
                    data, ext = download_cover(cover_page, value)
                    if data and ext:
                        return data, ext

        # 2순위: 화면에 표시된 이미지 중 표지에 가까운 세로형 큰 이미지 선택
        candidates = cover_page.evaluate("""
            () => Array.from(document.images).map((img, index) => ({
                index,
                src: img.currentSrc || img.src || '',
                width: img.naturalWidth || img.width || 0,
                height: img.naturalHeight || img.height || 0,
                alt: img.alt || ''
            })).filter(x => x.src.startsWith('http'))
        """)

        ranked = []
        for item in candidates:
            width = int(item.get("width") or 0)
            height = int(item.get("height") or 0)
            src = item.get("src") or ""
            alt = (item.get("alt") or "").lower()
            if width < 180 or height < 240:
                continue
            if height <= width:
                continue
            lowered = src.lower()
            if any(word in lowered for word in ("icon", "logo", "avatar", "profile", "badge")):
                continue
            ratio = height / max(width, 1)
            # 일반적인 웹소설 표지 비율(세로형)에 가까울수록 높은 점수
            ratio_score = max(0, 3.0 - abs(ratio - 1.45))
            area_score = min((width * height) / 500000, 3.0)
            alt_score = 1.0 if any(word in alt for word in ("표지", "cover", "작품")) else 0.0
            ranked.append((ratio_score + area_score + alt_score, src))

        for _, src in sorted(ranked, reverse=True):
            data, ext = download_cover(cover_page, src)
            if data and ext:
                return data, ext
    except Exception as e:
        print(f" [WARN] Cover lookup failed: {e}")
    finally:
        if cover_page:
            try:
                cover_page.close()
            except:
                pass
    return None, None

def intercept_response(response):
    global novel_title, cover_url, next_product_id, novel_images, current_output_dir

    url_lower = response.url.lower()
    content_type = response.headers.get("content-type", "").lower()
    interesting = any(token in url_lower for token in ("viewer", "content", "paragraph", "textviewer", ".json", "purchase", "ticket", "rental", "api/"))
    is_json = "json" in content_type or response.url.lower().endswith(".json")
    if interesting or is_json or response.status >= 400:
        debug_log(f"HTTP {response.status} | {content_type or 'unknown'} | {response.url}")

    # 진단용: 모든 JSON 응답을 별도 파일로 저장한다.
    # 인증 토큰, 쿠키처럼 민감할 수 있는 필드는 저장 전에 마스킹한다.
    if is_json and response.status == 200:
        try:
            packet_data = response.json()
            save_json_packet(response, packet_data)
        except Exception as e:
            debug_log(f"JSON parse skipped: {response.url} | {e}")
    
    if "api/v1/viewer/data" in response.url:
        try:
            viewer_info = response.json()
            if not cover_url:
                cover_url = find_cover_url(viewer_info)
            next_item = viewer_info.get("next_item")
            if next_item: next_product_id = next_item.get("product_id")
            else: next_product_id = None
        except Exception as e:
            debug_log(f"viewer/data parse failed: {e}")

    is_kage_server = "dn-img-page.kakao.com" in response.url
    is_image_payload = "image" in response.headers.get("content-type", "").lower()
    
    if (is_kage_server or is_image_payload) and current_output_dir:
        try:
            if response.status == 200:
                img_data = response.body()
                is_genuine_png = img_data.startswith(b'\x89PNG\r\n\x1a\n')
                is_genuine_jpg = img_data.startswith(b'\xff\xd8')
                
                if is_genuine_png or is_genuine_jpg:
                    kid_match = re.search(r'kid=([^&]+)', response.url)
                    if kid_match:
                        kid = kid_match.group(1)
                        ext = ".png" if is_genuine_png else ".jpg"
                        novel_images[kid] = (img_data, ext)
        except: pass

    if "dn-img-page.kakao.com" in response.url and "filename=" in response.url and ".json" in response.url:
        try:
            if "textviewerContentMeta.json" in response.url:
                meta_data = response.json()
                if not cover_url:
                    cover_url = find_cover_url(meta_data)
                novel_title = meta_data.get("contentMetaInfo", {}).get("title", "Kakao_Novel_Book")
                novel_title = re.sub(r'[\x5c/:\*\?"<>\|]', '', novel_title)
                return

            json_data = response.json()
            debug_log(f"JSON payload: {summarize_json(json_data)}")
            if "contentInfo" in json_data:
                c_info = json_data["contentInfo"]
                chap_id = c_info.get("chapterId", 0)
                cont_id = c_info.get("contentId", 0)
                p_list = c_info.get("paragraphList", [])
                
                extracted_paragraphs = []
                for p in p_list:
                    p_type = p.get("type", "")
                    p_attr = p.get("attributes", {}) or {}
                    p_style = p_attr.get("style", "")
                    p_class = p_attr.get("class", "") or ""
                    
                    is_center = "text-align: center" in p_style or "center" in p_style or "t4" in p_class
                    is_border_box = "t4" in p_class or "box" in p_class or "border" in p_style
                    
                    if p_type == "BR":
                        extracted_paragraphs.append("<p>&nbsp;</p>")
                        continue
                    
                    p_img_node = p.get("image")
                    if p_img_node and "src" in p_img_node:
                        extracted_paragraphs.append(f'IMAGE_REF_MARKER:{p_img_node.get("id")}')
                    
                    def deep_mine_node(node, parent_inherited_italic=False):
                        node_text = node.get("text", "")
                        node_type = node.get("type", "")
                        node_attr = node.get("attributes", {}) or {}
                        node_class = node_attr.get("class", "") or ""
                        
                        is_italic = parent_inherited_italic or "i" in node_class
                        chunks = []
                        
                        if node_text:
                            cleaned_chunk = html.unescape(node_text)
                            cleaned_chunk = cleaned_chunk.replace("<br/>", "\n").replace("<br>", "\n")
                            cleaned_chunk = cleaned_chunk.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")
                            
                            if cleaned_chunk or cleaned_chunk.strip():
                                is_red = "rmarked" in node_class or "red" in node_class or "marked" in node_class
                                is_blue = "bmarked" in node_class or "blue" in node_class
                                is_strike = "del" in node_class or "dels" in node_class or "reddel" in node_class
                                is_gray = "op0" in node_class or "sh" in node_class or "marked" in node_class
                                is_bold = "fb" in node_class or "b" in node_class
                                
                                classes = []
                                if is_red: classes.append("novel-red")
                                elif is_blue: classes.append("novel-blue")
                                elif is_gray: classes.append("novel-gray")
                                
                                if is_strike: classes.append("novel-strike")
                                if is_bold: classes.append("novel-bold")
                                
                                text_payload = cleaned_chunk
                                if classes:
                                    class_str = " ".join(classes)
                                    text_payload = f'<span class="{class_str}">{text_payload}</span>'
                                    
                                if is_italic:
                                    text_payload = f'<i>{text_payload}</i>'
                                    
                                chunks.append(text_payload)
                        
                        if "childParagraphList" in node and node["childParagraphList"]:
                            for child in node["childParagraphList"]:
                                child_type = child.get("type") or ""
                                child_attr = child.get("attributes") or {}
                                child_class = child_attr.get("class") or ""
                                
                                if child_type == "BR" or "br" in child_class:
                                    chunks.append("<br/>")
                                else:
                                    chunks.extend(deep_mine_node(child, is_italic))
                                    
                        return chunks

                    paragraph_pieces = deep_mine_node(p)
                    full_line_html = "".join(paragraph_pieces).strip()
                    
                    if "IMAGE_REF_MARKER" in full_line_html:
                        extracted_paragraphs.append(full_line_html)
                    elif full_line_html:
                        if is_border_box:
                            extracted_paragraphs.append(f'<div class="terminal-box">{full_line_html}</div>')
                        elif is_center:
                            extracted_paragraphs.append(f'<p class="center-text"><b>{full_line_html}</b></p>')
                        else:
                            extracted_paragraphs.append(f'<p class="normal-p">{full_line_html}</p>')
                    elif p_type == "P":
                        extracted_paragraphs.append("<p>&nbsp;</p>")
                
                if extracted_paragraphs:
                    novel_chunks[(chap_id, cont_id)] = extracted_paragraphs
                    debug_log(f"본문 추출 성공: chapterId={chap_id}, contentId={cont_id}, blocks={len(extracted_paragraphs)}")
                else:
                    debug_log(f"contentInfo는 있으나 paragraphList에서 본문을 추출하지 못함: chapterId={chap_id}, contentId={cont_id}, paragraphs={len(p_list)}")
            else:
                debug_log("JSON에 contentInfo 키가 없음")
        except Exception as e:
            debug_log(f"본문 JSON 처리 실패: {e}")

def build_genuine_epub(title, output_dir, text_blocks, images_map, book_cover_data=None, book_cover_ext=None):
    epub_name = f"{title}.epub"
    epub_path = os.path.join(output_dir, epub_name)
    
    final_html_lines = []
    manifest_items = []
    img_idx = 0
    saved_images = {}

    cover_manifest = ""
    cover_meta = ""
    cover_spine = ""
    cover_guide = ""
    cover_html = None
    cover_filename = None

    if book_cover_data and book_cover_ext:
        cover_filename = f"cover{book_cover_ext}"
        cover_media_type = "image/png" if book_cover_ext == ".png" else ("image/webp" if book_cover_ext == ".webp" else "image/jpeg")
        cover_manifest = f'''
    <item id="cover-image" href="{cover_filename}" media-type="{cover_media_type}"/>
    <item id="cover-page" href="cover.html" media-type="application/xhtml+xml"/>'''
        cover_meta = '\n    <meta name="cover" content="cover-image"/>'
        cover_spine = '<itemref idref="cover-page" linear="yes"/>'
        cover_guide = '\n  <guide><reference type="cover" title="Cover" href="cover.html"/></guide>'
        cover_html = f'''<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head><title>Cover</title><link rel="stylesheet" href="Style0001.css" type="text/css"/></head>
<body class="cover-body"><div class="cover-wrap"><img src="{cover_filename}" alt="cover" class="cover-image"/></div></body>
</html>'''
    
    for block in text_blocks:
        match = re.search(r'IMAGE_REF_MARKER:(\d+)', block)
        if match:
            try:
                kid_id = match.group(1)
                matched_key = None
                for stored_kid in images_map.keys():
                    if kid_id in stored_kid or stored_kid in kid_id:
                        matched_key = stored_kid
                        break
                
                if matched_key:
                    img_idx += 1
                    _, ext = images_map[matched_key]
                    internal_img_name = f"img_{img_idx}{ext}"
                    saved_images[matched_key] = internal_img_name
                    
                    final_html_lines.append(f'<p style="text-align: center; margin: 1.5em 0;"><img src="{internal_img_name}" style="max-width: 100%; height: auto;" /></p>')
                    manifest_items.append(f'<item id="img_{img_idx}" href="{internal_img_name}" media-type="image/{"png" if "png" in ext else "jpeg"}"/>')
                continue
            except: pass
        final_html_lines.append(block)

    html_content = f"""<?xml version="1.0" encoding="utf-8"?>
<!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
<html xmlns="http://www.w3.org/1999/xhtml">
<head>
<title>{title}</title>
<link rel="stylesheet" href="Style0001.css" type="text/css"/>
</head>
<body>
<h2 class="book-title">{title}</h2>
"""
    for line in final_html_lines:
        html_content += line + "\n"
    html_content += "</body>\n</html>"
    
    css_content = """body { font-family: "Malgun Gothic", sans-serif; line-height: 1.9; padding: 5%; color: #222222; }
p { margin-bottom: 0.9em; text-align: justify; min-height: 1em; }
.normal-p { text-indent: 0.5em; margin: 0.8em 0; }
.center-text { text-align: center; margin: 0.8em 0; }
.book-title { text-align: center; margin-bottom: 2em; border-bottom: 2px solid #ddd; padding-bottom: 0.5em; }
i { font-style: italic !important; }
b { font-weight: bold !important; }
.novel-red { color: #d32f2f !important; font-weight: bold; }
.novel-blue { color: #0d47a1 !important; font-weight: bold; }
.novel-gray { color: #7a7a7d !important; font-style: italic; }
.novel-bold { font-weight: bold !important; }
.novel-strike { text-decoration: line-through !important; text-decoration-thickness: 2px !important; }
.cover-body { margin: 0; padding: 0; text-align: center; }
.cover-wrap { margin: 0 auto; padding: 0; text-align: center; }
.cover-image { max-width: 100%; max-height: 100%; height: auto; display: inline-block; }
.terminal-box { border: 2px solid #444444 !important; padding: 25px !important; margin: 22px auto !important; max-width: 85% !important; text-align: center !important; background-color: #fcfcfc !important; font-family: sans-serif !important; line-height: 2.2 !important; word-break: break-all !important; }
"""

    try:
        with zipfile.ZipFile(epub_path, 'w', zipfile.ZIP_DEFLATED) as archive:
            archive.writestr('mimetype', 'application/epub+zip', compress_type=zipfile.ZIP_STORED)
            archive.writestr('META-INF/container.xml', """<?xml version="1.0"?>
<container version="1.0" xmlns="urn:oasis:tc:opendocument:xmlns:container">
  <rootfiles><rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/></rootfiles>
</container>""")
            manifest_str = "\n".join(manifest_items)
            archive.writestr('OEBPS/content.opf', f"""<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://www.idpf.org/2007/opf" unique-identifier="bookid" version="2.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>{title}</dc:title><dc:language>ko</dc:language>{cover_meta}</metadata>
  <manifest>
    <item id="chapter" href="chapter.html" media-type="application/xhtml+xml"/>
    <item id="style" href="Style0001.css" media-type="text/css"/>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    {manifest_str}{cover_manifest}
  </manifest>
  <spine toc="ncx">{cover_spine}<itemref idref="chapter"/></spine>{cover_guide}
</package>""")
            archive.writestr('OEBPS/toc.ncx', f"""<?xml version="1.0" encoding="utf-8"?>
<ncx xmlns="http://www.idpf.org/2007/opf" version="2005-1">
  <navMap><navPoint id="np" playOrder="1"><navLabel><text>{title}</text></navLabel><content src="chapter.html"/></navPoint></navMap>
</ncx>""")
            if cover_html and cover_filename:
                archive.writestr('OEBPS/cover.html', cover_html)
                archive.writestr(f'OEBPS/{cover_filename}', book_cover_data)
            archive.writestr('OEBPS/chapter.html', html_content)
            archive.writestr('OEBPS/Style0001.css', css_content)
            for stored_kid, img_filename in saved_images.items():
                binary_data, _ = images_map[stored_kid]
                archive.writestr(f'OEBPS/{img_filename}', binary_data)
        return True
    except Exception as e:
        return False

def parse_url(url):
    series_match = re.search(r'content/(\d+)', url)
    product_match = re.search(r'viewer/(\d+)', url)
    return (series_match.group(1) if series_match else None, product_match.group(1) if product_match else None)

if __name__ == "__main__":
    mode = sys.argv[1]
    if mode == 'download':
        series_id, product_id = parse_url(sys.argv[3])
        if series_id and product_id:
            try: max_chapters = int(sys.argv[4])
            except: max_chapters = 1
            with sync_playwright() as p:
                context = p.chromium.launch_persistent_context(
                    user_data_dir=sys.argv[2], headless=headless,
                    viewport={"width": 800, "height": 900},
                    user_agent="Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36"
                )
                page = context.new_page()
                page.on("response", intercept_response)

                # 사용자가 표지 포함을 선택한 경우에만 작품 상세 페이지에서 표지를 확보함.
                # 표지 미포함을 선택하면 표지 검색·다운로드 과정을 건너뜀.
                if include_cover and not cover_data:
                    cover_data, cover_ext = find_cover_from_series_page(context, series_id)
                    if cover_data:
                        print(" [OK] Cover image found.")
                    else:
                        print(" [WARN] Cover image was not found.")
                elif not include_cover:
                    print(" [INFO] Cover image will not be included.")

                current_product_id = product_id
                downloaded_count = 0
                while current_product_id and downloaded_count < max_chapters:
                    downloaded_count += 1
                    novel_chunks.clear()
                    novel_images.clear()
                    next_product_id = None
                    debug_events.clear()
                    packet_index = 0
                    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
                    current_packet_dir = os.path.join(output_root, "_debug", f"packets_{series_id}_{current_product_id}_{stamp}")
                    os.makedirs(current_packet_dir, exist_ok=True)
                    target_route = f"https://page.kakao.com/content/{series_id}/viewer/{current_product_id}"
                    debug_log(f"회차 접속 시작: {target_route}")
                    debug_log(f"JSON packet folder: {current_packet_dir}")
                    try:
                        page.goto(target_route, wait_until="domcontentloaded", timeout=60000)
                    except Exception as e:
                        debug_log(f"페이지 이동 실패: {e}")

                    # 페이지가 실제로 본문을 요청할 시간을 충분히 주고,
                    # 가벼운 스크롤/키 입력으로 정상적인 화면 렌더링을 유도한다.
                    wait_seconds = 60
                    for elapsed in range(wait_seconds):
                        try:
                            if elapsed in (3, 8, 15, 25, 40):
                                page.mouse.move(400, 450)
                                page.mouse.wheel(0, 700)
                            if elapsed in (12, 30, 48):
                                page.keyboard.press("PageDown")
                        except Exception as e:
                            debug_log(f"화면 상호작용 실패: {e}")
                        if novel_chunks:
                            debug_log(f"본문 감지 후 대기 종료: {elapsed + 1}초")
                            break
                        time.sleep(1)
                    try:
                        body_text = page.locator("body").inner_text(timeout=5000)
                        body_preview = " ".join(body_text.split())[:500]
                        debug_log(f"현재 페이지 URL: {page.url}")
                        debug_log(f"화면 텍스트 미리보기: {body_preview}")
                    except Exception as e:
                        debug_log(f"화면 텍스트 확인 실패: {e}")
                    if include_cover and cover_url and not cover_data:
                        cover_data, cover_ext = download_cover(page, cover_url)
                    if novel_chunks:
                        sorted_keys = sorted(novel_chunks.keys())
                        final_book_blocks = []
                        for key in sorted_keys:
                            final_book_blocks.extend(novel_chunks[key])
                        debug_log(f"EPUB 생성 직전: blocks={len(final_book_blocks)}, images={len(novel_images)}")
                        epub_ok = build_genuine_epub(novel_title, current_output_dir, final_book_blocks, novel_images, cover_data if include_cover else None, cover_ext if include_cover else None)
                        if epub_ok:
                            print(f" [OK] EPUB saved: {novel_title}.epub")
                        else:
                            print(" [ERROR] EPUB creation failed.")
                    else:
                        print(" [ERROR] 본문 데이터를 찾지 못했습니다. 완료 처리하지 않습니다.")
                        print(" [INFO] 프로그램 브라우저에서 로그인 상태와 해당 회차의 실제 열람 가능 여부를 확인하세요.")
                        print(" [INFO] 무료 회차와 다른 응답 구조이거나, 로그인/열람 권한이 요청에 적용되지 않았을 수 있습니다.")
                        save_debug_log(series_id, current_product_id)
                        print(f" [INFO] JSON response folder: {current_packet_dir}")
                    if downloaded_count >= max_chapters or not next_product_id:
                        break
                    current_product_id = next_product_id
                    time.sleep(3.5)
                context.close()
    elif mode == 'account':
        with sync_playwright() as p:
            context = p.chromium.launch_persistent_context(
                user_data_dir=sys.argv[2], headless=False,
                args=["--disable-infobars", "--disable-notifications"],
                ignore_default_args=["--enable-automation"]
            )
            page = context.pages[0] if context.pages else context.new_page()
            page.goto("https://page.kakao.com/", wait_until="domcontentloaded", timeout=60000)
            print("\n [ACCOUNT CHANGE MODE]")
            print(" 1. Opened KakaoPage in a separate browser window.")
            print(" 2. Log out from the current account and log in with the account you want to use.")
            print(" 3. After login is complete and the KakaoPage main screen appears, return here.")
            input("\n Press Enter here to save the login session and close the browser... ")
            context.close()
            print(" [OK] Login session saved.")
"@

[System.IO.File]::WriteAllText($pyScript, $code, (New-Object System.Text.UTF8Encoding($false)))

$headless = $headless_mode
$running = $true
while ($running) {
Write-Host "==============================================" -ForegroundColor Yellow
    Write-Host "          KAKAOPAGE EPUB DOWNLOADER           " -ForegroundColor Yellow
Write-Host "==============================================" -ForegroundColor Yellow
    Write-Host " 1. Epub Download"
    Write-Host " 2. Merge Download (X)"
    Write-Host " 3. Change KakaoPage Account / Login"
    Write-Host " 4. Return to Main Menu"
Write-Host "==============================================" -ForegroundColor Yellow

    $choice = Read-Host "`n Select Option (1-4)"

    if ($choice -eq '4') {
        $running = $false
    } elseif ($choice -eq '1') {
        $url = Read-Host " URL"
        $count = Read-Host " Count"

        Write-Host "`n Add cover image to EPUB?" -ForegroundColor Cyan
        Write-Host " 1. Yes"
        Write-Host " 2. No"
        do {
            $coverChoice = Read-Host " Select Option (1-2)"
            if ($coverChoice -ne '1' -and $coverChoice -ne '2') {
                Write-Host " [!] Please enter 1 or 2." -ForegroundColor Yellow
            }
        } while ($coverChoice -ne '1' -and $coverChoice -ne '2')

        $includeCover = if ($coverChoice -eq '1') { "True" } else { "False" }

        # headless 상태를 5번째 인자, 표지 포함 여부를 6번째 인자로 전달
        python "$pyScript" "download" "$sessionFolder" "$url" "$count" "$headless" "$includeCover"
    } elseif ($choice -eq '2') {
        Write-Host "`n [!] Not ready." -ForegroundColor Yellow
        Start-Sleep -Seconds 2
    } elseif ($choice -eq '3') {
        python "$pyScript" "account" "$sessionFolder" "none" "0" "False"
    }
}