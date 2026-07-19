. "$PSScriptRoot\config.ps1"
. "$PSScriptRoot\common.ps1"

# 고정 다운로드 경로 설정
Ensure-Directory $global:NAVER_DIR
$BASE_DOWNLOAD_DIR = $global:NAVER_DIR

$headers = @{
    "User-Agent" = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120.0.0.0 Safari/537.36"
    "Accept" = "image/webp,image/apng,image/*,*/*;q=0.8"
    "Accept-Language" = "ko-KR,ko;q=0.9,en-US;q=0.8,en;q=0.7"
}

# 로그인 기능 함수화
function Show-LoginMenu {
    $pyLoginScript = Join-Path $PSScriptRoot "naver_login.py"
    $loginCode = @"
from playwright.sync_api import sync_playwright
with sync_playwright() as p:
    context = p.chromium.launch_persistent_context(
        user_data_dir="Naver_Session",
        headless=False,
        channel="chrome",
        args=["--disable-infobars", "--disable-notifications"],
        ignore_default_args=["--enable-automation"]
    )
    page = context.pages[0] if context.pages else context.new_page()
    page.goto("https://comic.naver.com/index")
    try:
        context.wait_for_event("close")
    except:
        pass
"@
    [System.IO.File]::WriteAllText($pyLoginScript, $loginCode, (New-Object System.Text.UTF8Encoding($false)))
    python "$pyLoginScript"
}

