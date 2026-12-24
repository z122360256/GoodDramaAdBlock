# One-click: create GitHub repo, push tweak source, trigger cloud build.
# Requirements: PowerShell 5.1+, PortableGit in PATH. No local Xcode/Theos needed.
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

$dir = Split-Path -Parent $MyInvocation.MyCommand.Path
$user = (Read-Host 'GitHub username').Trim()
$repo = (Read-Host 'Repo name [GoodDramaAdBlock]').Trim()
if (-not $repo) { $repo = 'GoodDramaAdBlock' }
$sec = Read-Host 'Fine-grained PAT (Contents: Read/Write)' -AsSecureString
$pt = [Runtime.InteropServices.Marshal]::PtrToStringAuto(
        [Runtime.InteropServices.Marshal]::SecureStringToBSTR($sec))
$vis = (Read-Host 'Private repo? [y/N]').Trim()
$headers = @{
  Authorization = "Bearer $pt"
  Accept        = 'application/vnd.github+json'
  'User-Agent'  = 'WorkBuddy'
}
$body = @{ name = $repo; private = ($vis -eq 'y'); auto_init = $false } | ConvertTo-Json

try {
  Invoke-RestMethod -Method Post -Uri 'https://api.github.com/user/repos' -Headers $headers -Body $body | Out-Null
  Write-Host '[OK] Repository created.'
} catch {
  if ($_.Exception.Response.StatusCode.value__ -ne 422) { throw }
  Write-Host '[OK] Repository already exists.'
}

# Never pop up Git Credential Manager dialogs
$env:GCM_INTERACTIVE = 'Never'
Push-Location $dir
try {
  if (-not (Test-Path '.git')) {
    git init -b main | Out-Null
    git remote add origin "https://github.com/$user/$repo.git"
  }
  git add -A
  git -c user.name=WorkBuddy -c user.email=workbuddy@local commit -m 'Build GoodDramaAdBlock tweak' 2>$null | Out-Null
  $auth = [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("$user`:$pt"))
  git -c http.extraheader="AUTHORIZATION: basic $auth" -c credential.helper= push -u origin main
  if ($LASTEXITCODE -ne 0) { throw 'git push failed' }
} finally {
  Pop-Location
}

Write-Host ''
Write-Host 'Cloud build started. Wait ~2-4 min, then open the link below on iPhone:'
Write-Host "Actions:  https://github.com/$user/$repo/actions"
Write-Host "Download: https://github.com/$user/$repo/releases/latest/download/GoodDramaAdBlock.dylib"
