Set-StrictMode -Version Latest

# 判断目标是否存在
function Test-TargetExists {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    if (Test-Path -LiteralPath $Path) {
        return $true
    }

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    return ($null -ne $item)
}

# 判断目标是否为符号链接或 junction
function Test-SymbolicLink {
    param(
        [Parameter(Mandatory)]
        [string]$Path
    )

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if ($null -eq $item) {
        return $false
    }

    if (-not [string]::IsNullOrEmpty($item.LinkType)) {
        return $true
    }

    return [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)
}

# 判断目标链接是否已经指向源路径
function Test-SameSymbolicLink {
    param(
        [Parameter(Mandatory)]
        [string]$TargetPath,

        [Parameter(Mandatory)]
        [string]$SourcePath
    )

    if (-not (Test-SymbolicLink $TargetPath)) {
        return $false
    }

    $item = Get-Item -LiteralPath $TargetPath -Force
    $linkTarget = @($item.Target) -join ""

    if ($linkTarget -eq $SourcePath) {
        return $true
    }

    try {
        $targetResolved = (Resolve-Path -LiteralPath $TargetPath).ProviderPath
        $sourceResolved = (Resolve-Path -LiteralPath $SourcePath).ProviderPath
        return [string]::Equals($targetResolved, $sourceResolved, [StringComparison]::OrdinalIgnoreCase)
    } catch {
        return $false
    }
}

# 生成不冲突的备份路径
function Get-BackupPath {
    param(
        [Parameter(Mandatory)]
        [string]$TargetPath
    )

    $timestamp = Get-Date -Format "yyyyMMdd-HHmmss"
    $basePath = "$TargetPath.bak.$timestamp"
    $backupPath = $basePath
    $index = 1

    while (Test-TargetExists $backupPath) {
        $backupPath = "$basePath.$index"
        $index++
    }

    return $backupPath
}

# 备份已有目标
function Backup-Target {
    param(
        [Parameter(Mandatory)]
        [string]$TargetPath
    )

    $backupPath = Get-BackupPath $TargetPath
    Move-Item -LiteralPath $TargetPath -Destination $backupPath
    Write-SUCCESS "已备份：$TargetPath -> $backupPath"
}

# 删除已有目标
function Remove-Target {
    param(
        [Parameter(Mandatory)]
        [string]$TargetPath
    )

    $item = Get-Item -LiteralPath $TargetPath -Force -ErrorAction SilentlyContinue
    if ($item -and ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        if ($item.PSIsContainer) {
            [IO.Directory]::Delete($TargetPath)
        } else {
            [IO.File]::Delete($TargetPath)
        }
    } else {
        Remove-Item -LiteralPath $TargetPath -Recurse -Force
    }
    Write-SUCCESS "已删除：$TargetPath"
}

# 创建符号链接或 junction
function New-Link {
    param(
        [Parameter(Mandatory)]
        [string]$TargetPath,

        [Parameter(Mandatory)]
        [string]$SourcePath,

        [switch]$Junction
    )

    $parent = Split-Path -Parent $TargetPath
    if (-not [string]::IsNullOrWhiteSpace($parent)) {
        New-Item -ItemType Directory -Force -Path $parent | Out-Null
    }

    if ($Junction) {
        New-Item -ItemType Junction -Path $TargetPath -Target $SourcePath | Out-Null
        Write-SUCCESS "已创建 junction：$TargetPath -> $SourcePath"
        return
    }

    New-Item -ItemType SymbolicLink -Path $TargetPath -Target $SourcePath | Out-Null
    Write-SUCCESS "已创建符号链接：$TargetPath -> $SourcePath"
}

# 创建或更新符号链接
function New-SymbolicLink {
    param (
        [Parameter(Mandatory)]
        [hashtable]$DeployContext,

        [string]$TargetPath,
        [string]$SourcePath,
        [switch]$Junction
    )

    # 先处理已正确链接的情况，避免重复删除或备份
    Write-STEP "准备创建链接"
    Write-PLAIN "    目标 (target)：$TargetPath -> 源 (source)：$SourcePath"
    Write-PLAIN ""

    if (Test-SameSymbolicLink -TargetPath $TargetPath -SourcePath $SourcePath) {
        Write-SKIP "目标已经是指向同一源的符号链接，跳过：$TargetPath"
        return
    }

    if (Test-TargetExists $TargetPath) {
        $action = Resolve-ConfigAction -DeployContext $DeployContext

        # replace-link 只替换旧链接，普通文件和目录仍保留为备份
        switch ($action) {
            "backup" {
                Backup-Target $TargetPath
                New-Link -TargetPath $TargetPath -SourcePath $SourcePath -Junction:$Junction
            }
            "replace" {
                Remove-Target $TargetPath
                New-Link -TargetPath $TargetPath -SourcePath $SourcePath -Junction:$Junction
            }
            "replace-link" {
                if (Test-SymbolicLink $TargetPath) {
                    Remove-Target $TargetPath
                } else {
                    Backup-Target $TargetPath
                }
                New-Link -TargetPath $TargetPath -SourcePath $SourcePath -Junction:$Junction
            }
            "skip" {
                Write-SKIP "跳过：$TargetPath"
            }
        }
        return
    }

    New-Link -TargetPath $TargetPath -SourcePath $SourcePath -Junction:$Junction
}

Export-ModuleMember -Function New-SymbolicLink, Test-TargetExists
