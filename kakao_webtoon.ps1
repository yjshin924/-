# 설정 파일 불러오기
. "$PSScriptRoot\config.ps1"
. "$PSScriptRoot\common.ps1"

# 올바른 파일명으로 설정
$pyScript = Join-Path $PSScriptRoot "kakao_webtoon.py"

$code = @"
import os, time, sys, base64, urllib.parse, re, traceback
from playwright.sync_api import sync_playwright

novel_title = None
episode_title = None
next_episode_url = None

def sanitize_filename(name):
    return re.sub(r'[\\/:*?"<>|]', '_', name)

BASE_DOWNLOAD_DIR = r'$global:KAKAO_DIR'

def log_error(err):
    with open("error_log.txt", "a", encoding="utf-8") as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} - {err}\n{traceback.format_exc()}\n")

def download_task(url, episode_count, is_headless):
    global novel_title, episode_title, next_episode_url
    current_url = url
    
    try:
        url_parts = url.split('/')
        novel_title = sanitize_filename(urllib.parse.unquote(url_parts[4].split('-')[0]))
    except:
        novel_title = "Unknown_Webtoon"

    with sync_playwright() as p:
        context = p.chromium.launch_persistent_context(
            user_data_dir="Kakao_Session",
            headless=is_headless, 
            channel="chrome", 
            args=["--disable-infobars", "--disable-notifications"], 
            ignore_default_args=["--enable-automation"]
        )
        
        for i in range(int(episode_count)):
            episode_title = None
            page = context.new_page()
            
            print(f">>> PROCESSING: {current_url}")
            page.goto(current_url)
            
            time.sleep(5) # 페이지 로딩 대기
            
            # 버튼 클릭을 통해 다음 화 이동 준비
            print(f" [DEBUG] Looking for 'next' button...")
            try:
                page.click('button:has(img[alt="next"])')
                page.wait_for_load_state("networkidle")
                next_episode_url = page.url
                print(f" [DEBUG] Clicked next button. New URL: {next_episode_url}")
            except Exception as e:
                print(f" [!] Could not click next button: {e}")
                next_episode_url = None
            
            toon_dir = os.path.join(BASE_DOWNLOAD_DIR, novel_title)
            if not os.path.exists(toon_dir): os.makedirs(toon_dir)
            
            # 현재 페이지 제목 가져오기 시도
            try:
                episode_title = page.title()
            except:
                episode_title = f"Episode_{i+1:03d}"
            
            save_path = os.path.join(toon_dir, sanitize_filename(episode_title))
            if not os.path.exists(save_path): os.makedirs(save_path)
            
            print(f">>> SAVING TO: {save_path}")

            try:
                page.evaluate("window.scrollTo(0, document.body.scrollHeight)")
                time.sleep(5)
                
                images = page.query_selector_all("img")
                count = 0
                for img in images:
                    src = img.get_attribute("src")
                    if src and src.startswith('blob:'):
                        try:
                            data = page.evaluate("(src) => fetch(src).then(r => r.blob()).then(b => new Promise(res => { let fr = new FileReader(); fr.onload = () => res(fr.result); fr.readAsDataURL(b); }))", src)
                            _, encoded = data.split(",", 1)
                            with open(os.path.join(save_path, f"page_{count:03d}.jpg"), "wb") as f:
                                f.write(base64.b64decode(encoded))
                            count += 1
                        except: continue
                print(f" [OK] {count} images saved.")
            except Exception as e:
                log_error(f"Error at {current_url}: {str(e)}")
            finally:
                page.close()
            
            if next_episode_url:
                current_url = next_episode_url
            else: 
                print(" [!] No next episode link found. Stopping.")
                break
        context.close()

if __name__ == "__main__":
    args = sys.argv
    mode = args[1] if len(args) > 1 else '0'
    url = args[2] if len(args) > 2 else ""
    count = args[3] if len(args) > 3 else "0"
    is_headless = (args[4] == 'True') if len(args) > 4 else True
    
    if mode == '1': download_task(url, count, is_headless)
    elif mode == '2':
        with open("link.txt", "r", encoding="utf-8") as f:
            for line in f:
                if ',' in line:
                    u, c = line.strip().split(',')
                    download_task(u.strip(), c.strip(), is_headless)
    elif mode == '3':
        with sync_playwright() as p:
            context = p.chromium.launch_persistent_context(user_data_dir="Kakao_Session", headless=False, channel="chrome")
            page = context.new_page()
            page.goto("https://webtoon.kakao.com/")
            try: context.wait_for_event("close")
            except: pass
"@

[System.IO.File]::WriteAllText($pyScript, $code, (New-Object System.Text.UTF8Encoding($false)))

$headless_mode = $args[0]
while($true) {
    Write-Host "==============================================" -ForegroundColor Red
    Write-Host "      KAKAO WEBTOON DOWNLOADER         " -ForegroundColor Red
    Write-Host "==============================================" -ForegroundColor Red
    Write-Host " 1. Separate Webtoon Download"
    Write-Host " 2. Batch Download (link.txt: URL,Count)"
    Write-Host " 3. Test Browser"
    Write-Host " 4. Return to Main Menu"
    Write-Host "==============================================" -ForegroundColor Red
   
    $choice = Read-Host " Select Option (1-4)"
    if ($choice -eq '4') { break }
    
    if ($choice -eq '1') {
        $url = Read-Host " Enter URL"
        $count = Read-Host " Enter Count"
        python "$pyScript" "1" "$url" "$count" "$headless_mode"
    } elseif ($choice -eq '2') {
        if (Test-Path "link.txt") { python "$pyScript" "2" "" "" "$headless_mode" }
        else { Write-Host " [!] link.txt file not found!" }
    } elseif ($choice -eq '3') {
        python "$pyScript" "3" "" "" "False"
    }
}