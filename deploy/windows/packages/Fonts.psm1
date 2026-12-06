Set-StrictMode -Version Latest

# 合并字体：WezTerm 用 NF Medium，Rime 用 NF SemiBold
$script:MergedFonts = @(
    @{ Asset = "JBWenKaiNF-Medium.ttf"; Family = "JBWenKaiNerdFont" },
    @{ Asset = "JBWenKaiNF-SemiBold.ttf"; Family = "JBWenKaiNerdFont" }
)
$script:MergedFontLicenses = @("JetBrainsMono-OFL.txt", "LXGWWenKai-OFL.txt")
$script:MergedFontUrl = "https://github.com/milk2715093695/font-merge/releases/latest/download"

function Get-MergedFontDir {
    Join-Path $env:LOCALAPPDATA "Microsoft\Windows\Fonts"
}

function Test-MergedFontAvailable {
    $fontDir = Get-MergedFontDir
    foreach ($font in $script:MergedFonts) {
        if (-not (Test-Path (Join-Path $fontDir $font.Asset))) {
            return $false
        }
    }
    return $true
}

function Get-MergedFontText {
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    try {
        $response = Invoke-WebRequest -Uri "$script:MergedFontUrl/$Name" -UseBasicParsing
        if ($response.Content -is [byte[]]) {
            return [System.Text.Encoding]::UTF8.GetString($response.Content)
        }
        return $response.Content
    } catch {
        Write-WARNING "下载 $Name 失败：$($_.Exception.Message)"
        return $null
    }
}

function Register-MergedFont {
    param(
        [Parameter(Mandatory)]
        [string]$Family,

        [Parameter(Mandatory)]
        [string]$Style,

        [Parameter(Mandatory)]
        [string]$FontPath
    )

    $registryPath = "HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts"
    New-ItemProperty -Path $registryPath -Name "$Family $Style (TrueType)" -Value $FontPath -PropertyType String -Force | Out-Null

    if (-not ("Win32.FontHelper" -as [type])) {
        Add-Type -Namespace Win32 -Name FontHelper -MemberDefinition @'
[DllImport("gdi32.dll")]
public static extern int AddFontResourceW(string path);

[DllImport("user32.dll")]
public static extern System.IntPtr SendMessage(System.IntPtr hWnd, uint msg, System.IntPtr wParam, System.IntPtr lParam);
'@
    }

    [Win32.FontHelper]::AddFontResourceW($FontPath) | Out-Null
    [Win32.FontHelper]::SendMessage([System.IntPtr]0xffff, 0x001D, [System.IntPtr]::Zero, [System.IntPtr]::Zero) | Out-Null
}

function Install-MergedFont {
    param(
        [Parameter(Mandatory)]
        [hashtable]$DeployContext
    )

    $fontDir = Get-MergedFontDir
    if (-not (Test-Path $fontDir)) {
        New-Item -ItemType Directory -Path $fontDir -Force | Out-Null
    }

    $sums = Get-MergedFontText -Name "SHA256SUMS"
    if (-not $sums) {
        return
    }

    $expectedMap = @{}
    foreach ($line in ($sums -split "`r?`n")) {
        $fields = $line.Trim() -split '\s+'
        if ($fields.Count -ge 2) {
            $expectedMap[$fields[1]] = $fields[0]
        }
    }

    $updated = 0
    foreach ($font in $script:MergedFonts) {
        $expected = $expectedMap[$font.Asset]
        if (-not $expected) {
            throw "校验和列表中没有 $($font.Asset)"
        }

        $target = Join-Path $fontDir $font.Asset
        if ((Test-Path $target) -and ((Get-FileHash -Path $target -Algorithm SHA256).Hash -eq $expected)) {
            continue
        }

        $tmpPath = Join-Path ([System.IO.Path]::GetTempPath()) $font.Asset
        Write-STEP "下载字体：$script:MergedFontUrl/$($font.Asset)"

        try {
            Invoke-WebRequest -Uri "$script:MergedFontUrl/$($font.Asset)" -OutFile $tmpPath -UseBasicParsing
        } catch {
            Write-WARNING "下载 $($font.Asset) 失败，保留现有字体：$($_.Exception.Message)"
            continue
        }

        $actual = (Get-FileHash -Path $tmpPath -Algorithm SHA256).Hash
        if ($actual -ne $expected) {
            Remove-Item $tmpPath -Force -ErrorAction SilentlyContinue
            throw "字体校验失败：$($font.Asset) 期望 $expected，实际 $actual"
        }

        Move-Item -Path $tmpPath -Destination $target -Force
        $style = [IO.Path]::GetFileNameWithoutExtension($font.Asset) -replace '^.*-', ''
        Register-MergedFont -Family $font.Family -Style $style -FontPath $target
        Write-SUCCESS "字体已更新：$target"
        $updated++
    }

    if ($updated -eq 0) {
        Write-SKIP "合并字体已是最新。"
        return
    }

    foreach ($license in $script:MergedFontLicenses) {
        try {
            Invoke-WebRequest -Uri "$script:MergedFontUrl/$license" -OutFile (Join-Path $fontDir $license) -UseBasicParsing
        } catch {
            Write-WARNING "下载 $license 失败，请自行保留许可文件。"
        }
    }
}

function Update-MergedFont {
    param(
        [Parameter(Mandatory)]
        [hashtable]$DeployContext
    )

    Install-MergedFont -DeployContext $DeployContext
}

Export-ModuleMember -Function Test-MergedFontAvailable, Install-MergedFont, Update-MergedFont
