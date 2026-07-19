# config.ps1
$global:BASE_DIR = $PSScriptRoot
$global:DOWNLOAD_ROOT = Join-Path (Join-Path $PSScriptRoot "..") "Downloads"

# 각 웹툰별 저장 경로도 여기서 한 번에 관리
$global:NAVER_DIR = Join-Path $global:DOWNLOAD_ROOT "Naver_Webtoon"
$global:KAKAO_DIR = Join-Path $global:DOWNLOAD_ROOT "Kakao_Webtoon"
$global:KAKAO_PAGE_DIR = Join-Path $global:DOWNLOAD_ROOT "Kakaopage_Webtoon"
$global:KAKAO_TXT_DIR = Join-Path $global:DOWNLOAD_ROOT "Kakaopage_Txt"
$global:KAKAO_EPUB_DIR = Join-Path $global:DOWNLOAD_ROOT "Kakaopage_Epub"
