# One click: test, build, commit, push, and publish the GitHub release for the
# version in src\guardian.ps1. Stops at the first failure; nothing is pushed or
# released unless the tests and the build pass. Run via publish.cmd.
Set-Location (Split-Path $PSScriptRoot -Parent)
function Fail($m) { Write-Host "`nFAILED: $m" -ForegroundColor Red; exit 1 }
$ver = ([regex]"(?m)^\`$VERSION = '([0-9.]+)'").Match((Get-Content src\guardian.ps1 -Raw)).Groups[1].Value
if (-not $ver) { Fail 'no version found in src\guardian.ps1' }
Write-Host "PotatoGuard $ver" -ForegroundColor Cyan
Get-ChildItem .git -Filter 'stale-*' -ErrorAction SilentlyContinue | Remove-Item -Force -ErrorAction SilentlyContinue

Write-Host "`n== tests"; powershell -NoProfile -ExecutionPolicy Bypass -File tests\guardian.tests.ps1
if ($LASTEXITCODE -ne 0) { Fail 'tests' }
Write-Host "`n== build"; powershell -NoProfile -ExecutionPolicy Bypass -File tools\make-installer.ps1
if ($LASTEXITCODE -ne 0 -or -not (Test-Path dist\PotatoGuard-Setup.exe)) { Fail 'build' }

Write-Host "`n== commit"
git add -A
git diff --cached --quiet
if ($LASTEXITCODE -ne 0) { git commit -q -m "PotatoGuard $ver"; if ($LASTEXITCODE -ne 0) { Fail 'commit' } } else { 'nothing new to commit' }

Write-Host "`n== push"
git push -q origin main 2>$null
if ($LASTEXITCODE -ne 0) {
    # Allowed only when GitHub has nothing this PC has not seen (a rewritten commit).
    git push -q --force-with-lease origin main 2>$null
    if ($LASTEXITCODE -ne 0) { Fail 'push (GitHub has commits this PC does not; run git pull first)' }
}
# One-time repair: v1.5.0 pointed at the commit that carried AI lines.
if ((git rev-parse -q --verify 'v1.5.0^{commit}') -like '1e905b4*') {
    $c = git log --format=%H --grep='^PotatoGuard 1.5.0:' -1 main
    if ($c) { git tag -f v1.5.0 $c | Out-Null; git push --force origin v1.5.0 2>&1 | Out-Null }
}

Write-Host "`n== release v$ver"
$notes = ([regex]"(?s)## $([regex]::Escape($ver)) .*?(?=\r?\n## |\z)").Match((Get-Content CHANGELOG.md -Raw)).Value
if (-not $notes) { $notes = "PotatoGuard $ver" }
# No BOM: Windows PowerShell 5.1's Set-Content -Encoding utf8 would put one at
# the top of every release page ("## 1.9.4 ...").
$nf = Join-Path $env:TEMP 'pg-notes.md'
[IO.File]::WriteAllText($nf, $notes, (New-Object System.Text.UTF8Encoding($false)))
gh release view "v$ver" *> $null
if ($LASTEXITCODE -eq 0) {
    # The release already exists, so its setup asset is from an earlier build.
    # Replace the asset as well: leaving it would keep serving an old EXE from
    # the release page while main and the local build moved on.
    gh release upload "v$ver" dist\PotatoGuard-Setup.exe --clobber
    if ($LASTEXITCODE -ne 0) { Fail 'release upload' }
    gh release edit "v$ver" --notes-file $nf *> $null
    # Point the tag at what was just pushed, but only forward: never rewrite a
    # tag that is not behind main.
    $head = git rev-parse HEAD
    $tagCommit = git rev-parse -q --verify "v$ver^{commit}"
    $behind = $false
    if ($tagCommit -and $tagCommit -ne $head) {
        git merge-base --is-ancestor $tagCommit $head 2>$null
        $behind = ($LASTEXITCODE -eq 0)
    }
    if ($behind) {
        git tag -f "v$ver" $head | Out-Null
        git push --force origin "v$ver" 2>&1 | Out-Null
    }
    "v$ver was already released; the setup asset was replaced"
}
else {
    gh release create "v$ver" dist\PotatoGuard-Setup.exe --target main --title "PotatoGuard $ver" --notes-file $nf
    if ($LASTEXITCODE -ne 0) { Fail 'release (is gh signed in? run: gh auth login)' }
}
Write-Host "`nDONE: v$ver is on GitHub" -ForegroundColor Green
