param(
    [switch]$Pause
)
Set-Location -Path $PSScriptRoot
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# ===== Variables =====
# 從四支 resolve 腳本擷取「授權掃描區塊」原封不動執行 (搭配測試資料)，驗證輸出內容
$rootPath     = Split-Path $PSScriptRoot -Parent
$baseCommit   = 'ad5f06b'   # 加入授權掃描前的版本
$scriptMap    = [ordered]@{
    Maven = "$rootPath\Maven\maven-resolve-packages.ps1"
    NPM   = "$rootPath\NPM\npm-resolve-packages.ps1"
    NuGet = "$rootPath\NuGet\nuget-resolve-packages.ps1"
    PyPI  = "$rootPath\PyPI\pypi-resolve-packages.ps1"
}
$script:passCount = 0
$script:failCount = 0


# ===== Functions (測試用) =====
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

# 擷取腳本內的程式區塊
function Get-ScriptBlockText([string]$path) {
    $content  = (Get-Content $path -Raw -Encoding UTF8) -replace "`r`n", "`n"
    $license  = [regex]::Match($content, '(?s)\n(    # 建立 package-license\.txt .*?\n    \}\n)(?=    Write-Host "\[INFO\] -{10,})').Groups[1].Value
    $allow    = [regex]::Match($license, '(?s)(    \$licenseAllowList = @\(\n.*?\n    \)\n)').Groups[1].Value
    $short    = [regex]::Match($license, '(?s)(    \$licenseShortList = \[ordered\]@\{\n.*?\n    \}\n)').Groups[1].Value
    $check    = [regex]::Match($license, '(?s)(        # 授權簡寫並判斷是否在允許清單內.*)').Groups[1].Value
    $adding   = [regex]::Match($content, '(?s)\n(    if \(\$addingList\.Count -gt 0\) \{\n.*?\n    \}\n)').Groups[1].Value
    $updating = [regex]::Match($content, '(?s)\n(    if \(\$updatingList\.Count -gt 0\) \{\n.*?\n    \}\n)').Groups[1].Value
    return @{ content = $content; license = $license; allow = $allow; short = $short; check = $check; adding = $adding; updating = $updating }
}

# 解析 package-license.txt 的一行 → '類型|授權|套件'
function ConvertFrom-LicenseLine([string]$line) {
    $parts = $line -split ' \| ', 2
    $left  = $parts[0] -split '\s+', 2
    return "$($left[0])|$($left[1].Trim())|$($parts[1])"
}

