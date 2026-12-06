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
Get-ChildItem -LiteralPath $source -File | Where-Object {$_.Extension -in @('.qpf','.qsf','.sdc','.tcl','.cmd','.txt','.md')} | Copy-Item -Destination $build -Force
foreach($dir in @('assets','ip','preview')) {
    $assetSource=Join-Path $source $dir
    if(Test-Path -LiteralPath $assetSource) {
        $assetTarget=Join-Path $build $dir
        New-Item -ItemType Directory -Path $assetTarget -Force | Out-Null
        Get-ChildItem -LiteralPath $assetSource | Copy-Item -Destination $assetTarget -Recurse -Force
    }
}
foreach($dir in @('ai/model','ai/data','ai/optimization_v2/data','ai/optimization_v3/data','ai/optimization_v3/public_data','ai/optimization_v4/data')) {
    $target=Join-Path $build $dir
    New-Item -ItemType Directory -Path $target -Force | Out-Null
    Get-ChildItem -LiteralPath (Join-Path $source $dir) -File | Where-Object {$_.Extension -in @('.hex','.txt','.json')} | Copy-Item -Destination $target -Force
}
# NativeLink starts ModelSim from simulation/modelsim; keep its relative ROM path valid.
$v4Source=Join-Path $source 'ai/optimization_v4'
if(Test-Path -LiteralPath $v4Source) {
    $v4Target=Join-Path $build 'ai/optimization_v4'
    New-Item -ItemType Directory -Path $v4Target -Force | Out-Null
    Get-ChildItem -LiteralPath $v4Source -File | Where-Object {$_.Extension -in @('.json','.md')} | Copy-Item -Destination $v4Target -Force
}
$nativeRom=Join-Path $build 'simulation/modelsim/ai/model'
New-Item -ItemType Directory -Path $nativeRom -Force | Out-Null
Get-ChildItem -LiteralPath (Join-Path $source 'ai/model') -Filter '*.hex' -File | Copy-Item -Destination $nativeRom -Force
New-Item -ItemType Directory -Path (Join-Path $build 'logs'),(Join-Path $build 'waves') -Force | Out-Null
Write-Output "BUILD_DIR=$build"
