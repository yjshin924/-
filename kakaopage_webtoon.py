import os, time, sys, base64, urllib.parse, re, traceback
from playwright.sync_api import sync_playwright

#?꾩뿭 蹂??珥덇린??
novel_title = None
episode_title = None

# 怨좎젙 ?대뜑 ?ㅼ젙
BASE_DOWNLOAD_DIR = sys.argv[5] if len(sys.argv) > 5 else os.path.join("Downloads", "Kakaopage_Webtoon")

def sanitize_filename(name):
    name = re.sub(r' - .*', '', name)
    name = name.replace('移댁뭅?ㅽ럹?댁?', '').strip()
    return re.sub(r'[\\/*?:"<>|]', '', name).strip()

def log_error(err):
    with open("error_log.txt", "a", encoding="utf-8") as f:
        f.write(f"{time.strftime('%Y-%m-%d %H:%M:%S')} - {err}\n{traceback.format_exc()}\n")

next_product_id = None

def intercept_response(response):
    # episode_title ?꾩뿭 蹂??異붽?
    global next_product_id, novel_title, episode_title

    if "api/v1/viewer/data" in response.url:
        try:
            data = response.json()

            # 1. ?묓뭹 ?꾩껜 ?쒕ぉ 異붿텧
            if "series_item" in data:
                novel_title = sanitize_filename(data["series_item"].get("title", "Unknown_Webtoon"))
            
            # 2. ?꾩옱 ???쒕ぉ 異붿텧
            if "item" in data:
                episode_title = sanitize_filename(data["item"].get("title", "Unknown_Episode"))
                
            # 3. ?ㅼ쓬 ??ID 異붿텧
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

# ?섏젙??download_task ?⑥닔 ?대???for i in range(int(count)): 猷⑦봽 ?덉そ
        for i in range(int(count)):
            page = browser.new_page()
            next_product_id = None
            try:
                print(f">>> PROCESSING [{i+1}/{count}]: {current_url}")
                page.on("response", intercept_response)
                page.goto(current_url)
                page.wait_for_load_state("networkidle")

                # 1. ?묓뭹紐??대뜑 (BASE > ?묓뭹紐?
                toon_dir = os.path.join(BASE_DOWNLOAD_DIR, novel_title or "Unknown_Webtoon")
                if not os.path.exists(toon_dir): os.makedirs(toon_dir)
        
                # 2. ???쒕ぉ ?대뜑 (BASE > ?묓뭹紐?> ???쒕ぉ)
                # episode_title??None?대㈃ page.title()??諛깆뾽?쇰줈 ?ъ슜
                safe_epi = episode_title if 'episode_title' in globals() and episode_title else sanitize_filename(page.title())
                save_path = os.path.join(toon_dir, safe_epi)        

                if not os.path.exists(save_path): os.makedirs(save_path)

                # 4. ?섏씠吏 ?ㅽ겕濡?
                for _ in range(10):
                    page.evaluate("window.scrollBy(0, 20000)")
                    time.sleep(1)

                # 5. ?대?吏 ?ㅼ슫濡쒕뱶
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