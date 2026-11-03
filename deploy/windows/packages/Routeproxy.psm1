Set-StrictMode -Version Latest

$script:RouteproxyDefaultReleaseRepo = "milk2715093695/routeproxy"

function Get-RouteproxyVersion {
    $versionFile = Join-Path $REPO_ROOT "routeproxy\VERSION"
    if (-not (Test-Path $versionFile -PathType Leaf)) {
        throw "routeproxy/VERSION 不存在：$versionFile"
    }

    $version = (Get-Content $versionFile -Raw).Trim()
    if ([string]::IsNullOrWhiteSpace($version)) {
        throw "routeproxy/VERSION 为空"
    }

    return $version
}

function Get-RouteproxyReleaseRepo {
    $repo = $env:ROUTEPROXY_RELEASE_REPO
    if ([string]::IsNullOrWhiteSpace($repo)) {
        $repo = $script:RouteproxyDefaultReleaseRepo
    }

    $parts = $repo -split '/', 2
    if ($parts.Count -ne 2 -or [string]::IsNullOrWhiteSpace($parts[0]) -or [string]::IsNullOrWhiteSpace($parts[1])) {
        throw "ROUTEPROXY_RELEASE_REPO 必须是 owner/repo：$repo"
    }

    return @{
        Owner = $parts[0]
        Repo  = $parts[1]
    }
}

function Get-RouteproxyBinaryPath {
    return Join-Path $HOME ".local\bin\routeproxy.exe"
}

function Get-RouteproxyInstalledVersion {
    param(
        [Parameter(Mandatory)]
        [string]$BinaryPath
    )

    if (-not (Test-Path $BinaryPath -PathType Leaf)) {
        return $null
    }

    try {
        $output = & $BinaryPath version 2>$null
    } catch {
        return $null
    }

    if ($LASTEXITCODE -ne 0) {
        return $null
    }

    $line = [string](@($output) | Select-Object -First 1)
    if ($line -notmatch '^routeproxy\s+(\S+)') {
        return $null
    }

    return $Matches[1]
}

# 检查 routeproxy 是否已安装且版本与 VERSION 一致
function Test-Routeproxy {
    try {
        $expected = Get-RouteproxyVersion
        $installed = Get-RouteproxyInstalledVersion -BinaryPath (Get-RouteproxyBinaryPath)
        return $installed -eq $expected
    } catch {
        return $false
    }
}

function Install-RouteproxyBinary {
    param(
        [Parameter(Mandatory)]
        [string]$Source,

        [Parameter(Mandatory)]
        [string]$Version
    )

    $destination = Get-RouteproxyBinaryPath
    $destinationDir = Split-Path -Parent $destination
    New-Item -ItemType Directory -Force -Path $destinationDir | Out-Null

    # Windows 按扩展名决定是否可执行；临时文件必须保留 .exe。
    $temporary = Join-Path $destinationDir "routeproxy.tmp.$PID.exe"
    Copy-Item -LiteralPath $Source -Destination $temporary -Force

    try {
        $installed = Get-RouteproxyInstalledVersion -BinaryPath $temporary
        if ($installed -ne $Version) {
            $actual = if ([string]::IsNullOrWhiteSpace($installed)) { "<unknown>" } else { $installed }
            throw "routeproxy 版本校验失败：期望 $Version，实际 $actual"
        }

        if (Test-Path $destination -PathType Leaf) {
            [IO.File]::Replace($temporary, $destination, $null)
        } else {
            Move-Item -LiteralPath $temporary -Destination $destination
        }
    } finally {
        if (Test-Path $temporary) {
            Remove-Item -LiteralPath $temporary -Force -ErrorAction SilentlyContinue
        }
    }

    Write-SUCCESS "已安装 routeproxy $Version（$destination）"
}

