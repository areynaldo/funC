# Builds funC to WebAssembly and copies it, with its loader, into the site's static folder.
# Usage: ./web/build.ps1 [-Site D:\dev\projects\areynaldo]
param([string]$Site = "D:\dev\projects\areynaldo")
$ErrorActionPreference = "Stop"
$target = Join-Path $Site "static/func"
New-Item -ItemType Directory -Force $target | Out-Null
odin build (Join-Path $PSScriptRoot ".") -target:js_wasm32 "-out:$(Join-Path $target 'func.wasm')"
if ($LASTEXITCODE) { throw "odin build failed" }
Copy-Item (Join-Path $PSScriptRoot "func.js") $target -Force
Write-Host "func.wasm and func.js are in $target (index.html and examples.js live there too)"
