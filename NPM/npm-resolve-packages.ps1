param(
    [switch]$Pause
)
Set-Location -Path $PSScriptRoot
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# ===== Variables =====
$scriptVersion = '20261226-00'
$exitCode = 0
$npmSourceList = @(
    @{ id = 'npmjs'; url = 'https://registry.npmjs.org/' }
)
$npmRepository = @{ id = 'npmjs'; url = 'https://registry.npmjs.org/' }
do {


    # ===== Require =====
    # 檢查檔案
    foreach ($fileName in 'package.json') {
        if (-not (Test-Path $fileName)) {
            Write-Host "[ERROR] 找不到 $fileName"
            $exitCode = 1
            break
        }
    }
    if ($exitCode -ne 0) { break }

    # 移除資料夾
    foreach ($directoryPath in './npm_caches', './node_modules', './packages') {
        if (Test-Path $directoryPath) {
            Remove-Item -Path $directoryPath -Recurse -Force
        }
    }

    # 移除檔案
    foreach ($fileName in '.npmrc', 'package-lock.json', 'package-all.txt', 'package-adding.txt', 'package-updating.txt', 'package-license.txt') {
        if (Test-Path $fileName) {
            Remove-Item $fileName -Force
        }
    }


    # ===== Execute =====
    Write-Host "-------------------------------------------------------------------------------"
    Write-Host "npm-resolve-packages"
    Write-Host "-------------------------------------------------------------------------------"
    Write-Host

    # 建立 .npmrc
    $npmrcContent = [System.Collections.Generic.List[string]]::new()
    $npmrcContent.Add("registry=$($npmSourceList[0].url.TrimEnd('/'))/")
    $npmrcContent.Add("cache=./npm_caches")
    foreach ($npmSource in $npmSourceList) {
        if ($npmSource.token) {
            $authUrl = $npmSource.url.TrimEnd('/') -replace '^https?:', ''
            $npmrcContent.Add("$authUrl/:_authToken=$($npmSource.token)")
        } elseif ($npmSource.username -and $npmSource.password) {
            $authUrl  = $npmSource.url.TrimEnd('/') -replace '^https?:', ''
            $b64token = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes("$($npmSource.username):$($npmSource.password)"))
            $npmrcContent.Add("$authUrl/:_auth=$b64token")
            $npmrcContent.Add("$authUrl/:always-auth=true")
        }
    }
    [System.IO.File]::WriteAllLines("$PSScriptRoot\.npmrc", $npmrcContent, [System.Text.UTF8Encoding]::new($false))

    # 建立 package-lock.json
    & npm install --package-lock-only --ignore-scripts --no-audit
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] npm install 執行失敗 (npmSourceList)"
        $exitCode = 1
        break
    }
    Write-Host
    Write-Host
    Write-Host "[INFO] ------------------------------------------------------------------------"
    Write-Host "[INFO] 已建立 package-lock.json"

    # 讀取 package-lock.json
    $lockJson = (Get-Content 'package-lock.json' -Encoding UTF8 -Raw) -replace '(?s)"packages"\s*:\s*\{\s*"":', '"packages":{"__root__":' | ConvertFrom-Json
    if ($null -eq $lockJson) {
        Write-Host "[ERROR] package-lock.json 解析失敗"
        $exitCode = 1
        break
    }

    # 建立 package-all.txt
    $packageMap = @{}
    foreach ($packageParts in $lockJson.packages.PSObject.Properties) {
        if ($packageParts.Name -eq '') { continue }
        $package = $packageParts.Value
        if ($packageParts.Name -match 'node_modules/(@[^/]+/[^/]+|[^/]+)$') {
            $name = $Matches[1]
        } else {
            continue
        }
        if ($package.name) {
            $name = $package.name
        }
        $nameVersion = "$name@$($package.version)"
        if (-not $packageMap.ContainsKey($nameVersion)) {
            $packageMap[$nameVersion] = @{
                name     = $name
                version  = $package.version
                resolved = $package.resolved
            }
        }
    }
    $allList = @($packageMap.Values | Sort-Object { $_.name })
    $packageContent = $allList | ForEach-Object { "$($_.name)@$($_.version)" }
    Set-Content 'package-all.txt' -Value $packageContent -Encoding UTF8
    Write-Host "[INFO] 已建立 package-all.txt"

    # 建立 package-adding.txt
    $addingList = [System.Collections.Generic.List[object]]::new()
    foreach ($package in $allList) {
        $encodedName = $package.name -replace '/', '%2F'
        $metadataUrl = "$($npmRepository.url.TrimEnd('/'))/$encodedName"
        $isAdding = $true

        # 建立 versionList
        $versionList = @()
        try {
            $response = Invoke-WebRequest -Uri $metadataUrl -Headers @{ Accept = 'application/vnd.npm.install-v1+json' } -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
            $metadata = $(if ($response.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($response.Content) } else { $response.Content }) | ConvertFrom-Json
            if ($metadata.versions) {
                $versionList = @($metadata.versions.PSObject.Properties.Name)
                [array]::Reverse($versionList)
            }
        } catch {
            $versionList = @()
        }

        # 檢查 versionList
        $shortName = $package.name.Split('/')[-1]
        foreach ($version in $versionList) {
            $tarballUrl = "$($npmRepository.url.TrimEnd('/'))/$encodedName/-/$shortName-$version.tgz"
            try {
                $null = Invoke-WebRequest -Uri $tarballUrl -Method Head -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
                $isAdding = $false
                break
            } catch {
                continue
            }
        }
        if ($isAdding) {
            $addingList.Add($package)
        }
    }
    Set-Content 'package-adding.txt' -Value ($addingList | ForEach-Object { "$($_.name)@$($_.version)" }) -Encoding UTF8
    if ($addingList.Count -gt 0) {
        Write-Host "[INFO] 已建立 package-adding.txt ($($addingList.Count)個套件需新套件審查)" -ForegroundColor Red
    } else {
        Write-Host "[INFO] 已建立 package-adding.txt"
    }

    # 建立 package-updating.txt
    $updatingList = [System.Collections.Generic.List[string]]::new()
    foreach ($package in $allList) {
        $encodedName = $package.name -replace '/', '%2F'
        $tarballUrl  = "$($npmRepository.url.TrimEnd('/'))/$encodedName/-/$($package.name.Split('/')[-1])-$($package.version).tgz"
        $isUpdating  = $true
        try {
            $null = Invoke-WebRequest -Uri $tarballUrl -Method Head -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
            $isUpdating = $false
        } catch {}
        $isAdding = $addingList | Where-Object { $_.name -eq $package.name }
        if ($isUpdating -and -not $isAdding) {
            $updatingList.Add("$($package.name)@$($package.version)")
        }
    }
    Set-Content 'package-updating.txt' -Value $updatingList -Encoding UTF8
    if ($updatingList.Count -gt 0) {
        Write-Host "[INFO] 已建立 package-updating.txt ($($updatingList.Count)個套件需升級套件版本)" -ForegroundColor Red
    } else {
        Write-Host "[INFO] 已建立 package-updating.txt"
    }

    # 建立 package-license.txt (授權不在 licenseAllowList 的套件，並標註 adding / updating)
    # 授權允許清單 (授權簡寫，不分大小寫)：不在清單內的授權都會列入 package-license.txt
    $licenseAllowList = @(
        # 寬鬆授權
        'MIT'
        'Apache-2.0'
        '0BSD'
        'BSD'
        'BSD-2-Clause'
        'BSD-3-Clause'
        'BSD-4-Clause'
        'ISC'
        'Unlicense'
        'CC0-1.0'
        'CC-BY-4.0'
        'Public Domain'
        'Zlib'
        'BlueOak-1.0.0'
        'Python-2.0'
        'PSF-2.0'
        # 弱 copyleft
        'MPL-2.0'
        'EPL-1.0'
        'EPL-2.0'
        'CDDL'
        'CDDL-1.0'
        'CDDL-1.1'
        'CPL-1.0'
        'LGPL'
        'LGPL-2.1'
        'LGPL-3.0'
        # GPL + Classpath Exception
        'GPL-2.0-CPE'
    )

    # 授權簡寫對照表：授權名稱「完整符合」正規表示式 (不分大小寫) 時轉成簡寫，由上往下比對；都不符合時維持原名稱
    $licenseShortList = [ordered]@{
        # MIT
        '(The )?MIT( License)?'                                                                    = 'MIT'
        # Apache
        '(The )?Apache (Software |Public )?License,?( -)? (Version |v)?2(\.0)?'                    = 'Apache-2.0'
        'Apache Software License'                                                                  = 'Apache-2.0'
        '(The )?Apache License'                                                                    = 'Apache-2.0'
        'Apache 2(\.0)?'                                                                           = 'Apache-2.0'
        'ASLv?2(\.0)?'                                                                             = 'Apache-2.0'
        # BSD / ISC
        'BSD 2-Clause License'                                                                     = 'BSD-2-Clause'
        'BSD 3-Clause License'                                                                     = 'BSD-3-Clause'
        '(New|Modified|Revised) BSD( License)?'                                                    = 'BSD-3-Clause'
        'BSD License'                                                                              = 'BSD'
        'ISC License'                                                                              = 'ISC'
        # MPL / EPL / CPL
        'Mozilla Public License 2\.0( MPL 2\.0)?'                                                  = 'MPL-2.0'
        'EPL 1\.0|Eclipse Public License,?( -)? (Version |v\.? ?)?1\.0'                            = 'EPL-1.0'
        'EPL 2\.0|Eclipse Public License,?( -)? (Version |v\.? ?)?2\.0'                            = 'EPL-2.0'
        'Common Public License,? (Version |v)?1\.0'                                                = 'CPL-1.0'
        # LGPL
        'LGPL-2\.1(-only|-or-later)?|(GNU )?(Lesser|Library) General Public License,? (Version |v)?2(\.1)?\+?' = 'LGPL-2.1'
        'LGPL-3\.0(-only|-or-later)?|(GNU )?(Lesser|Library) General Public License,? (Version |v)?3(\.0)?\+?' = 'LGPL-3.0'
        '(GNU )?(Lesser|Library) General Public License( LGPL)?'                                  = 'LGPL'
        # GPL + Exception
        'GPL-2\.0(-only)? WITH Classpath-exception-2\.0|GPLv?2 (w/|with) (CPE|(the )?(GNU )?Classpath Exception)|(The )?GNU General Public License( GPL)?,? (Version |v)?2,? with (the )?(GNU )?Classpath Exception' = 'GPL-2.0-CPE'
        'GPL-2\.0(-only)? WITH Universal-FOSS-exception-1\.0|(The )?GNU General Public License,? (Version |v)?2(\.0)? with (the )?Universal FOSS Exception,? (Version |v)?1\.0' = 'GPL-2.0-FOSS'
        # GPL
        'GPL-2\.0(-only)?|GPLv?2|(The )?GNU General Public License( GPL)?,? (Version |v)?2(\.0)?( GPLv2)?|https?://www\.gnu\.org/licenses/(old-licenses/)?gpl-2\.0(\.html|\.txt)?' = 'GPL-2.0'
        'GPL-2\.0-or-later'                                                                        = 'GPL-2.0-or-later'
        'GPL-3\.0(-only)?|GPLv?3|GNU GPL v?3|(The )?GNU General Public License( GPL)?,? (Version |v)?3(\.0)?( GPLv3)?|https?://www\.gnu\.org/licenses/gpl(-3\.0)?(\.html|\.txt)?' = 'GPL-3.0'
        'GPL-3\.0-or-later'                                                                        = 'GPL-3.0-or-later'
        '(The )?(GNU )?General Public License( GPL)?|GNU GPL'                                      = 'GPL'
        # AGPL / SSPL / BUSL
        'AGPL-3\.0(-only)?|(GNU )?Affero General Public License,? (Version |v)?3(\.0)?|https?://www\.gnu\.org/licenses/agpl(-3\.0)?(\.html|\.txt)?' = 'AGPL-3.0'
        'AGPL-3\.0-or-later'                                                                       = 'AGPL-3.0-or-later'
        'Server Side Public License,?( (Version |v)?1(\.0)?)?'                                     = 'SSPL-1.0'
        'Business Source License,? (Version |v)?1\.1'                                              = 'BUSL-1.1'
        # 無法判定 (網址、檔案)
        '(https?://|file:|SEE LICENSE).*'                                                          = 'unknown'
    }

    # 讀取 package-lock.json 的授權，未記錄時查詢來源 registry
    $licenseMap = @{}
    foreach ($lockParts in $lockJson.packages.PSObject.Properties) {
        if ($lockParts.Name -match 'node_modules/(@[^/]+/[^/]+|[^/]+)$') {
            $lockName = $(if ($lockParts.Value.name) { $lockParts.Value.name } else { $Matches[1] })
            $licenseMap["$lockName@$($lockParts.Value.version)"] = $lockParts.Value
        }
    }
    $addingNameList = @($addingList | ForEach-Object { "$($_.name)@$($_.version)" })
    $licenseRowList = [System.Collections.Generic.List[object]]::new()
    foreach ($package in $allList) {
        $packageName = "$($package.name)@$($package.version)"
        $license     = ''
        foreach ($licenseSource in 'lock', 'registry') {
            $manifest = $null
            if ($licenseSource -eq 'lock') {
                $manifest = $licenseMap[$packageName]
            } else {
                $manifestUrl = "$($npmSourceList[0].url.TrimEnd('/'))/$($package.name -replace '/', '%2F')/$($package.version)"
                try {
                    $response = Invoke-WebRequest -Uri $manifestUrl -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
                    $manifest = $(if ($response.Content -is [byte[]]) { [System.Text.Encoding]::UTF8.GetString($response.Content) } else { $response.Content }) | ConvertFrom-Json
                } catch { }
            }
            # license 字串 / license 物件 / 舊式 licenses 陣列
            if ($manifest.license -is [string]) {
                $license = $manifest.license.Trim()
            } elseif ($manifest.license.type) {
                $license = "$($manifest.license.type)".Trim()
            } elseif ($manifest.licenses) {
                $license = (@($manifest.licenses) | ForEach-Object { if ($_ -is [string]) { $_ } else { $_.type } } | Where-Object { $_ }) -join ' OR '
            }
            if ($license) { break }
        }

        # 授權簡寫並判斷是否在允許清單內 (括號先移除；OR、+、/ 分隔任一允許即可；AND 分隔須全部允許)
        $isAllowed                   = $false
        $licenseShortAlternativeList = [System.Collections.Generic.List[string]]::new()
        foreach ($licenseAlternative in @("$license" -replace '[()]', ' ' -split '(?i)\s+OR\s+|\s*\+\s*|\s+/\s+')) {
            $licenseTermList = @($licenseAlternative -split '(?i)\s+AND\s+' | ForEach-Object { $_.Trim() -replace '\s+', ' ' -replace ' ,', ',' } | Where-Object { $_ })
            if ($licenseTermList.Count -eq 0) { continue }
            $licenseShortTermList = @(foreach ($licenseTerm in $licenseTermList) {
                $licenseShortTerm = $licenseTerm
                foreach ($licenseShortItem in $licenseShortList.GetEnumerator()) {
                    if ($licenseTerm -match "^(?:$($licenseShortItem.Key))$") {
                        $licenseShortTerm = $licenseShortItem.Value
                        break
                    }
                }
                $licenseShortTerm
            })
            $licenseShortAlternativeList.Add($licenseShortTermList -join ' AND ')
            if (-not ($licenseShortTermList | Where-Object { $licenseAllowList -notcontains $_ })) {
                $isAllowed = $true
                break
            }
        }
        if ($isAllowed) { continue }
        $licenseShort = $(if ($licenseShortAlternativeList.Count -gt 0) { $licenseShortAlternativeList -join ' OR ' } else { 'unknown' })

        # 標註 adding / updating
        $licenseTag = $(if ($addingNameList -contains $packageName) { 'adding' } elseif ($updatingList -contains $packageName) { 'updating' } else { '-' })
        $licenseRowList.Add(@($licenseTag, $licenseShort, $packageName))
    }

    # 欄位順序：類型、授權 (簡寫)、套件
    $licenseWidth   = ($licenseRowList | ForEach-Object { $_[1].Length } | Measure-Object -Maximum).Maximum
    $licenseContent = @($licenseRowList | ForEach-Object { "{0,-8} {1,-$licenseWidth} | {2}" -f $_[0], $_[1], $_[2] })
    Set-Content 'package-license.txt' -Value $licenseContent -Encoding UTF8
    if ($licenseContent.Count -gt 0) {
        Write-Host "[INFO] 已建立 package-license.txt ($($licenseContent.Count)個套件需確認授權)" -ForegroundColor Red
        $exitCode = 1
    } else {
        Write-Host "[INFO] 已建立 package-license.txt"
    }
    Write-Host "[INFO] ------------------------------------------------------------------------"

    # 移除資料夾
    foreach ($directoryPath in './npm_caches', './node_modules') {
        if (Test-Path $directoryPath) {
            Remove-Item -Path $directoryPath -Recurse -Force
        }
    }

    # 移除檔案
    foreach ($fileName in '.npmrc') {
        if (Test-Path $fileName) {
            Remove-Item $fileName -Force
        }
    }


# ===== End =====
} while ($false)

Write-Host "[VERSION] $scriptVersion"
if ($exitCode -eq 0) {
    Write-Host '[SUCCESS] 所有作業已完成'
}
if ($Pause) {
    Write-Host
    Write-Host '按任意鍵繼續...'
    $null = $Host.UI.RawUI.ReadKey('NoEcho,IncludeKeyDown')
}
exit $exitCode
