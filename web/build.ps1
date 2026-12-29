# Builds funC to WebAssembly and copies it, with its loader and the editor page, into the site's static folder.
# Usage: ./web/build.ps1 [-Site D:\dev\projects\areynaldo]
param([string]$Site = "D:\dev\projects\areynaldo")
$ErrorActionPreference = "Stop"
$target = Join-Path $Site "static/func"
New-Item -ItemType Directory -Force $target | Out-Null
odin build (Join-Path $PSScriptRoot ".") -target:js_wasm32 "-out:$(Join-Path $target 'func.wasm')"
if ($LASTEXITCODE) { throw "odin build failed" }
Copy-Item (Join-Path $PSScriptRoot "func.js") $target -Force
# the editor: a page and a few scripts, no build step and no dependencies (the check_*.js files are tests, not part of the page)
$editor = Join-Path $target "editor"
New-Item -ItemType Directory -Force $editor | Out-Null
Get-ChildItem (Join-Path $PSScriptRoot "editor") -File | Where-Object { $_.Name -notlike "check_*" } | Copy-Item -Destination $editor -Force
Write-Host "func.wasm, func.js and editor/ are in $target (index.html and examples.js live there too)"
