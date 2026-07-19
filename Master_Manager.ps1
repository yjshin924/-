$global:headless = $true

while($true) {
    Clear-Host
    $status = if($global:headless) { "HIDDEN (Fast)" } else { "VISIBLE (Debug)" }

    Write-Host "==================================================" -ForegroundColor Cyan
    Write-Host " ALL-IN-ONE DOWNLOADER MANAGER " -NoNewline -ForegroundColor Cyan
    Write-Host "by " -NoNewline -ForegroundColor White
    Write-Host "Bearmouse " -ForegroundColor White
    Write-Host "==================================================" -ForegroundColor Cyan

    Write-Host " [Current Mode]: $status" -ForegroundColor White
    Write-Host ""

    Write-Host " 1. Naver Webtoon" -ForegroundColor Green
    Write-Host " 2. Kakao Webtoon" -ForegroundColor Red
    Write-Host " 3. KakaoPage Webtoon" -ForegroundColor Yellow
    Write-Host " 4. KakaoPage Epub" -ForegroundColor Yellow
    Write-Host " 5. KakaoPage Text" -ForegroundColor Yellow
    Write-Host " 6. EPUB Merge" -ForegroundColor Magenta
    Write-Host " 7. Toggle Mode (Hidden/Visible)" -ForegroundColor White
    Write-Host " 8. Exit" -ForegroundColor White
    Write-Host "==================================================" -ForegroundColor Cyan

    $choice = Read-Host " Select Option (1-8)"

    if ($choice -eq '7') {
        $global:headless = -not $global:headless
        continue
    }

    if ($choice -eq '8') {
        Write-Host "Enjoy your reading!" -ForegroundColor Cyan
        Start-Sleep -Seconds 2
        break
    }

    $scriptName = switch ($choice) {
        "1" { "naver_webtoon.ps1" }
        "2" { "kakao_webtoon.ps1" }
        "3" { "kakaopage_webtoon.ps1" }
        "4" { "kakaopage_epub.ps1" }
        "5" { "kakaopage_txt.ps1" }
        "6" { "epub_merge_v2.ps1" }
        Default { $null }
    }

    if ($scriptName) {
        $scriptPath = Join-Path $PSScriptRoot $scriptName

        if (Test-Path $scriptPath) {
            try {
                Write-Host "Running $scriptName..."
                if ($choice -eq '6') {
                    & $scriptPath
                } else {
                    & $scriptPath $global:headless
                }
            } catch {
                Write-Host "오류 발생: $_" -ForegroundColor Red
                Read-Host "엔터를 누르면 메뉴로 돌아갑니다."
            }
        } else {
            Write-Host "경고: 파일을 찾을 수 없습니다 -> $scriptPath" -ForegroundColor Red
            Read-Host "엔터를 누르면 메뉴로 돌아갑니다."
        }
    }
}
