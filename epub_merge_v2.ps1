$ErrorActionPreference = "Stop"

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$pythonScript = Join-Path $scriptDir "epub_merge_v2.py"

Write-Host "[INFO] Python script: $pythonScript" -ForegroundColor DarkGray

if (-not (Test-Path -LiteralPath $pythonScript -PathType Leaf)) {
    Write-Host "[ERROR] epub_merge_v2.py was not found." -ForegroundColor Red
    Write-Host "Place epub_merge_v3.ps1 and epub_merge_v2.py in the same folder." -ForegroundColor Yellow
    Read-Host "Press Enter to return"
    return
}

$selectedFolder = $null

try {
    Add-Type -AssemblyName System.Windows.Forms

    $dialog = New-Object System.Windows.Forms.FolderBrowserDialog
    $dialog.Description = "Select the folder containing the EPUB files to merge."
    $dialog.ShowNewFolderButton = $false

    $defaultFolder = Join-Path (Split-Path $scriptDir -Parent) "Downloads\Kakaopage_Epub"
    if (Test-Path -LiteralPath $defaultFolder -PathType Container) {
        $dialog.SelectedPath = $defaultFolder
    }

    $dialogResult = $dialog.ShowDialog()
    if ($dialogResult -eq [System.Windows.Forms.DialogResult]::OK) {
        $selectedFolder = $dialog.SelectedPath
    }
}
catch {
    Write-Host "[WARN] The folder selection window could not be opened." -ForegroundColor Yellow
}

if ([string]::IsNullOrWhiteSpace($selectedFolder)) {
    $selectedFolder = Read-Host "Enter the full path of the folder containing EPUB files"
}

if ([string]::IsNullOrWhiteSpace($selectedFolder)) {
    Write-Host "[INFO] Folder selection was cancelled." -ForegroundColor Yellow
    Read-Host "Press Enter to return"
    return
}

if (-not (Test-Path -LiteralPath $selectedFolder -PathType Container)) {
    Write-Host "[ERROR] The selected folder does not exist." -ForegroundColor Red
    Write-Host "[INFO] Folder: $selectedFolder" -ForegroundColor DarkGray
    Read-Host "Press Enter to return"
    return
}

$epubFiles = @(
    Get-ChildItem -LiteralPath $selectedFolder -Filter "*.epub" -File -ErrorAction SilentlyContinue |
    Where-Object {
        $_.BaseName -notmatch "(?i)_merged" -and
        $_.BaseName -notmatch "(?i)merged"
    }
)

if ($epubFiles.Count -lt 2) {
    Write-Host "[ERROR] At least two EPUB files are required in the selected folder." -ForegroundColor Red
    Write-Host "[INFO] EPUB files found: $($epubFiles.Count)" -ForegroundColor Yellow
    Write-Host "[INFO] Folder: $selectedFolder" -ForegroundColor DarkGray
    Read-Host "Press Enter to return"
    return
}

Write-Host "[INFO] EPUB files found: $($epubFiles.Count)" -ForegroundColor Green
Write-Host "[INFO] Folder: $selectedFolder" -ForegroundColor DarkGray

$pythonCommand = $null
$pythonArguments = @()

if (Get-Command py -ErrorAction SilentlyContinue) {
    $pythonCommand = "py"
    $pythonArguments = @("-3", $pythonScript, $selectedFolder)
}
elseif (Get-Command python -ErrorAction SilentlyContinue) {
    $pythonCommand = "python"
    $pythonArguments = @($pythonScript, $selectedFolder)
}
elseif (Get-Command python3 -ErrorAction SilentlyContinue) {
    $pythonCommand = "python3"
    $pythonArguments = @($pythonScript, $selectedFolder)
}
else {
    Write-Host "[ERROR] Python 3 was not found." -ForegroundColor Red
    Read-Host "Press Enter to return"
    return
}

try {
    & $pythonCommand @pythonArguments
    $exitCode = $LASTEXITCODE
}
catch {
    Write-Host "[ERROR] Failed to start Python." -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    Read-Host "Press Enter to return"
    return
}

if ($exitCode -ne 0) {
    Write-Host "" 
    Write-Host "[ERROR] EPUB merge failed. Exit code: $exitCode" -ForegroundColor Red
}

Read-Host "Press Enter to return to the main menu"
