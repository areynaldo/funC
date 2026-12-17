# Builds everything a release has, into dist/: the command line tool, the language server, the browser build and the
# VS Code extension, all checked first. Run from the repository root:  ./release.ps1
$ErrorActionPreference = "Stop"
$root = $PSScriptRoot

function Invoke-Step([string]$what, [scriptblock]$step) {
	Write-Host "-- $what"
	& $step
	if ($LASTEXITCODE) { throw "$what failed (exit $LASTEXITCODE)" }
}

$version = (Select-String -Path (Join-Path $root "lang/version.odin") -Pattern 'VERSION :: "([^"]+)"').Matches[0].Groups[1].Value
$dist = Join-Path $root "dist/funC-$version"
Remove-Item -Recurse -Force $dist -ErrorAction SilentlyContinue
New-Item -ItemType Directory -Force $dist | Out-Null

foreach ($package in "lang", "backends/c89", "meta", "build", "lsp") {
	Invoke-Step "test $package" { odin test (Join-Path $root $package) "-out:$(Join-Path $dist 'tests.exe')" }
}
Remove-Item (Join-Path $dist "tests.exe") -ErrorAction SilentlyContinue

Invoke-Step "build funC" { odin build (Join-Path $root "cli") "-out:$(Join-Path $dist 'funC.exe')" "-o:speed" }
Invoke-Step "build funC-lsp" { odin build (Join-Path $root "lsp") "-out:$(Join-Path $dist 'funC-lsp.exe')" "-o:speed" }
Invoke-Step "build the browser module" { odin build (Join-Path $root "web") -target:js_wasm32 "-out:$(Join-Path $dist 'func.wasm')" "-o:speed" }
Copy-Item (Join-Path $root "web/func.js") $dist
Copy-Item -Recurse (Join-Path $root "syntaxes") $dist
Copy-Item -Recurse (Join-Path $root "examples") $dist
Copy-Item (Join-Path $root "README.md"), (Join-Path $root "docs/REFERENCE.md") $dist

$extension = Join-Path $root "editors/vscode"
New-Item -ItemType Directory -Force (Join-Path $extension "server") | Out-Null
Copy-Item (Join-Path $dist "funC-lsp.exe") (Join-Path $extension "server/funC-lsp.exe") -Force
Push-Location $extension
try {
	Invoke-Step "install extension dependencies" { npm install --no-audit --no-fund }
	Invoke-Step "package the extension" { npx --yes @vscode/vsce@3.2.1 package --skip-license --allow-missing-repository --out (Join-Path $dist "funC-$version.vsix") }
} finally {
	Pop-Location
}

Compress-Archive -Path "$dist/*" -DestinationPath "$dist.zip" -Force
Write-Host "Done: $dist.zip"
