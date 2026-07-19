. "$PSScriptRoot\config.ps1"
. "$PSScriptRoot\common.ps1"

# 시작 시 폴더 생성 자동화
Ensure-Directory $global:KAKAO_TXT_DIR

$pyScript = Join-Path $PSScriptRoot "kakaopage_txt.py"

$code = @"
import sys, os, time, re, html, json, logging, traceback
from playwright.sync_api import sync_playwright

logging.basicConfig(level=logging.INFO, format='%(asctime)s - %(levelname)s - %(message)s', 
                    handlers=[logging.FileHandler("log.txt", encoding='utf-8', mode='a'), logging.StreamHandler(sys.stdout)])

BASE_DOWNLOAD_DIR = sys.argv[7] if len(sys.argv) > 7 else os.path.join("Downloads", "Kakaopage_Txt")
if not os.path.exists(BASE_DOWNLOAD_DIR): os.makedirs(BASE_DOWNLOAD_DIR)

novel_chunks = {}
novel_title = None
next_product_id = None

def sanitize_filename(name):
    clean_name = re.sub(r'\s*\d+.*', '', name)
    clean_name = clean_name.replace(' - 카카오페이지', '')
    return re.sub(r'[\\/*?:"<>|]', '', clean_name).strip()[:100]

def write_txt_file(file_path, text_blocks):
    if not file_path.lower().endswith('.txt'): file_path += '.txt'
    with open(file_path, 'w', encoding='utf-8') as f:
        for block in text_blocks:
            clean_text = re.sub(r'<[^>]+>', '', block)
            clean_text = clean_text.replace('&nbsp;', ' ').replace('&lt;', '<').replace('&gt;', '>')
            clean_text = re.sub(r'---.*---', '', clean_text)
            clean_text = clean_text.strip()
            if clean_text: f.write(clean_text + '\n\n')

def intercept_response(response):
    global novel_title, next_product_id
    if "api/v1/viewer/data" in response.url:
        try:
            viewer_info = response.json()
            next_item = viewer_info.get("next_item")
            if next_item: next_product_id = next_item.get("product_id")
        except: pass
    if "dn-img-page.kakao.com" in response.url and "filename=" in response.url and ".json" in response.url:
        try:
            if "textviewerContentMeta.json" in response.url:
                meta_data = response.json()
                raw_title = meta_data.get("contentMetaInfo", {}).get("title", "Kakao_Novel")
                novel_title = sanitize_filename(raw_title)
                return
            json_data = response.json()
            if "contentInfo" in json_data:
                c_info = json_data["contentInfo"]
                chap_id = c_info.get("chapterId", 0)
                cont_id = c_info.get("contentId", 0)
                p_list = c_info.get("paragraphList", [])
                extracted_paragraphs = []
                for p in p_list:
                    p_type = p.get("type", "")
                    if p_type == "BR":
                        extracted_paragraphs.append("")
                        continue
                    def deep_mine_node(node):
                        node_text = node.get("text", "")
                        chunks = []
                        if node_text:
                            cleaned_chunk = html.unescape(node_text)
                            chunks.append(cleaned_chunk.replace("<br/>", "\n").replace("<br>", "\n"))
                        if "childParagraphList" in node and node["childParagraphList"]:
                            for child in node["childParagraphList"]:
                                chunks.extend(deep_mine_node(child))
                        return chunks
                    paragraph_pieces = deep_mine_node(p)
                    full_line = "".join(paragraph_pieces).strip()
                    if full_line: extracted_paragraphs.append(full_line)
                    elif p_type == "P": extracted_paragraphs.append("")
                if extracted_paragraphs:
                    novel_chunks[(chap_id, cont_id)] = extracted_paragraphs
        except: pass

