param([string]$BaseUrl='http://127.0.0.1:18951')
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
# Run a local static server from the repository root before invoking this script.
# Example: python -m http.server 18951 --bind 127.0.0.1
$session='vga-v5-check'
Push-Location $root
try {
    New-Item -ItemType Directory -Path output/playwright -Force | Out-Null
    & npx.cmd --yes --package '@playwright/cli' playwright-cli "-s=$session" open "$BaseUrl/preview/vga-v5.html" --browser msedge
    if($LASTEXITCODE -ne 0){throw 'Unable to open the preview'}
    & npx.cmd --yes --package '@playwright/cli' playwright-cli "-s=$session" snapshot
    $result=& npx.cmd --yes --package '@playwright/cli' playwright-cli "-s=$session" --raw run-code --filename scripts/verify_vga_v5_preview.js
    if($LASTEXITCODE -ne 0){throw ('V5 browser checks failed: '+($result -join "`n"))}
    $report=($result -join "`n") | ConvertFrom-Json
    if($report.status -ne 'pass'){throw 'V5 browser checks did not pass'}
    $report | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath evidence/vga-v5-preview-validation.json -Encoding utf8
    Write-Output 'VGA_V5_PREVIEW_PASS'
} finally {
    & npx.cmd --yes --package '@playwright/cli' playwright-cli "-s=$session" close
    Pop-Location
}
