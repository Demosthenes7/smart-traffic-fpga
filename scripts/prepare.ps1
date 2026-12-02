$ErrorActionPreference='Stop'
$source=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..'))
$build='D:\EDA-work\traffic_smart'
if($source -eq $build){Write-Output "BUILD_DIR=$build";exit 0}
if(-not $build.StartsWith('D:\EDA-work\')){throw 'Unexpected build path'}
New-Item -ItemType Directory -Path $build -Force | Out-Null
foreach($dir in @('rtl','tb','scripts','requirements')){
    $target=Join-Path $build $dir
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    Get-ChildItem -LiteralPath (Join-Path $source $dir) -File | Copy-Item -Destination $target -Force
}
foreach($dir in @('assets','ip','preview')){
    $target=Join-Path $build $dir
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    Get-ChildItem -LiteralPath (Join-Path $source $dir) | Copy-Item -Destination $target -Recurse -Force
}
Get-ChildItem -LiteralPath $source -File | Where-Object {$_.Extension -in @('.qpf','.qsf','.sdc','.tcl','.cmd','.txt','.md')} | Copy-Item -Destination $build -Force
New-Item -ItemType Directory -Path (Join-Path $build 'logs'),(Join-Path $build 'waves') -Force | Out-Null
Write-Output "BUILD_DIR=$build"
