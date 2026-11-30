Set-StrictMode -Version Latest

# 合并字体（JetBrains Mono NFM + LXGW WenKai Mono，仅 WezTerm 使用）
# 发布在 milk2715093695/font-merge，每次部署读取 latest 的 SHA256SUMS 判断是否需要更新
$script:MergedFontFamily = "JBWenKaiMonoNFM"
$script:MergedFontAsset = "JBWenKaiMonoNFM-Medium.ttf"
$script:MergedFontLicenses = @("JetBrainsMono-OFL.txt", "LXGWWenKai-OFL.txt")
$script:MergedFontUrl = "https://github.com/milk2715093695/font-merge/releases/latest/download"

# 合并字体安装目录
function Get-MergedFontDir {
    Join-Path $env:LOCALAPPDATA "Microsoft\Windows\Fonts"
}

# 检查合并字体是否已安装
function Test-MergedFontAvailable {
    Test-Path (Join-Path (Get-MergedFontDir) $script:MergedFontAsset)
}

# 下载字体发布中的文本资产，失败返回 $null
function Get-MergedFontText {
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    try {
        return (Invoke-WebRequest -Uri "$script:MergedFontUrl/$Name" -UseBasicParsing).Content
    } catch {
        Write-WARNING "下载 $Name 失败：$($_.Exception.Message)"
        return $null
    }
}

# 注册用户字体并通知系统刷新
function Register-MergedFont {
    param(
        [Parameter(Mandatory)]
        [string]$FontPath
    )

    $registryPath = "HKCU:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Fonts"
    New-ItemProperty -Path $registryPath -Name "$script:MergedFontFamily (TrueType)" -Value $FontPath -PropertyType String -Force | Out-Null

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

# 安装或更新合并字体：与 release 最新 SHA256SUMS 比对，一致则跳过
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

    $expected = $null
    foreach ($line in ($sums -split "`r?`n")) {
        $fields = $line -split '\s+'
        if ($fields.Count -ge 2 -and $fields[1] -eq $script:MergedFontAsset) {
            $expected = $fields[0]
            break
        }
    }

    if (-not $expected) {
        Write-WARNING "校验和列表中没有 $script:MergedFontAsset，保留现有字体。"
        return
    }

    $target = Join-Path $fontDir $script:MergedFontAsset
    if ((Test-Path $target) -and ((Get-FileHash -Path $target -Algorithm SHA256).Hash -eq $expected)) {
        Write-SKIP "合并字体已是最新。"
        return
    }

    $tmpPath = Join-Path ([System.IO.Path]::GetTempPath()) $script:MergedFontAsset
    Write-STEP "下载合并字体：$script:MergedFontUrl/$script:MergedFontAsset"

    try {
        Invoke-WebRequest -Uri "$script:MergedFontUrl/$script:MergedFontAsset" -OutFile $tmpPath -UseBasicParsing
    } catch {
        Write-WARNING "下载合并字体失败，保留现有字体：$($_.Exception.Message)"
        return
    }

    $actual = (Get-FileHash -Path $tmpPath -Algorithm SHA256).Hash
    if ($actual -ne $expected) {
        Remove-Item $tmpPath -Force -ErrorAction SilentlyContinue
        throw "合并字体校验失败：期望 $expected，实际 $actual"
    }

    Move-Item -Path $tmpPath -Destination $target -Force

    # 字体只内嵌 OFL 声明，需随字体一起安装许可全文
    foreach ($license in $script:MergedFontLicenses) {
        try {
            Invoke-WebRequest -Uri "$script:MergedFontUrl/$license" -OutFile (Join-Path $fontDir $license) -UseBasicParsing
        } catch {
            Write-WARNING "下载 $license 失败，请自行保留许可文件。"
        }
    }

    Register-MergedFont -FontPath $target
    Write-SUCCESS "合并字体已更新：$target"
}

# 每次部署检查合并字体是否有新版本
function Update-MergedFont {
    param(
        [Parameter(Mandatory)]
        [hashtable]$DeployContext
    )

    Install-MergedFont -DeployContext $DeployContext
}

Export-ModuleMember -Function Test-MergedFontAvailable, Install-MergedFont, Update-MergedFont
