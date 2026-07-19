# common.ps1
# 1. 폴더 자동 생성 함수
function Ensure-Directory {
    param($path)
    if (-not (Test-Path $path)) { 
        New-Item -ItemType Directory -Path $path -Force | Out-Null # 여기서 | Out-Null을 붙이면 메시지가 안 떠요!
    }
}

# 2. 상세 에러 로그 함수 (어디서, 무엇 때문에 오류났는지 기록)
function Write-ErrorLog {
    param($message)
    $logPath = Join-Path $global:BASE_DIR "error_log.txt"
    $timestamp = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
    "[$timestamp] ERROR: $message" | Out-File $logPath -Append
}