# 메인 루프 시작 (종료 선택 전까지 반복)
$mainRunning = $true
while ($mainRunning) {
    Write-Host "`n==============================================" -ForegroundColor Green
    Write-Host "          NAVER WEBTOON DOWNLOADER            " -ForegroundColor Green
    Write-Host "==============================================" -ForegroundColor Green
    Write-Host " 1. Normal Download"
    Write-Host " 2. Turbo Download"
    Write-Host " 3. Test Browser (Login)"
    Write-Host " 4. Return to Main Menu"
    Write-Host "==============================================" -ForegroundColor Green

    $choice = Read-Host "`n Select Option (1-4)"

    if ($choice -eq '3') {
        Show-LoginMenu
    } elseif ($choice -eq '4') {
        $mainRunning = $false
    } elseif ($choice -eq '1' -or $choice -eq '2') {
        $isTurbo = ($choice -eq '2')
        $running = $true
        while ($running) {
            $titleId = Read-Host "Enter Webtoon Title ID (e.g., 812354)"
            if ($titleId -notmatch '^\d+$') {
                Write-Host "[Error] Title ID must be numbers only." -ForegroundColor Red
                Start-Sleep -Seconds 2
                continue
            }

            $sameTitle = $true
            while ($sameTitle) {
                Write-Host "`n--- Episode Settings (Title ID: $titleId) ---" -ForegroundColor Yellow
                $startNo = Read-Host "Enter Start Episode Number"
                $endNo   = Read-Host "Enter End Episode Number"

                if ($startNo -notmatch '^\d+$' -or $endNo -notmatch '^\d+$') {
                    Write-Host "[Error] Episode numbers must be digits only." -ForegroundColor Red
                    continue
                }
                $startNo = [int]$startNo
                $endNo = [int]$endNo
                
                for ($no = $startNo; $no -le $endNo; $no++) {
                    $targetUrl = "https://comic.naver.com/webtoon/detail?titleId=${titleId}&no=${no}"
                    $paddedNo = $no.ToString("D3")
                    
                    Write-Host "`n----------------------------------------" -ForegroundColor Gray
                    Write-Host "Processing: Episode $paddedNo $(if($isTurbo){'(TURBO)'})" -ForegroundColor Cyan
                    $headers["Referer"] = $targetUrl

                    try { $html = Invoke-WebRequest -Uri $targetUrl -Headers $headers -UseBasicParsing } catch {
                        Write-Host "[-] Failed to load Episode $paddedNo. Skipping..." -ForegroundColor Red
                        continue
                    }

                    $parentFolderName = "Webtoon_${titleId}"
                    $subFolderName    = "Episode_${paddedNo}"
                    try {
                        if ($html.Content -match "<title>(.*?)</title>") {
                            $fullTitle = $Matches[1].Trim() -replace '\s*[:|-]*\s*네이버\s*웹툰', ''
                            if ($fullTitle -match "(.+?)\s*-\s*(.+)") {
                                $parentFolderName = $Matches[1].Trim()
                                $subFolderName = $paddedNo + "_" + $Matches[2].Trim()
                            } else {
                                $subFolderName = $paddedNo + "_" + $fullTitle
                            }
                            $parentFolderName = $parentFolderName -replace '[\/\\:*?"<>|]', ''
                            $subFolderName = $subFolderName -replace '[\/\\:*?"<>|]', ''
                        }
                    } catch {}

                    $parentFolderPath = Join-Path $BASE_DOWNLOAD_DIR $parentFolderName
                    $saveFolder       = Join-Path $parentFolderPath $subFolderName
                    
                    if (-not (Test-Path -LiteralPath $parentFolderPath)) { New-Item -ItemType Directory -Path "$parentFolderPath" | Out-Null }
                    if (-not (Test-Path -LiteralPath $saveFolder)) { New-Item -ItemType Directory -Path "$saveFolder" | Out-Null }

                    $images = @()
                    $imgMatches = [regex]::Matches($html.Content, 'https://image-comic\.pstatic\.net/webtoon/[^\s"''><]+')
                    foreach ($match in $imgMatches) { $images += $match.Value }
                    $images = $images | Select-Object -Unique

                    $count = 0
                    $fileIndex = 1
                    
                    if ($isTurbo) {
                        $jobs = @()
                        foreach ($imgUrl in $images) {
                            if ($imgUrl -match "thumbnail|title_img|bg_") { continue }
                            $paddedIndex = $fileIndex.ToString("D3")
                            $fileIndex++
                            $fileName = "${subFolderName}_${paddedIndex}.jpg" -replace '[\/\\:*?"<>|]', ''
                            $targetPath = Join-Path $saveFolder $fileName
                            $jobs += Start-Job -ScriptBlock { param($u, $p, $h) Invoke-WebRequest -Uri $u -OutFile $p -Headers $h -TimeoutSec 5 } -ArgumentList $imgUrl, $targetPath, $headers
                            if ($jobs.Count -ge 10) { $null = Wait-Job $jobs -Any; $jobs = $jobs | Where-Object { $_.State -eq "Running" } }
                        }
                        if ($jobs) { Wait-Job $jobs | Out-Null; Receive-Job $jobs | Out-Null; Remove-Job $jobs }
                        $count = (Get-ChildItem $saveFolder -Filter "*.jpg").Count
                    } else {
                        foreach ($imgUrl in $images) {
                            if ($imgUrl -match "thumbnail|title_img|bg_") { continue }
                            $paddedIndex = $fileIndex.ToString("D3")
                            $fileIndex++
                            $fileName = "${subFolderName}_${paddedIndex}.jpg" -replace '[\/\\:*?"<>|]', ''
                            $targetPath = Join-Path $saveFolder $fileName
                            try {
                                Invoke-WebRequest -Uri $imgUrl -OutFile "$targetPath" -Headers $headers -TimeoutSec 5
                                if ((Get-Item "$targetPath").Length -lt 10240) { Remove-Item "$targetPath" -Force }
                                else { $count++ }
                            } catch { if (Test-Path "$targetPath") { Remove-Item "$targetPath" -Force } }
                        }
                    }
                    Write-Host "[✓] Episode $paddedNo Done! Downloaded $count images." -ForegroundColor Green
                }
                Write-Host "`n========================================" -ForegroundColor Green
                Write-Host "   DOWNLOAD COMPLETE!" -ForegroundColor Green
                Write-Host "   1 : New Webtoon (Change Title ID)" -ForegroundColor White
                Write-Host "   2 : Same Webtoon (Add More Episodes)" -ForegroundColor White
                Write-Host "   3 : Exit to Main Menu" -ForegroundColor White
                Write-Host "========================================" -ForegroundColor Green
                $choice = Read-Host "Select Menu (1-3)"
                if ($choice -eq "1") { $sameTitle = $false }
                elseif ($choice -eq "2") { continue }
                else { $sameTitle = $false ; $running = $false }
            }
        }
    }
}