. "$PSScriptRoot\config.ps1"
. "$PSScriptRoot\common.ps1"

# 시작하자마자 폴더 확인
Ensure-Directory $global:KAKAO_PAGE_DIR

# 올바른 파일명으로 설정
$pyScript = Join-Path $PSScriptRoot "kakaopage_webtoon.py"

$code = @"
import os, time, sys, base64, urllib.parse, re, traceback
from playwright.sync_api import sync_playwright

#전역 변수 초기화
novel_title = None
episode_title = None

# 고정 폴더 설정
BASE_DOWNLOAD_DIR = sys.argv[5] if len(sys.argv) > 5 else os.path.join("Downloads", "Kakaopage_Webtoon")

def sanitize_filename(name):
    name = re.sub(r' - .*', '', name)
    name = name.replace('카카오페이지', '').strip()
    return re.sub(r'[\\/*?:"<>|]', '', name).strip()

def log_error(err):
    with open("error_log.txt", "a", encoding="utf-8") as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} - {err}\n{traceback.format_exc()}\n")

next_product_id = None

def intercept_response(response):
    # episode_title 전역 변수 추가
    global next_product_id, novel_title, episode_title

    if "api/v1/viewer/data" in response.url:
        try:
            data = response.json()

            # 1. 작품 전체 제목 추출
            if "series_item" in data:
                novel_title = sanitize_filename(data["series_item"].get("title", "Unknown_Webtoon"))
            
            # 2. 현재 화 제목 추출
            if "item" in data:
                episode_title = sanitize_filename(data["item"].get("title", "Unknown_Episode"))
                
            # 3. 다음 화 ID 추출
            if "next_item" in data:
                next_product_id = data["next_item"].get("product_id")
        except: pass
  
    if "textviewerContentMeta.json" in response.url:
        try:
            meta_data = response.json()
            raw_title = meta_data.get("contentMetaInfo", {}).get("title", "Kakao_Webtoon")
            novel_title = sanitize_filename(raw_title)
        except: pass

def download_task(url, count, headless):
    global next_product_id, novel_title
    with sync_playwright() as p:
        browser = p.chromium.launch_persistent_context(
            user_data_dir="KakaoPage_Session",
            headless=headless,
            channel="chrome",
            args=["--disable-infobars", "--disable-notifications"],
            ignore_default_args=["--enable-automation"]
        )
        current_url = url

# 수정된 download_task 함수 내부의 for i in range(int(count)): 루프 안쪽
        for i in range(int(count)):
            page = browser.new_page()
            next_product_id = None
            try:
                print(f">>> PROCESSING [{i+1}/{count}]: {current_url}")
                page.on("response", intercept_response)
                page.goto(current_url)
                page.wait_for_load_state("networkidle")

                # 1. 작품명 폴더 (BASE > 작품명)
                toon_dir = os.path.join(BASE_DOWNLOAD_DIR, novel_title or "Unknown_Webtoon")
                if not os.path.exists(toon_dir): os.makedirs(toon_dir)
        
                # 2. 화 제목 폴더 (BASE > 작품명 > 화 제목)
                # episode_title이 None이면 page.title()을 백업으로 사용
                safe_epi = episode_title if 'episode_title' in globals() and episode_title else sanitize_filename(page.title())
                save_path = os.path.join(toon_dir, safe_epi)        

                if not os.path.exists(save_path): os.makedirs(save_path)

                # 4. 페이지 스크롤
                for _ in range(10):
                    page.evaluate("window.scrollBy(0, 20000)")
                    time.sleep(1)

                # 5. 이미지 다운로드
                images = page.query_selector_all("img")
                count_img = 0
                for img in images:
                    src = img.get_attribute("src")
                    if src and ('sdownload/resource' in src or 'dn-img-page' in src):
                        try:
                            data = page.evaluate("(src) => fetch(src).then(r => r.blob()).then(b => new Promise(res => { let fr = new FileReader(); fr.onload = () => res(fr.result); fr.readAsDataURL(b); }))", src)
                            _, encoded = data.split(",", 1)
                            with open(os.path.join(save_path, f"page_{count_img:03d}.webp"), "wb") as f:
                                f.write(base64.b64decode(encoded))
                            count_img += 1
                        except: continue
                print(f" [OK] {count_img} images saved to {save_path}")
                
                if next_product_id: 
                    series_id = re.search(r'content/(\d+)', current_url).group(1)
                    current_url = f"https://page.kakao.com/content/{series_id}/viewer/{next_product_id}"
                else: break
            finally:
                page.close()
        browser.close()

if __name__ == "__main__":
    args = sys.argv
    mode = args[1] if len(args) > 1 else '0'
    url = args[2] if len(args) > 2 else ""
    count = args[3] if len(args) > 3 else "0"
    headless_str = args[4] if len(args) > 4 else "True"
    headless = (headless_str == 'True')
    
    if mode == '1': download_task(url, count, headless)
    elif mode == '2':
        with open("link.txt", "r", encoding="utf-8") as f:
            for line in f:
                if ',' in line:
                    u, c = line.strip().split(',')
                    download_task(u.strip(), c.strip(), headless)
    elif mode == '3':
        with sync_playwright() as p:
            context = p.chromium.launch_persistent_context(
                user_data_dir="KakaoPage_Session",
                headless=False,
                channel="chrome",
                args=["--disable-infobars", "--disable-notifications"],
                ignore_default_args=["--enable-automation"]
            )
            page = context.pages[0] if context.pages else context.new_page()
            page.goto("https://page.kakao.com/")
            try:
                context.wait_for_event("close")
            except:
                pass
"@

[System.IO.File]::WriteAllText($pyScript, $code, (New-Object System.Text.UTF8Encoding($false)))

$headless_mode = $args[0]

while($true) {
Write-Host "==============================================" -ForegroundColor Yellow
    Write-Host "         KAKAOPAGE WEBTOON DOWNLOADER         " -ForegroundColor Yellow
Write-Host "==============================================" -ForegroundColor Yellow
    Write-Host " 1. Single Webtoon Download"
    Write-Host " 2. Batch Download (link.txt: URL,Count)"
    Write-Host " 3. Test Browser"
    Write-Host " 4. Return to Main Menu"
Write-Host "==============================================" -ForegroundColor Yellow
    
    $choice = Read-Host " Select Option (1-4)"
    
    if ($choice -eq '4') { break }
    
    if ($choice -eq '1') {
        $url = Read-Host " Enter URL"
        $count = Read-Host " Enter Count"
        python "$pyScript" "1" "$url" "$count" "$headless_mode" "$global:KAKAO_PAGE_DIR"
    }
    elseif ($choice -eq '2') {
        if (Test-Path "link.txt") {
            python "$pyScript" "2" "" "" "$headless_mode" "$global:KAKAO_PAGE_DIR"
        } else {
            Write-Host " [!] link.txt file not found!"
        }
    } elseif ($choice -eq '3') {
        python "$pyScript" "3" "" "" "False"
    }
}