# 从 GitHub Release 下载 Windows 二进制并校验 SHA256
function Install-Routeproxy {
    param(
        [Parameter(Mandatory)]
        [hashtable]$DeployContext
    )

    $version = Get-RouteproxyVersion
    $release = Get-RouteproxyReleaseRepo
    $assetName = "routeproxy-$version-windows-x86_64.zip"
    $tag = "routeproxy-v$version"
    $tempDir = Join-Path ([IO.Path]::GetTempPath()) ("routeproxy-" + [guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Force -Path $tempDir | Out-Null

    try {
        $zipPath = Save-GitHubReleaseAsset `
            -Owner $release.Owner `
            -Repo $release.Repo `
            -Version $tag `
            -AssetName $assetName `
            -OutputDir $tempDir

        $sumsPath = Save-GitHubReleaseAsset `
            -Owner $release.Owner `
            -Repo $release.Repo `
            -Version $tag `
            -AssetName "SHA256SUMS" `
            -OutputDir $tempDir

        $expectedSha = $null
        $pattern = "^([0-9a-fA-F]{64})\s+\*?$([regex]::Escape($assetName))\s*$"
        foreach ($line in Get-Content -LiteralPath $sumsPath) {
            if ($line -match $pattern) {
                $expectedSha = $Matches[1].ToLowerInvariant()
                break
            }
        }
        if ([string]::IsNullOrWhiteSpace($expectedSha)) {
            throw "SHA256SUMS 中没有 $assetName"
        }

        $actualSha = (Get-FileHash -LiteralPath $zipPath -Algorithm SHA256).Hash.ToLowerInvariant()
        if ($actualSha -ne $expectedSha) {
            throw "routeproxy 校验失败：期望 $expectedSha，实际 $actualSha"
        }

        $extractDir = Join-Path $tempDir "extract"
        Expand-ZipArchive -ZipPath $zipPath -Destination $extractDir

        $binary = Get-ChildItem -LiteralPath $extractDir -Filter "routeproxy.exe" -File -Recurse |
            Select-Object -First 1
        if ($null -eq $binary) {
            throw "发布包中没有找到 routeproxy.exe"
        }

        Install-RouteproxyBinary -Source $binary.FullName -Version $version
    } finally {
        Remove-Item -LiteralPath $tempDir -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Initialize-RouteproxyRules {
    $submodule = Join-Path $REPO_ROOT "routeproxy\upstream\gfw-pac"
    if (Test-Path (Join-Path $submodule ".git")) {
        return
    }

    Push-Location $REPO_ROOT
    try {
        git submodule update --init routeproxy/upstream/gfw-pac 2>$null
        if ($LASTEXITCODE -ne 0) {
            Write-WARNING "git submodule 初始化失败，改用 git clone 兜底"
            if (Test-Path $submodule) {
                Remove-Item -LiteralPath $submodule -Recurse -Force
            }
            git clone --depth 1 https://github.com/zhiyi7/gfw-pac.git $submodule
        }
        if ($LASTEXITCODE -ne 0) {
            throw "routeproxy/gfw-pac 子模块初始化失败"
        }
    } finally {
        Pop-Location
    }
}

# 解析 rules check 输出中的计数
function Get-RouteproxyRulesCounts {
    param(
        [Parameter(Mandatory)]
        [string]$Summary
    )

    if ($Summary -notmatch 'direct=(\d+),\s*proxy=(\d+),\s*local_tlds=(\d+),\s*cidrs=(\d+)') {
        throw "无法解析 rules check 输出：$Summary"
    }

    $counts = @{
        Direct    = [int]$Matches[1]
        Proxy     = [int]$Matches[2]
        LocalTlds = [int]$Matches[3]
        Cidrs     = [int]$Matches[4]
    }
    return $counts
}

# 用 release 的 rules build/check 生成最终规则，并在替换前完成 dotfiles 策略校验
function Build-RouteproxyRules {
    param(
        [Parameter(Mandatory)]
        [string]$Binary,

        [Parameter(Mandatory)]
        [string]$Upstream,

        [Parameter(Mandatory)]
        [string]$Overrides,

        [Parameter(Mandatory)]
        [string]$Output
    )

    $upstreamFiles = @{
        Direct    = "direct-domains.txt"
        Proxy     = "proxy-domains.txt"
        LocalTlds = "local-tlds.txt"
        Cidrs     = "cidrs-cn.txt"
    }
    foreach ($name in $upstreamFiles.Values) {
        $path = Join-Path $Upstream $name
        if (-not (Test-Path -LiteralPath $path -PathType Leaf)) {
            throw "缺少上游文件：$path"
        }
    }

    $sha = (& git -C $Upstream rev-parse HEAD 2>$null)
    if ($LASTEXITCODE -ne 0 -or $sha -notmatch '^[0-9a-fA-F]{40}$') {
        throw "无法解析上游提交：$Upstream"
    }
    $updatedAt = (& git -C $Upstream log -1 --format=%cI 2>$null)
    if ($LASTEXITCODE -ne 0 -or [string]::IsNullOrWhiteSpace($updatedAt)) {
        throw "无法读取上游提交时间：$Upstream"
    }

    $outputDir = Split-Path -Parent $Output
    New-Item -ItemType Directory -Force -Path $outputDir | Out-Null
    if (Test-Path -LiteralPath $Output -PathType Leaf) {
        $existing = Get-Item -LiteralPath $Output -Force
        if ($existing.Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "规则输出不能是符号链接：$Output"
        }
    }

    $temp = "$Output.tmp.$PID"
    $arguments = @("rules", "build")
    $categories = @(
        @{ Flag = "--direct"; File = "direct-domains.txt" },
        @{ Flag = "--proxy"; File = "proxy-domains.txt" },
        @{ Flag = "--local-tlds"; File = "local-tlds.txt" },
        @{ Flag = "--cidrs"; File = "cidrs-cn.txt" }
    )
    foreach ($category in $categories) {
        $upstreamPath = Join-Path $Upstream $category.File
        $arguments += @($category.Flag, $upstreamPath)
        $overridePath = Join-Path $Overrides $category.File
        if (Test-Path -LiteralPath $overridePath -PathType Leaf) {
            $arguments += @($category.Flag, $overridePath)
        }
    }
    $arguments += @("--upstream-sha", $sha, "--updated-at", $updatedAt, "--output", $temp)

    try {
        & $Binary @arguments
        if ($LASTEXITCODE -ne 0) {
            throw "routeproxy rules build 失败"
        }

        $summary = (& $Binary rules check --file $temp 2>&1 | Out-String)
        if ($LASTEXITCODE -ne 0) {
            throw "routeproxy rules check 失败"
        }
        $counts = Get-RouteproxyRulesCounts -Summary $summary
        if ($counts.Direct -lt 100) { throw "direct 数量下限失败：$($counts.Direct) < 100" }
        if ($counts.Proxy -lt 20) { throw "proxy 数量下限失败：$($counts.Proxy) < 20" }
        if ($counts.LocalTlds -lt 1) { throw "local TLD 数量下限失败：$($counts.LocalTlds) < 1" }
        if ($counts.Cidrs -lt 5000) { throw "CIDR 数量下限失败：$($counts.Cidrs) < 5000" }

        $text = Get-Content -LiteralPath $temp -Raw
        foreach ($entry in @("baidu.com", "bilibili.com", "qq.com")) {
            if (-not $text.Contains("`"$entry`"")) {
                throw "缺少 direct 哨兵：$entry"
            }
        }
        foreach ($entry in @("youtube.com", "github.com", "x.com")) {
            if (-not $text.Contains("`"$entry`"")) {
                throw "缺少 proxy 哨兵：$entry"
            }
        }
        if (-not [string]::IsNullOrWhiteSpace($env:ROUTEPROXY_REQUIRED_DIRECT)) {
            foreach ($entry in ($env:ROUTEPROXY_REQUIRED_DIRECT -split '\s+')) {
                if (-not $text.Contains("`"$entry`"")) {
                    throw "缺少必含 direct：$entry"
                }
            }
        }

        $maxBytes = 4194304
        if (-not [string]::IsNullOrWhiteSpace($env:ROUTEPROXY_RULES_MAX_BYTES)) {
            $parsed = 0
            if (-not [int]::TryParse($env:ROUTEPROXY_RULES_MAX_BYTES, [ref]$parsed) -or $parsed -le 0) {
                throw "ROUTEPROXY_RULES_MAX_BYTES 必须是正整数"
            }
            $maxBytes = $parsed
        }
        $size = (Get-Item -LiteralPath $temp).Length
        if ($size -gt $maxBytes) {
            throw "规则快照过大：$size > $maxBytes 字节"
        }

        if (Test-Path -LiteralPath $Output -PathType Leaf) {
            [IO.File]::Replace($temp, $Output, $null)
        } else {
            Move-Item -LiteralPath $temp -Destination $Output
        }
        Write-SUCCESS "规则快照: $Output (direct=$($counts.Direct), proxy=$($counts.Proxy), local_tlds=$($counts.LocalTlds), cidrs=$($counts.Cidrs), bytes=$size)"
    } finally {
        if (Test-Path -LiteralPath $temp) {
            Remove-Item -LiteralPath $temp -Force -ErrorAction SilentlyContinue
        }
    }
}

# 渲染 Windows 配置，生成最终规则快照
function Render-RouteproxyTask {
    param(
        [Parameter(Mandatory)]
        [hashtable]$DeployContext
    )

    $binary = Get-RouteproxyBinaryPath
    if (-not (Test-Path $binary -PathType Leaf)) {
        throw "routeproxy 未安装：$binary"
    }

    Initialize-RouteproxyRules

    $generatedDir = Join-Path $REPO_ROOT "generated\routeproxy"
    New-Item -ItemType Directory -Force -Path $generatedDir | Out-Null

    $templatePath = Join-Path $REPO_ROOT "routeproxy\config\windows.toml"
    $configPath = Join-Path $generatedDir "config.toml"
    $template = Get-Content -LiteralPath $templatePath -Raw
    $homeForConfig = $HOME.Replace('\', '/')
    $rendered = $template.Replace('__HOME__', $homeForConfig)
    [IO.File]::WriteAllText($configPath, $rendered, [Text.UTF8Encoding]::new($false))

    # overrides 只在生成时作为输入，不复制到 generated/。
    $sourceOverrides = Join-Path $REPO_ROOT "routeproxy\rules\user-overrides"
    $upstream = Join-Path $REPO_ROOT "routeproxy\upstream\gfw-pac"
    $rulesPath = Join-Path $generatedDir "rules.toml"
    Build-RouteproxyRules `
        -Binary $binary `
        -Upstream $upstream `
        -Overrides $sourceOverrides `
        -Output $rulesPath
}

# 创建配置链接（symlink 失败时回退 Junction）并注册登录触发计划任务
function New-RouteproxyConfigLink {
    param(
        [Parameter(Mandatory)]
        [hashtable]$DeployContext
    )

    $target = Join-Path $HOME ".config\routeproxy"
    $source = Join-Path $REPO_ROOT "generated\routeproxy"
    if (-not (Test-Path $source -PathType Container)) {
        throw "routeproxy 配置尚未渲染：$source"
    }

    if (-not (Test-TargetExists $target)) {
        $parent = Split-Path -Parent $target
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
        try {
            New-Item -ItemType SymbolicLink -Path $target -Target $source -ErrorAction Stop | Out-Null
            Write-SUCCESS "已创建符号链接：$target -> $source"
        } catch {
            Write-WARNING "符号链接创建失败，回退为目录联接：$target"
            New-Item -ItemType Junction -Path $target -Target $source -ErrorAction Stop | Out-Null
            Write-SUCCESS "已创建目录联接：$target -> $source"
        }
    } else {
        New-SymbolicLink -DeployContext $DeployContext -TargetPath $target -SourcePath $source
    }

    $binary = Get-RouteproxyBinaryPath
    $config = Join-Path $target "config.toml"
    Register-AutostartTask `
        -DeployContext $DeployContext `
        -Name "routeproxy" `
        -Execute $binary `
        -Argument @("run", "--config", "`"$config`"") `
        -Description "routeproxy 本地转发代理" `
        -RestartOnFailure
}

Export-ModuleMember -Function Test-Routeproxy, Install-Routeproxy, Render-RouteproxyTask, New-RouteproxyConfigLink
