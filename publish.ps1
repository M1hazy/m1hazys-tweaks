# M1hazys Tweaks publisher. First run makes your signing key. Later runs sign an update.
$ErrorActionPreference = 'Stop'
try {
    $keyDir = Join-Path $env:LOCALAPPDATA 'M1hazysKey'
    $keyFile = Join-Path $keyDir 'private.key'
    $rsa = New-Object Security.Cryptography.RSACryptoServiceProvider 3072
    $rsa.PersistKeyInCsp = $false
    if (Test-Path -LiteralPath $keyFile) {
        $secure = Get-Content -LiteralPath $keyFile -Raw | ForEach-Object { $_.Trim() } | ConvertTo-SecureString
        $rsa.FromXmlString((New-Object Net.NetworkCredential('', $secure)).Password)
    } else {
        New-Item -ItemType Directory -Path $keyDir -Force | Out-Null
        # encrypted so only your Windows account can read it
        ConvertTo-SecureString $rsa.ToXmlString($true) -AsPlainText -Force | ConvertFrom-SecureString | Set-Content -LiteralPath $keyFile
        Write-Host 'Made your private key. Never share or upload anything in:' $keyDir
    }
    $app = Join-Path $PSScriptRoot 'app.ps1'
    $fx = Join-Path $PSScriptRoot 'fx.cs'
    if ((Test-Path -LiteralPath $app) -and (Test-Path -LiteralPath $fx)) {
        $version = [int](Read-Host 'New version number (higher than last time)')
        $notes = Read-Host 'What changed'
        $json = @{ version = $version; notes = $notes
                   app = [Convert]::ToBase64String([IO.File]::ReadAllBytes($app))
                   fx = [Convert]::ToBase64String([IO.File]::ReadAllBytes($fx)) } | ConvertTo-Json
        $bytes = [Text.Encoding]::UTF8.GetBytes($json)
        $out = Join-Path $PSScriptRoot 'upload'
        New-Item -ItemType Directory -Path $out -Force | Out-Null
        [IO.File]::WriteAllBytes((Join-Path $out 'update.json'), $bytes)
        [IO.File]::WriteAllText((Join-Path $out 'update.sig'), [Convert]::ToBase64String($rsa.SignData($bytes, 'SHA256')))
        Write-Host 'Done. Upload both files in the "upload" folder to your GitHub repo.'
    } else {
        $public = $rsa.ToXmlString($false)
        Write-Host "`nYour PUBLIC key (safe to share):`n`n$public`n"
        Set-Clipboard -Value $public
        Write-Host 'It is copied. Paste it into the chat.'
    }
} catch { Write-Host "Error: $($_.Exception.Message)" }
Read-Host 'Press Enter to close'
