<#
Sets up the Edgegap side of the Simple FPS kit through the Edgegap API, no dashboard needed:
  registry -> short-lived credentials -> docker push -> app + version (UDP 7777)

  $env:EDGEGAP_API_TOKEN = "token <your API token>"      # dashboard: User Settings > Tokens
  ./scripts/edgegap-setup.ps1 -Image simplefps-edgegap:local   # the image scripts/package.sh built

Options:
  -Image <local image>   push it and create the app version (omit to only prepare registry and app)
  -Tag <tag>             image tag and version name, default: UTC YYYYMMDD-HHMM
  -App <name>            default: simplefps-fusion
Prints the deployment request body to use with POST /v1/deploy. Nothing is written to tracked files.
#>
param(
  [string]$Image = $env:IMAGE,
  [string]$Tag = $(if ($env:EDGEGAP_TAG) { $env:EDGEGAP_TAG } else { (Get-Date).ToUniversalTime().ToString('yyyyMMdd-HHmm') }),
  [string]$App = $(if ($env:EDGEGAP_APP) { $env:EDGEGAP_APP } else { 'simplefps-fusion' })
)
$ErrorActionPreference = 'Stop'
if (-not $env:EDGEGAP_API_TOKEN) { throw 'Set EDGEGAP_API_TOKEN (the value starts with "token ").' }
$auth = $env:EDGEGAP_API_TOKEN
if ($auth -notmatch '^(token|Bearer) ') { $auth = "token $auth" }
$Api = if ($env:EDGEGAP_API_URL) { $env:EDGEGAP_API_URL } else { 'https://api.edgegap.com' }

function Call($Method, $Path, $Body = $null, [int[]]$Ok = @()) {
  $req = @{ Method = $Method; Uri = "$Api$Path"; Headers = @{ authorization = $auth }; UseBasicParsing = $true }
  if ($null -ne $Body) { $req.Body = ($Body | ConvertTo-Json -Depth 12); $req.ContentType = 'application/json' }
  $code = 0; $text = ''
  try { $r = Invoke-WebRequest @req; $code = [int]$r.StatusCode; $text = [string]$r.Content }
  catch {
    if ($_.Exception.Response) {
      $code = [int]$_.Exception.Response.StatusCode
      $text = if ($_.ErrorDetails -and $_.ErrorDetails.Message) { $_.ErrorDetails.Message }
              else { try { (New-Object IO.StreamReader($_.Exception.Response.GetResponseStream())).ReadToEnd() } catch { '' } }
    } else { throw "$Method $Path -> $($_.Exception.Message)" }
  }
  if ($code -ge 400 -and $Ok -notcontains $code) { throw "$Method $Path -> $code $($text.Substring(0, [Math]::Min(400, $text.Length)))" }
  [pscustomobject]@{ Status = $code; Json = $(if ($text) { $text | ConvertFrom-Json } else { $null }) }
}

$reg = (Call POST '/v3/container-registry').Json
$reg_host = if ($reg.registry_host) { $reg.registry_host } else { 'registry.edgegap.com' }
Write-Host "Registry: $reg_host/$($reg.project)"
$icon = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=='
Call POST '/v1/app' @{ name = $App; is_active = $true; image = $icon } @(409) | Out-Null
Write-Host "App: $App"
if (-not $Image) { Write-Host 'No -Image given: registry and app are ready; run again with -Image to push and create the version.'; return }

$cred = (Call POST '/v3/container-registry/short-lived-credentials' @{ label = 'simplefps-setup' }).Json
$remote = "$reg_host/$($reg.project)/${App}:$Tag"
try {
  docker tag $Image $remote; if ($LASTEXITCODE) { throw 'docker tag failed' }
  for ($i = 1; ; $i++) { # new credentials can take a few seconds to be accepted
    $cred.secret | docker login $reg_host --username $cred.username --password-stdin
    docker push $remote
    if ($LASTEXITCODE -eq 0) { break }
    if ($i -ge 4) { throw 'docker push failed' }
    Start-Sleep 5
  }
} finally {
  Call DELETE "/v3/container-registry/short-lived-credentials/$($cred.id)" $null @(404) | Out-Null
  docker logout $reg_host *> $null
}
$tagOnly = @{ docker_tag = $Tag; docker_image = "$($reg.project)/$App" }
$upd = Call PATCH "/v1/app/$App/version/$Tag" $tagOnly @(404)
if ($upd.Status -eq 404) {
  $body = @{
    name = $Tag; is_active = $true; docker_repository = $reg_host; registry_profile = 'Edgegap'
    req_cpu = 1024; req_memory = 2048; req_video = 0; max_duration = 60
    ports = @(@{ port = 7777; protocol = 'UDP'; to_check = $false; tls_upgrade = $false; name = 'gameport' })
  } + $tagOnly
  Call POST "/v1/app/$App/version" $body | Out-Null
}
Write-Host "Version: $Tag (port gameport 7777/UDP)"
Write-Host ''
Write-Host "Deploy it with POST $Api/v1/deploy and {`"app_name`":`"$App`",`"version_name`":`"$Tag`",`"ip_list`":[`"<a player's IP>`"]}, or from the dashboard."
