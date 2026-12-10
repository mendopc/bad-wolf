# Bad Wolf + Prowlarr setup for Windows.
# Right-click this file, then "Run with PowerShell". It asks for admin once (Windows shows a Yes/No box).
# Safe to run again: it keeps your token and only fixes what's missing.

$ErrorActionPreference = 'Stop'
$here = Split-Path -Parent $MyInvocation.MyCommand.Path

# Admin is needed to install, add a firewall rule and register the startup task.
$admin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
if (-not $admin) {
    Start-Process powershell.exe -Verb RunAs -ArgumentList "-NoExit -ExecutionPolicy Bypass -File `"$($MyInvocation.MyCommand.Path)`""
    exit
}

function Step($n, $text) { Write-Host ""; Write-Host "[$n/6] $text" -ForegroundColor Cyan }

try {
    Step 1 'Installing Prowlarr, Jackett and Node.js (winget)...'
    if (-not (Get-Command winget -ErrorAction SilentlyContinue)) { throw 'winget is missing. Install "App Installer" from the Microsoft Store, then run this again.' }
    foreach ($id in 'TeamProwlarr.Prowlarr', 'Jackett.Jackett', 'OpenJS.NodeJS.LTS') {
        winget list -e --id $id --accept-source-agreements *> $null
        if ($LASTEXITCODE -eq 0) { Write-Host "  $id is already installed" }
        else {
            winget install -e --id $id --accept-source-agreements --accept-package-agreements --silent
            if ($LASTEXITCODE -ne 0) { throw "winget could not install $id (code $LASTEXITCODE)" }
        }
    }
    $env:Path = [Environment]::GetEnvironmentVariable('Path', 'Machine') + ';' + [Environment]::GetEnvironmentVariable('Path', 'User')
    $node = (Get-Command node.exe -ErrorAction SilentlyContinue).Source
    if (-not $node) { $node = Join-Path $env:ProgramFiles 'nodejs\node.exe' }
    if (-not (Test-Path $node)) { throw "Node.js didn't install (no node.exe found)" }
    Write-Host "  Node: $(& $node --version)"

    Step 2 'Starting Prowlarr...'
    $svc = Get-Service -Name Prowlarr -ErrorAction SilentlyContinue
    if ($svc) {
        Set-Service Prowlarr -StartupType Automatic
        if ($svc.Status -ne 'Running') { Start-Service Prowlarr }
        Write-Host '  Prowlarr runs as a Windows service (starts with Windows)'
    } else {
        $exe = @("$env:ProgramData\Prowlarr\bin\Prowlarr.exe", "$env:ProgramFiles\Prowlarr\Prowlarr.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
        if (-not $exe) { throw 'Prowlarr installed, but Prowlarr.exe was not found' }
        if (-not (Get-Process Prowlarr -ErrorAction SilentlyContinue)) { Start-Process $exe }
        Write-Host "  Started $exe"
    }
    $cfg = "$env:ProgramData\Prowlarr\config.xml"
    for ($i = 0; $i -lt 90 -and -not (Test-Path $cfg); $i++) { Start-Sleep 2 }
    if (-not (Test-Path $cfg)) { throw "Prowlarr didn't create $cfg. Open http://localhost:9696 once, then run this again." }
    $apiKey = ([xml](Get-Content $cfg)).Config.ApiKey
    if (-not $apiKey) { throw 'No ApiKey in Prowlarr config.xml yet. Run this again in a minute.' }
    Write-Host '  Got the Prowlarr API key'

    # Jackett: its indexers become a Torznab feed for the addon (step 3 reads its key).
    $jsvc = Get-Service -Name Jackett -ErrorAction SilentlyContinue
    if ($jsvc) {
        Set-Service Jackett -StartupType Automatic
        if ($jsvc.Status -ne 'Running') { Start-Service Jackett }
        Write-Host '  Jackett runs as a Windows service (starts with Windows)'
    } else {
        $jexe = @("$env:ProgramData\Jackett\JackettTray.exe", "$env:ProgramData\Jackett\JackettConsole.exe") | Where-Object { Test-Path $_ } | Select-Object -First 1
        if ($jexe -and -not (Get-Process JackettTray, JackettConsole -ErrorAction SilentlyContinue)) { Start-Process $jexe }
    }
    for ($i = 0; $i -lt 45 -and -not (Test-Path "$env:ProgramData\Jackett\ServerConfig.json"); $i++) { Start-Sleep 2 }
    if (-not (Test-Path "$env:ProgramData\Jackett\ServerConfig.json")) { Write-Host "  Jackett hasn't started yet; run this again in a minute to add it." -ForegroundColor Yellow }

    Step 3 'Writing addon settings...'
    $envFile = Join-Path $here 'settings.cmd'
    $token = $null
    $torznab = ''
    if (Test-Path $envFile) {
        $m = Select-String -Path $envFile -Pattern '^set ADDON_TOKEN=(.+)$'
        if ($m) { $token = $m.Matches[0].Groups[1].Value.Trim() }
        # Keep Torznab feeds added by hand. In a .cmd file % is written %%.
        $m = Select-String -Path $envFile -Pattern '^set "?TORZNAB_URLS=([^"]*)"?$'
        if ($m) { $torznab = $m.Matches[0].Groups[1].Value.Trim().Replace('%%', '%') }
    }
    # Jackett installed too? Search all of its indexers as a Torznab feed.
    $jackettCfg = "$env:ProgramData\Jackett\ServerConfig.json"
    if (-not $torznab -and (Test-Path $jackettCfg)) {
        $j = Get-Content $jackettCfg -Raw | ConvertFrom-Json
        if ($j.APIKey) {
            $port = if ($j.Port) { $j.Port } else { 9117 }
            $torznab = "http://localhost:$port/api/v2.0/indexers/all/results/torznab/?apikey=$($j.APIKey)"
            Write-Host '  Found Jackett: its indexers will be searched too'
        }
    }
    if ($torznab) { Write-Host '  Torznab feeds: on' }
    if (-not $token) {
        $bytes = New-Object byte[] 24
        [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
        $token = ([Convert]::ToBase64String($bytes)).Replace('+', 'a').Replace('/', 'b').Replace('=', '')
    }
    @"
@echo off
set PROWLARR_URL=http://localhost:9696
set PROWLARR_API_KEY=$apiKey
set ADDON_TOKEN=$token
set PORT=7171
set MIN_SEEDERS=0
set INDEXER_IDS=
set "TORZNAB_URLS=$($torznab.Replace('%', '%%'))"
"@ | Set-Content -Encoding ASCII $envFile
    @"
@echo off
call "%~dp0settings.cmd"
"$node" "%~dp0server.mjs" >> "%~dp0addon.log" 2>&1
"@ | Set-Content -Encoding ASCII (Join-Path $here 'start-addon.cmd')
    # Only Administrators and SYSTEM can read the file that holds the keys.
    icacls $envFile /inheritance:r /grant:r "*S-1-5-32-544:F" "*S-1-5-18:F" | Out-Null

    Step 4 'Opening port 7171 for your home network...'
    Get-NetFirewallRule -DisplayName 'Bad Wolf addon' -ErrorAction SilentlyContinue | Remove-NetFirewallRule
    New-NetFirewallRule -DisplayName 'Bad Wolf addon' -Direction Inbound -Protocol TCP -LocalPort 7171 -Action Allow -Profile Private, Domain | Out-Null
    $public = Get-NetConnectionProfile | Where-Object { $_.NetworkCategory -eq 'Public' -and $_.IPv4Connectivity -ne 'Disconnected' }
    if ($public) {
        Write-Host "  Your network '$($public[0].Name)' is set to Public, so your phone can't reach this PC." -ForegroundColor Yellow
        Write-Host '  Fix: Settings > Network & internet > your Wi-Fi/Ethernet > Network profile type: Private.' -ForegroundColor Yellow
    }

    Step 5 'Making the addon start with Windows...'
    $action = New-ScheduledTaskAction -Execute 'cmd.exe' -Argument "/c `"$(Join-Path $here 'start-addon.cmd')`"" -WorkingDirectory $here
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $settings = New-ScheduledTaskSettingsSet -ExecutionTimeLimit ([TimeSpan]::Zero) -RestartCount 999 -RestartInterval (New-TimeSpan -Minutes 1) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries -StartWhenAvailable
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    Register-ScheduledTask -TaskName 'Bad Wolf addon' -Action $action -Trigger $trigger -Settings $settings -Principal $principal -Force | Out-Null
    Stop-ScheduledTask -TaskName 'Bad Wolf addon' -ErrorAction SilentlyContinue
    Get-CimInstance Win32_Process -Filter "Name='node.exe'" | Where-Object { $_.CommandLine -like '*server.mjs*' } | ForEach-Object { Stop-Process -Id $_.ProcessId -Force }
    Start-ScheduledTask -TaskName 'Bad Wolf addon'

    Step 6 'Checking it...'
    $ok = $false
    for ($i = 0; $i -lt 15 -and -not $ok; $i++) {
        Start-Sleep 1
        try { $ok = (Invoke-RestMethod http://localhost:7171/health -TimeoutSec 3).ok } catch {}
    }
    if (-not $ok) { throw "The addon didn't answer. See $(Join-Path $here 'addon.log')" }
    $m = Invoke-RestMethod "http://localhost:7171/$token/manifest.json"
    Write-Host "  Addon is running: $($m.name) $($m.version)"

    $ip = Get-NetIPAddress -AddressFamily IPv4 |
        Where-Object { $_.IPAddress -notlike '127.*' -and $_.IPAddress -notlike '169.254.*' -and $_.InterfaceAlias -notmatch 'vEthernet|Loopback|WSL|VirtualBox|VMware|Tailscale' -and $_.PrefixOrigin -in 'Dhcp', 'Manual' } |
        Select-Object -ExpandProperty IPAddress -First 1
    $link = "http://${ip}:7171/$token/manifest.json"
    $link | Set-Content -Encoding ASCII (Join-Path $here 'install-link.txt')
    Set-Clipboard $link

    Write-Host ''
    Write-Host 'All set.' -ForegroundColor Green
    Write-Host 'In Bad Wolf on your phone: Settings > Addons, paste this link, Install:'
    Write-Host "  $link" -ForegroundColor Green
    Write-Host '(It is copied to the clipboard and saved in install-link.txt.)'
    Write-Host ''
    Write-Host 'Next: add book indexers in Prowlarr (http://localhost:9696) and/or Jackett (http://localhost:9117).'
    Start-Process 'http://localhost:9696'
    if (Test-Path "$env:ProgramData\Jackett\ServerConfig.json") { Start-Process 'http://localhost:9117' }
} catch {
    Write-Host ''
    Write-Host "Setup stopped: $($_.Exception.Message)" -ForegroundColor Red
    Write-Host 'Fix that and run Setup.ps1 again; it picks up where it left off.'
}
