Set-StrictMode -Version Latest

function Get-WeaselDeployer {
    $patterns = @(
        (Join-Path $env:ProgramFiles "Rime\weasel-*\WeaselDeployer.exe")
    )
    if (${env:ProgramFiles(x86)}) {
        $patterns += (Join-Path ${env:ProgramFiles(x86)} "Rime\weasel-*\WeaselDeployer.exe")
    }

    foreach ($pattern in $patterns) {
        $found = Get-ChildItem -Path $pattern -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($found) {
            return $found.FullName
        }
    }

    return $null
}

function Test-Rime {
    return [bool](Get-WeaselDeployer)
}

function Install-Rime {
    param(
        [Parameter(Mandatory)]
        [hashtable]$DeployContext
    )

    Install-SoftwareKey -DeployContext $DeployContext -Key "rime.weasel"
}

function Initialize-RimeConfig {
    $configDir = Join-Path $REPO_ROOT "rime\config"
    if (Test-Path -LiteralPath (Join-Path $configDir ".git")) {
        return
    }

    Write-STEP "初始化 Rime 配置子模块"
    git -C $REPO_ROOT submodule update --init rime/config
    if ($LASTEXITCODE -ne 0) {
        throw "Rime 配置子模块初始化失败"
    }
}

function New-RimeRenderConfig {
    $configDir = Join-Path $REPO_ROOT "rime\config"
    $localDir = Join-Path $REPO_ROOT "rime\local"
    $outputDir = Join-Path $REPO_ROOT "generated\rime"

    if (-not (Test-Path -LiteralPath $localDir)) {
        throw "缺少 Rime 私有层：$localDir"
    }

    $python = Get-Command python -ErrorAction SilentlyContinue
    if (-not $python) {
        throw "未找到 python"
    }
    & $python.Source -c "import tomllib" 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "需要 Python 3.11+"
    }

    Write-STEP "更新 Rime 词库"
    & $python.Source (Join-Path $configDir "scripts\fetch-dicts.py")
    if ($LASTEXITCODE -ne 0) {
        throw "Rime 词库更新失败"
    }

    Write-STEP "渲染 Rime 用户目录"
    New-Item -ItemType Directory -Force -Path $outputDir | Out-Null

    $excludeDirs = @(
        (Join-Path $configDir ".git"),
        (Join-Path $configDir ".cache"),
        (Join-Path $configDir "build"),
        (Join-Path $configDir "sync"),
        (Join-Path $configDir "scripts"),
        "*.userdb"
    )
    $excludeFiles = @("user.yaml", "installation.yaml", "README.md", "LICENSE", ".gitignore", ".gitattributes")

    robocopy $configDir $outputDir /MIR /XD $excludeDirs /XF $excludeFiles /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) {
        throw "Rime 配置复制失败：$LASTEXITCODE"
    }

    robocopy $localDir $outputDir /E /NFL /NDL /NJH /NJS /NP | Out-Null
    if ($LASTEXITCODE -ge 8) {
        throw "Rime 私有层复制失败：$LASTEXITCODE"
    }
}

function New-RimeConfigLink {
    param(
        [Parameter(Mandatory)]
        [hashtable]$DeployContext
    )

    $target = Join-Path $env:APPDATA "Rime"
    $source = Join-Path $REPO_ROOT "generated\rime"
    if (-not (Test-Path -LiteralPath $source)) {
        throw "缺少 Rime 生成目录：$source"
    }

    New-SymbolicLink -DeployContext $DeployContext -TargetPath $target -SourcePath $source -Junction
}

function Update-Rime {
    $deployer = Get-WeaselDeployer
    if (-not $deployer) {
        throw "未找到 WeaselDeployer.exe"
    }

    Write-STEP "重新部署 Weasel"
    $proc = Start-Process -FilePath $deployer -ArgumentList "/deploy" -Wait -PassThru
    if ($proc.ExitCode -ne 0) {
        throw "Weasel 重新部署失败（exit=$($proc.ExitCode)）"
    }
}

Export-ModuleMember -Function Test-Rime, Install-Rime, Initialize-RimeConfig, New-RimeRenderConfig, New-RimeConfigLink, Update-Rime