def run_download_process(choice, url, count, start_num, headless):
    global next_product_id, novel_title
    novel_title = None 
    series_id = re.search(r'content/(\d+)', url).group(1)
    start_prod_id = re.search(r'viewer/(\d+)', url).group(1)
    current_id = start_prod_id
    all_merged_text = []

    with sync_playwright() as p:
        browser = p.chromium.launch_persistent_context(
            user_data_dir="KakaoPage_Session",
            headless=headless,
            viewport={"width": 800, "height": 900},
            channel="chrome",
            args=["--disable-infobars", "--disable-notifications"],
            ignore_default_args=["--enable-automation"]
        )
        page = browser.new_page()
        page.on("response", intercept_response)
        page.goto(f"https://page.kakao.com/content/{series_id}/viewer/{start_prod_id}")
        time.sleep(5)
        
        if not novel_title: novel_title = sanitize_filename(page.title()) or "Unknown_Novel"
        target_dir = os.path.join(BASE_DOWNLOAD_DIR, novel_title)
        if not os.path.exists(target_dir): os.makedirs(target_dir)

        for i in range(int(count)):
            novel_chunks.clear()
            next_product_id = None
            page.goto(f"https://page.kakao.com/content/{series_id}/viewer/{current_id}")
            time.sleep(4)
            for _ in range(15):
                page.mouse.click(700, 450)
                time.sleep(0.3)
            time.sleep(1)
            
            if novel_chunks:
                sorted_keys = sorted(novel_chunks.keys())
                chapter_blocks = []
                for k in sorted_keys: chapter_blocks.extend(novel_chunks[k])
                
                if choice == '1': 
                    filename = f"{novel_title} {str(int(start_num) + i).zfill(3)}"
                    write_txt_file(os.path.join(target_dir, filename), chapter_blocks)
                else: all_merged_text.extend(chapter_blocks + ["\n"])
            
            if next_product_id: current_id = next_product_id
            else: break
            
        if choice == '2':
            end_num = int(start_num) + int(count) - 1
            merged_filename = f"{novel_title} {str(int(start_num)).zfill(3)}-{str(end_num).zfill(3)}"
            write_txt_file(os.path.join(target_dir, merged_filename), all_merged_text)
        browser.close()

if __name__ == "__main__":
    args = sys.argv
    mode = args[1] if len(args) > 1 else 'run'
    choice = args[2] if len(args) > 2 else '1'
    url = args[3] if len(args) > 3 else ""
    count = args[4] if len(args) > 4 else "0"
    start_num = args[5] if len(args) > 5 else "1"
    headless_str = args[6] if len(args) > 6 else "True"
    headless = (headless_str == 'True')
    
    if mode == 'run': run_download_process(choice, url, count, start_num, headless)
    elif mode == 'batch':
        with open("link.txt", "r", encoding='utf-8') as f:
            for line in f:
                if "," in line:
                    u, c, s = (line.strip().split(",") + ["1"])[:3]
                    run_download_process('1', u, c, s, headless)
    elif mode == 'test':
        with sync_playwright() as p:
            context = p.chromium.launch_persistent_context(
                user_data_dir="KakaoPage_Session", headless=False, channel="chrome",
                args=["--disable-infobars", "--disable-notifications"], ignore_default_args=["--enable-automation"]
            )
            page = context.pages[0] if context.pages else context.new_page()
            page.goto("https://page.kakao.com/")
            try: context.wait_for_event("close")
            except: pass
"@

[System.IO.File]::WriteAllText($pyScript, $code, (New-Object System.Text.UTF8Encoding($false)))

$headless = $args[0]

Write-Host "==============================================" -ForegroundColor Yellow
Write-Host "          KAKAOPAGE TXT DOWNLOADER            " -ForegroundColor Yellow
Write-Host "==============================================" -ForegroundColor Yellow
Write-Host " 1. Separate Download"
Write-Host " 2. Merge Download"
Write-Host " 3. Batch Download (link.txt)"
Write-Host " 4. Test Browser (Login)"
Write-Host " 5. Return to Main Menu"
Write-Host "==============================================" -ForegroundColor Yellow
while($true) {
    $choice = Read-Host "`n Select Option (1-5)"
    if ($choice -eq '5') { break }
    
switch ($choice) {
        "1" { 
            $url = Read-Host " URL"; $count = Read-Host " COUNT"; $start = Read-Host " START NUM"
            python "$pyScript" "run" "1" "$url" "$count" "$start" "$headless" "$global:KAKAO_TXT_DIR"
        }
        "2" { 
            $url = Read-Host " URL"; $count = Read-Host " COUNT"; $start = Read-Host " START NUM"
            python "$pyScript" "run" "2" "$url" "$count" "$start" "$headless" "$global:KAKAO_TXT_DIR"
        }
        "3" { 
            python "$pyScript" "batch" "" "" "" "" "$headless" "$global:KAKAO_TXT_DIR" 
        }
        "4" { 
            python "$pyScript" "test" "0" "" "" "" "$headless" 
        }
    }
    Write-Host "`n [Task Finished] Press Enter to continue..."
}