# 建立暫存資料夾
function New-TempDirectory {
    $path = Join-Path ([System.IO.Path]::GetTempPath()) ("license-tests-" + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $path | Out-Null
    return $path
}

# XML 跳脫
function ConvertTo-XmlText([string]$text) {
    return [System.Security.SecurityElement]::Escape($text)
}

# 依類型建立測試資料，caseList 每一項: @{ id = 套件名稱; license = 授權字串 } 或 @{ id; raw = 類型專用的原始內容 }
# 設定區塊需要的變數 (script scope)，回傳 id 對應的套件名稱
function New-Fixture([string]$typeName, [string]$workPath, $caseList, $addingIdList = @(), $updatingIdList = @()) {
    $nameList = [ordered]@{}
    switch ($typeName) {
        'Maven' {
            $script:allList = @(foreach ($case in $caseList) {
                $directoryPath = Join-Path $workPath ".m2\test\$($case.id)\1.0"
                New-Item -ItemType Directory -Path $directoryPath -Force | Out-Null
                $body = $(if ($null -ne $case.raw) { $case.raw } elseif ($case.license) { "<licenses><license><name>$(ConvertTo-XmlText $case.license)</name></license></licenses>" } else { '' })
                Set-Content (Join-Path $directoryPath "$($case.id)-1.0.pom") -Value "<?xml version=""1.0"" encoding=""UTF-8""?><project xmlns=""http://maven.apache.org/POM/4.0.0"">$body</project>" -Encoding UTF8
                $nameList[$case.id] = "test:$($case.id):jar:1.0"
                [PSCustomObject]@{ GroupId = 'test'; ArtifactId = $case.id; Packaging = 'jar'; Classifier = ''; Version = '1.0' }
            })
            $script:addingContent = @($addingIdList | ForEach-Object { $nameList[$_] })
            $script:updatingList  = [System.Collections.Generic.List[string]]::new()
            $updatingIdList | ForEach-Object { $script:updatingList.Add($nameList[$_]) }
        }
        'NPM' {
            $entryList = foreach ($case in $caseList) {
                $raw = $(if ($null -ne $case.raw) { $case.raw } elseif ($case.license) { '{"license":' + (ConvertTo-Json $case.license) + '}' } else { '{}' })
                $nameList[$case.id] = "$($case.id)@1.0.0"
                '"node_modules/' + $case.id + '":' + ($raw -replace '^\{', '{"version":"1.0.0",' -replace ',\}$', '}')
            }
            $script:lockJson      = ('{"packages":{"__root__":{"name":"root"},' + ($entryList -join ',') + '}}') | ConvertFrom-Json
            $script:allList       = @($caseList | ForEach-Object { @{ name = $_.id; version = '1.0.0' } })
            $script:npmSourceList = @(@{ id = 'none'; url = 'http://127.0.0.1:9/' })
            $script:addingList    = [System.Collections.Generic.List[object]]::new()
            $addingIdList | ForEach-Object { $script:addingList.Add(@{ name = $_; version = '1.0.0' }) }
            $script:updatingList  = [System.Collections.Generic.List[string]]::new()
            $updatingIdList | ForEach-Object { $script:updatingList.Add("$_@1.0.0") }
        }
        'NuGet' {
            foreach ($case in $caseList) {
                $directoryPath = Join-Path $workPath "nuget_caches\$($case.id.ToLower())\1.0.0"
                New-Item -ItemType Directory -Path $directoryPath -Force | Out-Null
                $body    = $(if ($null -ne $case.raw) { $case.raw } elseif ($case.license) { "<license type=""expression"">$(ConvertTo-XmlText $case.license)</license>" } else { '' })
                $version = $(if ($case.version) { $case.version } else { '1.0.0' })
                Set-Content (Join-Path $directoryPath "$($case.id.ToLower()).nuspec") -Value "<?xml version=""1.0"" encoding=""utf-8""?><package xmlns=""http://schemas.microsoft.com/packaging/2013/05/nuspec.xsd""><metadata><id>$($case.id)</id><version>$version</version>$body</metadata></package>" -Encoding UTF8
                $nameList[$case.id] = "$($case.id) $(if ($case.label) { $case.label } else { '1.0.0' })"
            }
            $script:allList      = @($caseList | ForEach-Object { [PSCustomObject]@{ name = $_.id; version = $(if ($_.label) { $_.label } else { '1.0.0' }) } })
            $script:addingList   = [System.Collections.Generic.List[object]]::new()
            $addingIdList | ForEach-Object { $script:addingList.Add([PSCustomObject]@{ name = $_; version = '1.0.0' }) }
            $script:updatingList = [System.Collections.Generic.List[string]]::new()
            $updatingIdList | ForEach-Object { $script:updatingList.Add("$_ 1.0.0") }
        }
        'PyPI' {
            $itemList = foreach ($case in $caseList) {
                $raw = $(if ($null -ne $case.raw) { $case.raw } elseif ($case.license) { '{"license_expression":' + (ConvertTo-Json $case.license) + '}' } else { '{}' })
                $nameList[$case.id] = "$($case.id)==1.0"
                '{"metadata":' + ($raw -replace '^\{', ('{"name":"' + $case.id + '","version":"1.0",') -replace ',\}$', '}') + '}'
            }
            $script:lockJson     = ('{"install":[' + ($itemList -join ',') + ']}') | ConvertFrom-Json
            $script:allList      = @($caseList | ForEach-Object { @{ name = $_.id; version = '1.0' } })
            $script:addingList   = [System.Collections.Generic.List[string]]::new()
            $addingIdList | ForEach-Object { $script:addingList.Add("$_==1.0") }
            $script:updatingList = [System.Collections.Generic.List[string]]::new()
            $updatingIdList | ForEach-Object { $script:updatingList.Add("$_==1.0") }
        }
    }
    return $nameList
}

# 執行授權掃描區塊，回傳 package-license.txt 內容、畫面訊息與 exitCode
# EmptyAllowList：允許清單換成空清單 (全部列出)；EmptyShortList：簡寫對照表換成空表 (顯示讀到的原始授權)
function Invoke-LicenseBlock([string]$typeName, [string]$workPath, [switch]$EmptyAllowList, [switch]$EmptyShortList) {
    $licenseText = $blockMap[$typeName].license
    if ($EmptyAllowList) { $licenseText = $licenseText.Replace($blockMap[$typeName].allow, "    `$licenseAllowList = @()`n") }
    if ($EmptyShortList) { $licenseText = $licenseText.Replace($blockMap[$typeName].short, "    `$licenseShortList = [ordered]@{}`n") }
    $text = "`$exitCode = 0`n" + $licenseText + "`n'EXITCODE=' + `$exitCode"
    Push-Location $workPath
    try {
        $outputList = @(& ([scriptblock]::Create($text)) 6>&1)
        $fileExists = Test-Path 'package-license.txt'
        $lineList   = @(Get-Content 'package-license.txt' -Encoding UTF8 -ErrorAction SilentlyContinue | Where-Object { $_ })
    } finally {
        Pop-Location
    }
    $recordList = @($outputList | Where-Object { $_ -is [System.Management.Automation.InformationRecord] } | ForEach-Object { $_.MessageData })
    return @{
        lines      = $lineList
        rows       = @($lineList | ForEach-Object { ConvertFrom-LicenseLine $_ })
        fileExists = $fileExists
        messages   = @($recordList | ForEach-Object { $_.Message })
        colors     = @($recordList | ForEach-Object { "$($_.ForegroundColor)" })
        exitCode   = (@($outputList | Where-Object { "$_" -like 'EXITCODE=*' })[-1] -replace '^EXITCODE=', '')
        other      = @($outputList | Where-Object { $_ -isnot [System.Management.Automation.InformationRecord] -and "$_" -notlike 'EXITCODE=*' })
    }
}

# 以測試資料執行區塊並清除暫存資料夾
function Invoke-Case([string]$typeName, $caseList, $addingIdList = @(), $updatingIdList = @(), [switch]$EmptyAllowList, [switch]$EmptyShortList) {
    $workPath = New-TempDirectory
    try {
        $nameList = New-Fixture $typeName $workPath $caseList $addingIdList $updatingIdList
        $result   = Invoke-LicenseBlock $typeName $workPath -EmptyAllowList:$EmptyAllowList -EmptyShortList:$EmptyShortList
        $result.nameList = $nameList
        return $result
    } finally {
        Remove-Item $workPath -Recurse -Force
    }
}


# ===== Tests: 程式結構 =====
$blockMap = [ordered]@{}
foreach ($typeName in $scriptMap.Keys) {
    $path = $scriptMap[$typeName]
    $blockMap[$typeName] = Get-ScriptBlockText $path
    $leaf = Split-Path $path -Leaf

    $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($path, [ref]$null, [ref]$errors)
    Assert-Equal 0 $errors.Count "語法正確: $leaf"
    Assert-Equal 0 ([regex]::Matches($blockMap[$typeName].content, '(?im)^\s*function\s')).Count "不使用 function: $leaf"
    Assert-Equal 1 ([regex]::Matches($blockMap[$typeName].content, '\$licenseAllowList =')).Count "允許清單只定義一次 (在授權掃描區塊內): $leaf"
    Assert-Equal 1 ([regex]::Matches($blockMap[$typeName].content, '\$licenseShortList =')).Count "簡寫對照表只定義一次 (在授權掃描區塊內): $leaf"
    foreach ($part in 'license', 'allow', 'short', 'check', 'adding', 'updating') {
        Assert-Equal $true ([bool]$blockMap[$typeName][$part]) "找到程式區塊 $($part): $leaf"
    }
    Assert-Equal $true ($blockMap[$typeName].content -match "    # 移除檔案\n    foreach \(\`$fileName in [^\n]*'package-updating.txt', 'package-license.txt'\) \{") "開始時移除舊的 package-license.txt (合併在原本的移除檔案): $leaf"

    # 與加入授權掃描前的版本相比，只修改：版本號、移除檔案清單加上 package-license.txt、adding / updating 的畫面輸出
    $relativePath = $path.Substring($rootPath.Length + 1) -replace '\\', '/'
    $diffList = @(& git -C $rootPath diff -U0 $baseCommit -- $relativePath 2>$null)
    if ($LASTEXITCODE -eq 0) {
        $removedList = @($diffList | Where-Object { $_ -match '^-' -and $_ -notmatch '^---' } | ForEach-Object { $_.TrimEnd("`r") })
        Assert-Equal 4 $removedList.Count "與 $baseCommit 相比只修改 4 行: $leaf"
        Assert-Equal $true ($removedList[0] -match "^-\`$scriptVersion = '\d{8}-\d{2}'$") "修改 1: 版本號: $leaf"
        Assert-Equal $true ($removedList[1] -match "^-    foreach \(\`$fileName in .*'package-updating.txt'\) \{$") "修改 2: 移除檔案清單: $leaf"
        Assert-Equal $true ($diffList -contains ($removedList[1].Substring(1) -replace "'package-updating.txt'\) \{$", "'package-updating.txt', 'package-license.txt') {" -replace '^', '+')) "修改 2: 只加上 package-license.txt: $leaf"
        Assert-Equal '-    Write-Host "[INFO] 已建立 package-adding.txt"|-    Write-Host "[INFO] 已建立 package-updating.txt"' ($removedList[2..3] -join '|') "修改 3、4: adding / updating 畫面輸出: $leaf"
    } else {
        Write-Host "[SKIP] 無法與 $baseCommit 比對: $leaf"
    }
}
foreach ($typeName in @($scriptMap.Keys)[1..3]) {
    foreach ($part in 'allow', 'short', 'check') {
        Assert-Equal $blockMap['Maven'][$part] $blockMap[$typeName][$part] "程式區塊 $part 與 Maven 一致: $typeName"
    }
}


# ===== Tests: adding / updating 畫面輸出 =====
foreach ($typeName in $scriptMap.Keys) {
    foreach ($case in @(@{ part = 'adding'; file = 'package-adding.txt'; description = '需新套件審查' }, @{ part = 'updating'; file = 'package-updating.txt'; description = '需升級套件版本' })) {
        foreach ($count in 0, 3) {
            $addingList   = [System.Collections.Generic.List[string]]::new()
            $updatingList = [System.Collections.Generic.List[string]]::new()
            for ($index = 1; $index -le $count; $index++) { $addingList.Add("a$index"); $updatingList.Add("u$index") }
            $record = @(& ([scriptblock]::Create($blockMap[$typeName][$case.part])) 6>&1)[0].MessageData
            if ($count -gt 0) {
                Assert-Equal "[INFO] 已建立 $($case.file) (3個套件$($case.description))" $record.Message "$typeName $($case.file) 數量大於零的訊息"
                Assert-Equal 'Red' "$($record.ForegroundColor)" "$typeName $($case.file) 數量大於零為紅色"
            } else {
                Assert-Equal "[INFO] 已建立 $($case.file)" $record.Message "$typeName $($case.file) 數量為零的訊息"
                Assert-Equal $true ("$($record.ForegroundColor)" -ne 'Red') "$typeName $($case.file) 數量為零不是紅色"
            }
        }
    }
}


# ===== Tests: 允許清單判斷 (四種類型都以相同案例執行) =====
$allowCaseList = @(
    # 允許清單內 (實際套件出現過的寫法)
    ,@('MIT', $true)
    ,@('mit', $true)
    ,@('MIT License', $true)
    ,@('The MIT License', $true)
    ,@('Apache-2.0', $true)
    ,@('Apache License, Version 2.0', $true)
    ,@('The Apache Software License, Version 2.0', $true)
    ,@('The Apache License, Version 2.0', $true)
    ,@('Apache License 2.0', $true)
    ,@('Apache Public License 2.0', $true)
    ,@('Apache Software License', $true)
    ,@('Apache 2', $true)
    ,@('ASLv2', $true)
    ,@('BSD 2-Clause License', $true)
    ,@('BSD-3-Clause', $true)
    ,@('BSD License', $true)
    ,@('ISC', $true)
    ,@('Public Domain', $true)
    ,@('Unlicense', $true)
    ,@('MPL-2.0', $true)
    ,@('Mozilla Public License 2.0 (MPL 2.0)', $true)
    ,@('Eclipse Public License, Version 1.0', $true)
    ,@('Eclipse Public License v2.0', $true)
    ,@('Eclipse Public License - v 1.0', $true)
    ,@('Common Public License Version 1.0', $true)
    ,@('CDDL-1.1', $true)
    ,@('LGPL-2.1-only', $true)
    ,@('GNU Lesser General Public License', $true)
    ,@('GNU Library General Public License', $true)
    ,@('GPL-2.0-only WITH Classpath-exception-2.0', $true)
    ,@('GPL2 w/ CPE', $true)
    ,@('The GNU General Public License (GPL), Version 2, With Classpath Exception', $true)
    ,@('  Apache   License,  Version 2.0 ', $true)
    # 多重授權：OR 任一允許、AND 須全部允許
    ,@('(MIT OR GPL-3.0)', $true)
    ,@('MIT or GPL-3.0', $true)
    ,@('BSD-3-Clause / GPL-3.0', $true)
    ,@('CDDL + GPLv2 with classpath exception', $true)
    ,@('Apache Software License - Version 2.0 OR Eclipse Public License - Version 1.0', $true)
    ,@('Eclipse Public License v. 2.0 OR GNU General Public License, version 2 with the GNU Classpath Exception', $true)
    ,@('EPL 2.0 OR GPL2 w/ CPE', $true)
    ,@('(Apache-2.0 AND MIT)', $true)
    ,@('MIT AND GPL-2.0', $false)
    ,@('GPL-2.0 OR GPL-3.0', $false)
    ,@('(MIT AND GPL-2.0) OR AGPL-3.0', $false)
    ,@('(CC-BY-4.0 AND OFL-1.1 AND MIT)', $false)
    # 不在允許清單
    ,@('Apache License', $true)
    ,@('The Apache License', $true)
    ,@('Apache 1.1', $false)
    ,@('GPL-3.0', $false)
    ,@('GPL-2.0+', $false)
    ,@('GPL-2.0-or-later', $false)
    ,@('GNU General Public License v3', $false)
    ,@('The GNU General Public License, v2 with Universal FOSS Exception, v1.0', $false)
    ,@('AGPL-3.0-only', $false)
    ,@('SSPL-1.0', $false)
    ,@('BUSL-1.1', $false)
    ,@('Apache-2.0 with Commons Clause', $false)
    ,@('CC-BY-NC-4.0', $false)
    ,@('UNLICENSED', $false)
    ,@('MIT-0-custom', $false)
    ,@('Proprietary', $false)
    ,@('https://opensource.org/licenses/MIT', $false)
    ,@('file:LICENSE.txt', $false)
    ,@('SEE LICENSE IN LICENSE.md', $false)
    ,@('', $false)
)
$caseList = @(for ($index = 0; $index -lt $allowCaseList.Count; $index++) { @{ id = "pkg$index"; license = $allowCaseList[$index][0] } })
foreach ($typeName in $scriptMap.Keys) {
    $result = Invoke-Case $typeName $caseList
    $listedNameList = @($result.rows | ForEach-Object { ($_ -split '\|')[2] })
    for ($index = 0; $index -lt $allowCaseList.Count; $index++) {
        $isListed = $listedNameList -contains $result.nameList["pkg$index"]
        Assert-Equal (-not $allowCaseList[$index][1]) $isListed "$typeName 允許清單判斷 '$($allowCaseList[$index][0])' (列入 package-license.txt)"
    }
    Assert-Equal 0 $result.other.Count "$typeName 區塊沒有多餘輸出"
}


# ===== Tests: 授權簡寫 (四種類型都以相同案例執行，允許清單為空以列出全部) =====
$shortCaseList = @(
    ,@('mit', 'MIT')
    ,@('The MIT License', 'MIT')
    ,@('The Apache Software License, Version 2.0', 'Apache-2.0')
    ,@('Apache 2', 'Apache-2.0')
    ,@('Apache License', 'Apache-2.0')
    ,@('Apache 1.1', 'Apache 1.1')
    ,@('BSD License', 'BSD')
    ,@('Mozilla Public License 2.0 (MPL 2.0)', 'MPL-2.0')
    ,@('Eclipse Public License - v 1.0', 'EPL-1.0')
    ,@('GNU Lesser General Public License', 'LGPL')
    ,@('GNU Lesser General Public License v2.1', 'LGPL-2.1')
    ,@('GPL2 w/ CPE', 'GPL-2.0-CPE')
    ,@('The GNU General Public License, v2 with Universal FOSS Exception, v1.0', 'GPL-2.0-FOSS')
    ,@('GPL-2.0-only WITH Universal-FOSS-exception-1.0', 'GPL-2.0-FOSS')
    ,@('GPL-2.0-only WITH Classpath-exception-2.0', 'GPL-2.0-CPE')
    ,@('GNU General Public License (GPL)', 'GPL')
    ,@('GNU General Public License v2 (GPLv2)', 'GPL-2.0')
    ,@('GNU GPL 3', 'GPL-3.0')
    ,@('GPL-2.0-or-later', 'GPL-2.0-or-later')
    ,@('GPL-2.0+', 'GPL-2.0')
    ,@('GNU Affero General Public License v3', 'AGPL-3.0')
    ,@('https://www.gnu.org/licenses/agpl.html', 'AGPL-3.0')
    ,@('https://www.gnu.org/licenses/gpl-2.0.html', 'GPL-2.0')
    ,@('Server Side Public License', 'SSPL-1.0')
    ,@('Business Source License 1.1', 'BUSL-1.1')
    ,@('(CC-BY-4.0 AND OFL-1.1 AND MIT)', 'CC-BY-4.0 AND OFL-1.1 AND MIT')
    ,@('MIT OR GPL-3.0', 'MIT OR GPL-3.0')
    ,@('Eclipse Public License v. 2.0 OR GNU General Public License, version 2 with the GNU Classpath Exception', 'EPL-2.0 OR GPL-2.0-CPE')
    ,@('Proprietary', 'Proprietary')
    ,@('https://raw.github.com/JamesNK/Newtonsoft.Json/master/LICENSE.md', 'unknown')
    ,@('file:LICENSE.txt', 'unknown')
    ,@('SEE LICENSE IN LICENSE.md', 'unknown')
    ,@('', 'unknown')
)
$caseList = @(for ($index = 0; $index -lt $shortCaseList.Count; $index++) { @{ id = "pkg$index"; license = $shortCaseList[$index][0] } })
foreach ($typeName in $scriptMap.Keys) {
    $result = Invoke-Case $typeName $caseList -EmptyAllowList
    $shortMap = @{}
    $result.rows | ForEach-Object { $parts = $_ -split '\|'; $shortMap[$parts[2]] = $parts[1] }
    for ($index = 0; $index -lt $shortCaseList.Count; $index++) {
        Assert-Equal $shortCaseList[$index][1] $shortMap[$result.nameList["pkg$index"]] "$typeName 授權簡寫 '$($shortCaseList[$index][0])'"
    }
}


# ===== Tests: package-license.txt 格式 (類型、授權、套件)、adding / updating 標註、畫面訊息、exitCode =====
foreach ($typeName in $scriptMap.Keys) {
    $result = Invoke-Case $typeName @(
        @{ id = 'a'; license = 'MIT' }
        @{ id = 'b'; license = 'GPL-3.0' }
        @{ id = 'c'; license = '' }
        @{ id = 'd'; license = 'Server Side Public License' }
        @{ id = 'e'; license = 'Apache-2.0' }
    ) @('b', 'e') @('c')
    $n = $result.nameList
    Assert-Equal ("adding   GPL-3.0  | $($n['b'])#updating unknown  | $($n['c'])#-        SSPL-1.0 | $($n['d'])") ($result.lines -join '#') "$typeName package-license.txt 欄位順序、對齊與標註"
    Assert-Equal "[INFO] 已建立 package-license.txt (3個套件需確認授權)" ($result.messages -join ' / ') "$typeName 畫面只顯示一行並加上數量"
    Assert-Equal 'Red' ($result.colors -join ',') "$typeName 數量大於零為紅色"
    Assert-Equal 1 $result.exitCode "$typeName 有套件需確認授權時 exitCode = 1"

    $result = Invoke-Case $typeName @(@{ id = 'a'; license = 'MIT' }, @{ id = 'b'; license = 'BSD-3-Clause' }) @('a')
    Assert-Equal $true $result.fileExists "$typeName 全部允許時仍建立 package-license.txt"
    Assert-Equal 0 $result.lines.Count "$typeName 全部允許時 package-license.txt 為空"
    Assert-Equal "[INFO] 已建立 package-license.txt" ($result.messages -join ' / ') "$typeName 全部允許時的訊息"
    Assert-Equal $true (($result.colors -join ',') -ne 'Red') "$typeName 全部允許時不是紅色"
    Assert-Equal 0 $result.exitCode "$typeName 全部允許時 exitCode = 0"
}


# ===== Tests: Maven 授權讀取 (簡寫對照表為空，顯示讀到的原始授權) =====
$result = Invoke-Case 'Maven' @(
    @{ id = 'own';    raw = "<licenses><license><name>`n            Apache License, Version 2.0`n        </name><url>https://www.apache.org/licenses/LICENSE-2.0</url></license></licenses>" }
    @{ id = 'multi';  raw = '<licenses><license><name>EPL-2.0</name></license><license><url>https://www.gnu.org/licenses/gpl-2.0.html</url></license></licenses>' }
    @{ id = 'child';  raw = '<parent><groupId>test</groupId><artifactId>multi</artifactId><version>1.0</version></parent>' }
    @{ id = 'grand';  raw = '<parent><groupId>test</groupId><artifactId>child</artifactId><version>1.0</version></parent><licenses></licenses>' }
    @{ id = 'orphan'; raw = '<parent><groupId>missing</groupId><artifactId>missing</artifactId><version>1.0</version></parent>' }
    @{ id = 'none';   raw = '' }
    @{ id = 'loop';   raw = '<parent><groupId>test</groupId><artifactId>loop</artifactId><version>1.0</version></parent>' }
    @{ id = 'empty';  raw = '<licenses><!-- comment --><license><name>  </name><url>https://opensource.org/licenses/MIT</url></license></licenses>' }
) -EmptyAllowList -EmptyShortList
Assert-Equal ('-|EPL-2.0 OR https://www.gnu.org/licenses/gpl-2.0.html|test:child:jar:1.0#-|https://opensource.org/licenses/MIT|test:empty:jar:1.0#' +
              '-|EPL-2.0 OR https://www.gnu.org/licenses/gpl-2.0.html|test:grand:jar:1.0#-|unknown|test:loop:jar:1.0#' +
              '-|EPL-2.0 OR https://www.gnu.org/licenses/gpl-2.0.html|test:multi:jar:1.0#-|unknown|test:none:jar:1.0#' +
              '-|unknown|test:orphan:jar:1.0#-|Apache License, Version 2.0|test:own:jar:1.0') ($result.rows -join '#') `
             'Maven 自身授權 / 多個授權 / 繼承 parent / 祖父 parent / parent 不存在 / 未宣告 / parent 循環 / name 空白用 url'

$workPath = New-TempDirectory
try {
    New-Item -ItemType Directory -Path (Join-Path $workPath '.m2\test\broken\1.0') -Force | Out-Null
    Set-Content (Join-Path $workPath '.m2\test\broken\1.0\broken-1.0.pom') -Value '<project><licenses><license>' -Encoding UTF8
    $allList       = @([PSCustomObject]@{ GroupId = 'test'; ArtifactId = 'broken'; Packaging = 'jar'; Classifier = ''; Version = '1.0' }, [PSCustomObject]@{ GroupId = 'test'; ArtifactId = 'missing'; Packaging = 'jar'; Classifier = 'tests'; Version = '2.0' }, [PSCustomObject]@{ GroupId = 'test'; ArtifactId = 'parent'; Packaging = 'pom'; Classifier = ''; Version = '3.0' })
    $addingContent = @()
    $updatingList  = [System.Collections.Generic.List[string]]::new()
    $result = Invoke-LicenseBlock 'Maven' $workPath
    Assert-Equal '-|unknown|test:broken:jar:1.0#-|unknown|test:missing:jar:tests:2.0' ($result.rows -join '#') 'Maven pom 格式錯誤 / pom 不存在 / classifier 名稱 / 排除 pom 套件'
} finally {
    Remove-Item $workPath -Recurse -Force
}


$workPath = New-TempDirectory
try {
    foreach ($id in 'gplpom', 'gpljar') {
        New-Item -ItemType Directory -Path (Join-Path $workPath ".m2\test\$id\1.0") -Force | Out-Null
        Set-Content (Join-Path $workPath ".m2\test\$id\1.0\$id-1.0.pom") -Value '<project><licenses><license><name>GPL-3.0</name></license></licenses></project>' -Encoding UTF8
    }
    $allList       = @([PSCustomObject]@{ GroupId = 'test'; ArtifactId = 'gplpom'; Packaging = 'pom'; Classifier = ''; Version = '1.0' }, [PSCustomObject]@{ GroupId = 'test'; ArtifactId = 'gpljar'; Packaging = 'jar'; Classifier = ''; Version = '1.0' })
    $addingContent = @('test:gplpom:pom:1.0')
    $updatingList  = [System.Collections.Generic.List[string]]::new()
    $result = Invoke-LicenseBlock 'Maven' $workPath
    Assert-Equal '-|GPL-3.0|test:gpljar:jar:1.0' ($result.rows -join '#') 'Maven 排除 pom 套件 (即使授權不在允許清單)'
    Assert-Equal '[INFO] 已建立 package-license.txt (1個套件需確認授權)' ($result.messages -join ' / ') 'Maven 排除 pom 後的數量'
} finally {
    Remove-Item $workPath -Recurse -Force
}


# ===== Tests: NPM 授權讀取 =====
$result = Invoke-Case 'NPM' @(
    @{ id = 'str';    raw = '{"license":" (MIT OR Apache-2.0) "}' }
    @{ id = 'obj';    raw = '{"license":{"type":"ISC","url":"https://example.com"}}' }
    @{ id = 'objarr'; raw = '{"licenses":[{"type":"MIT"},{"type":"GPL-2.0"}]}' }
    @{ id = 'strarr'; raw = '{"licenses":["BSD-2-Clause"]}' }
    @{ id = 'none';   raw = '{}' }
) -EmptyAllowList -EmptyShortList
Assert-Equal '-|MIT OR Apache-2.0|str@1.0.0#-|ISC|obj@1.0.0#-|MIT OR GPL-2.0|objarr@1.0.0#-|BSD-2-Clause|strarr@1.0.0#-|unknown|none@1.0.0' ($result.rows -join '#') 'NPM license 字串 / 物件 / licenses 陣列 / 未宣告 (registry 查不到)'

$lockJson      = '{"packages":{"__root__":{"name":"root"},"node_modules/@scope/pkg":{"version":"2.0.0","license":"GPL-3.0"},"node_modules/a/node_modules/alias":{"name":"real","version":"3.0.0","license":"AGPL-3.0"}}}' | ConvertFrom-Json
$allList       = @(@{ name = '@scope/pkg'; version = '2.0.0' }, @{ name = 'real'; version = '3.0.0' })
$npmSourceList = @(@{ id = 'none'; url = 'http://127.0.0.1:9/' })
$addingList    = [System.Collections.Generic.List[object]]::new()
$addingList.Add(@{ name = '@scope/pkg'; version = '2.0.0' })
$updatingList  = [System.Collections.Generic.List[string]]::new()
$workPath = New-TempDirectory
try {
    $result = Invoke-LicenseBlock 'NPM' $workPath
    Assert-Equal 'adding|GPL-3.0|@scope/pkg@2.0.0#-|AGPL-3.0|real@3.0.0' ($result.rows -join '#') 'NPM scope 套件、巢狀 node_modules 與 name 別名'
} finally {
    Remove-Item $workPath -Recurse -Force
}


# ===== Tests: NuGet 授權讀取 =====
$result = Invoke-Case 'NuGet' @(
    @{ id = 'Expr';     raw = '<license type="expression">MIT</license><licenseUrl>https://aka.ms/deprecateLicenseUrl</licenseUrl>' }
    @{ id = 'ExprSp';   raw = '<license type="expression"> MIT OR Apache-2.0 </license>' }
    @{ id = 'File';     raw = '<license type="file">LICENSE.txt</license>' }
    @{ id = 'NoType';   raw = '<license>BSD-3-Clause</license>' }
    @{ id = 'Url';      raw = '<licenseUrl>https://licenses.nuget.org/MIT</licenseUrl>' }
    @{ id = 'UrlEnc';   raw = '<licenseUrl>https://licenses.nuget.org/(MIT%20OR%20Apache-2.0)</licenseUrl>' }
    @{ id = 'UrlOther'; raw = '<licenseUrl>http://go.microsoft.com/fwlink/?LinkId=329770</licenseUrl>' }
    @{ id = 'None';     raw = '' }
    @{ id = 'Ver4';     raw = '<license type="expression">GPL-3.0</license>'; version = '5.5.13.0'; label = '5.5.13' }
    @{ id = 'Ver2';     raw = '<license type="expression">GPL-3.0</license>'; version = '2.1-beta'; label = '2.1.0-beta' }
) -EmptyAllowList -EmptyShortList
Assert-Equal ('-|MIT|Expr 1.0.0#-|MIT OR Apache-2.0|ExprSp 1.0.0#-|file:LICENSE.txt|File 1.0.0#-|BSD-3-Clause|NoType 1.0.0#' +
              '-|MIT|Url 1.0.0#-|MIT OR Apache-2.0|UrlEnc 1.0.0#-|http://go.microsoft.com/fwlink/?LinkId=329770|UrlOther 1.0.0#-|unknown|None 1.0.0#' +
              '-|GPL-3.0|Ver4 5.5.13#-|GPL-3.0|Ver2 2.1.0-beta') ($result.rows -join '#') 'NuGet license expression / file / licenseUrl / 版本格式與 package-all.txt 相同'


# ===== Tests: PyPI 授權讀取 =====
$result = Invoke-Case 'PyPI' @(
    @{ id = 'expr';     raw = '{"license_expression":"Apache-2.0","license":"ignored","classifier":["License :: OSI Approved :: MIT License"]}' }
    @{ id = 'classify'; raw = '{"license":"ignored","classifier":["Programming Language :: Python","License :: OSI Approved :: MIT License"]}' }
    @{ id = 'multi';    raw = '{"classifier":["License :: OSI Approved :: BSD License","License :: OSI Approved :: GNU General Public License v2 (GPLv2)"]}' }
    @{ id = 'osi';      raw = '{"classifier":["License :: OSI Approved"],"license":"MPL-2.0"}' }
    @{ id = 'text';     raw = '{"license":"\n\nMIT License\n\nCopyright (c) 2024\nPermission is hereby granted"}' }
    @{ id = 'long';     raw = ('{"license":"' + ('X' * 100) + '"}') }
    @{ id = 'none';     raw = '{}' }
) -EmptyAllowList -EmptyShortList
Assert-Equal ('-|Apache-2.0|expr==1.0#-|MIT License|classify==1.0#-|BSD License OR GNU General Public License v2 GPLv2|multi==1.0#' +
              '-|MPL-2.0|osi==1.0#-|MIT License|text==1.0#-|' + ('X' * 80) + '|long==1.0#-|unknown|none==1.0') ($result.rows -join '#') 'PyPI license_expression / classifier / license 首行 / 截斷 / 未宣告'
$result = Invoke-Case 'PyPI' @(@{ id = 'dual'; raw = '{"classifier":["License :: OSI Approved :: BSD License","License :: OSI Approved :: GNU General Public License v2 (GPLv2)"]}' })
Assert-Equal 0 $result.lines.Count 'PyPI 雙授權 BSD OR GPL 判定為允許'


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
