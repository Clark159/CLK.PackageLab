param(
    [switch]$Pause,
    [switch]$Update,
    [string[]]$Type = @('Maven', 'NPM', 'NuGet', 'PyPI')
)
Set-Location -Path $PSScriptRoot
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# ===== Variables =====
$Type = @($Type | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })   # 支援 -Type Maven,NPM
# 實際執行四支 resolve 腳本 (使用各資料夾的套件引用檔)，比對輸出內容與 Tests/expected 是否一致
# -Update：確認輸出正確後，以本次結果更新 Tests/expected
$rootPath     = Split-Path $PSScriptRoot -Parent
$expectedPath = Join-Path $PSScriptRoot 'expected'
$typeMap      = [ordered]@{
    Maven = @{ script = 'maven-resolve-packages.ps1'; input = 'pom.xml' }
    NPM   = @{ script = 'npm-resolve-packages.ps1';   input = 'package.json' }
    NuGet = @{ script = 'nuget-resolve-packages.ps1'; input = 'package.csproj' }
    PyPI  = @{ script = 'pypi-resolve-packages.ps1';  input = 'requirements.txt' }
}
$outputList = @(
    @{ file = 'package-adding.txt';   description = '需新套件審查' }
    @{ file = 'package-updating.txt'; description = '需升級套件版本' }
    @{ file = 'package-license.txt';  description = '需確認授權' }
)
$script:passCount = 0
$script:failCount = 0


# ===== Functions =====
# 比對結果
function Assert-Equal($expected, $actual, [string]$message) {
    if ("$expected" -ceq "$actual") {
        $script:passCount++
    } else {
        $script:failCount++
        Write-Host "[FAIL] $message"
        Write-Host "       expected: '$expected'"
        Write-Host "       actual  : '$actual'"
    }
}

# 比對檔案內容 (逐行)
function Assert-FileEqual([string[]]$expectedList, [string[]]$actualList, [string]$message) {
    $diffList = @(Compare-Object @($expectedList | Where-Object { $_ }) @($actualList | Where-Object { $_ }) -CaseSensitive -SyncWindow 100000)
    if ($diffList.Count -eq 0) {
        $script:passCount++
    } else {
        $script:failCount++
        Write-Host "[FAIL] $message"
        foreach ($diff in $diffList) {
            $mark = $(if ($diff.SideIndicator -eq '<=') { '缺少' } else { '多出' })
            Write-Host "       $mark $($diff.InputObject)"
        }
    }
}

# 讀取檔案 (不存在時回傳空陣列)
function Read-Lines([string]$path) {
    if (-not (Test-Path $path)) { return @() }
    return @(Get-Content $path -Encoding UTF8 | Where-Object { $_ })
}


# ===== Tests =====
foreach ($typeName in $Type) {
    $typeInfo = $typeMap[$typeName]
    if (-not $typeInfo) {
        Write-Host "[ERROR] 未知的類型: $typeName"
        $script:failCount++
        continue
    }
    Write-Host "[INFO] 執行 $typeName ..."

    # 建立暫存資料夾，放入腳本與套件引用檔
    $workPath = Join-Path ([System.IO.Path]::GetTempPath()) ("resolve-tests-$typeName-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $workPath | Out-Null
    Copy-Item (Join-Path $rootPath "$typeName\$($typeInfo.script)"), (Join-Path $rootPath "$typeName\$($typeInfo.input)") $workPath
    if ($typeName -eq 'NuGet') {
        $nugetExe = Join-Path $rootPath 'NuGet\nuget.exe'
        if (-not (Test-Path $nugetExe)) { $nugetExe = (Get-Command nuget.exe -ErrorAction SilentlyContinue).Source }
        if (-not $nugetExe) {
            Write-Host "[ERROR] 找不到 nuget.exe"
            $script:failCount++
            Remove-Item $workPath -Recurse -Force
            continue
        }
        Copy-Item $nugetExe $workPath
    }

    try {
        $failCountBefore = $script:failCount

        # 執行腳本
        $logPath = Join-Path $workPath 'resolve.log'
        & powershell.exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $workPath $typeInfo.script) *> $logPath
        $exitCode = $LASTEXITCODE
        $logList  = Read-Lines $logPath

        # 更新 expected
        if ($Update) {
            $typeExpectedPath = Join-Path $expectedPath $typeName
            New-Item -ItemType Directory -Path $typeExpectedPath -Force | Out-Null
            foreach ($output in $outputList) {
                Set-Content (Join-Path $typeExpectedPath $output.file) -Value (Read-Lines (Join-Path $workPath $output.file)) -Encoding UTF8
            }
            Write-Host "[INFO] 已更新 expected\$typeName"
        }

        # 比對輸出檔案與畫面訊息
        $licenseCount = 0
        foreach ($output in $outputList) {
            $expectedList = Read-Lines (Join-Path $expectedPath "$typeName\$($output.file)")
            $actualList   = Read-Lines (Join-Path $workPath $output.file)
            Assert-Equal $true (Test-Path (Join-Path $workPath $output.file)) "$typeName 已產生 $($output.file)"
            Assert-FileEqual $expectedList $actualList "$typeName $($output.file) 內容"

            $expectedMessage = $(if ($expectedList.Count -gt 0) { "[INFO] 已建立 $($output.file) ($($expectedList.Count)個套件$($output.description))" } else { "[INFO] 已建立 $($output.file)" })
            $actualMessage   = @($logList | Where-Object { $_ -like "``[INFO``] 已建立 $($output.file)*" }) -join ' / '
            Assert-Equal $expectedMessage $actualMessage "$typeName $($output.file) 畫面訊息"
            if ($output.file -eq 'package-license.txt') { $licenseCount = $expectedList.Count }
        }

        # 不逐筆列出授權、exit code
        Assert-Equal 0 @($logList | Where-Object { $_ -match '授權不在允許清單' }).Count "$typeName 畫面不逐筆列出授權"
        Assert-Equal $(if ($licenseCount -gt 0) { 1 } else { 0 }) $exitCode "$typeName exit code"
        Assert-Equal $(if ($licenseCount -gt 0) { 0 } else { 1 }) @($logList | Where-Object { $_ -eq '[SUCCESS] 所有作業已完成' }).Count "$typeName SUCCESS 訊息"

        # 失敗時顯示腳本輸出的最後 20 行
        if ($script:failCount -gt $failCountBefore) {
            Write-Host "[INFO] $typeName 腳本輸出 (最後 20 行):"
            $logList | Select-Object -Last 20 | ForEach-Object { Write-Host "       $_" }
        }
    } finally {
        Remove-Item $workPath -Recurse -Force -ErrorAction SilentlyContinue
    }
}


# ===== End =====
Write-Host "[RESULT] PASS: $script:passCount, FAIL: $script:failCount"
if ($script:failCount -eq 0) {
    Write-Host '[SUCCESS] 所有測試通過'
}
if ($Pause) {
    Write-Host
    Write-Host '按任意鍵繼續...'
    $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
}
exit [Math]::Min($script:failCount, 1)
