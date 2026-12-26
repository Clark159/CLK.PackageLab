param(
    [switch]$Pause
)
Set-Location -Path $PSScriptRoot
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# ===== Variables =====
$scriptVersion = '20261226-00'
$exitCode = 0
$pypiSourceList = @(
    @{ id = 'pypi'; url = 'https://pypi.org/simple/' }
)
$pypiRepository = @{ id = 'pypi'; url = 'https://pypi.org/simple/' }
do {


    # ===== Require =====
    # 檢查檔案
    foreach ($fileName in 'requirements.txt') {
        if (-not (Test-Path $fileName)) {
            Write-Host "[ERROR] 找不到 $fileName"
            $exitCode = 1
            break
        }
    }
    if ($exitCode -ne 0) { break }

    # 移除資料夾
    foreach ($directoryPath in './pip_caches', './packages') {
        if (Test-Path $directoryPath) {
            Remove-Item -Path $directoryPath -Recurse -Force
        }
    }

    # 移除檔案
    foreach ($fileName in 'pip.ini', 'package-lock.json', 'package-all.txt', 'package-adding.txt', 'package-updating.txt', 'package-license.txt') {
        if (Test-Path $fileName) {
            Remove-Item $fileName -Force
        }
    }

    # 整併 pypiRepository 至 pypiSourceList
    if (-not ($pypiSourceList | Where-Object { $_.url -eq $pypiRepository.url })) {

        # pypiSourceId
        $suffix = 2
        $pypiSourceId = $pypiRepository.id
        while ($pypiSourceList | Where-Object { $_.id -eq $pypiSourceId }) {
            $pypiSourceId = "$($pypiRepository.id)$suffix"
            $suffix++
        }

        # pypiSource
        $pypiSource = $pypiRepository.Clone()
        $pypiSource.id = $pypiSourceId
        $pypiSourceList += $pypiSource
    }


    # ===== Execute =====
    Write-Host "-------------------------------------------------------------------------------"
    Write-Host "pypi-resolve-packages"
    Write-Host "-------------------------------------------------------------------------------"
    Write-Host

    # 建立 pip.ini - pypiSourceList
    $pipIniContent = [System.Collections.Generic.List[string]]::new()
    $pipIniContent.Add('[global]')
    $firstSource = $pypiSourceList[0]
    $firstUrl = $firstSource.url
    if ($firstSource.token) {
        $firstUrl = $firstUrl -replace '^(https?://)', "`$1$($firstSource.token)@"
    } elseif ($firstSource.username -and $firstSource.password) {
        $firstUrl = $firstUrl -replace '^(https?://)', "`$1$($firstSource.username):$($firstSource.password)@"
    }
    $pipIniContent.Add("index-url = $firstUrl")
    if ($pypiSourceList.Count -gt 1) {
        $pipIniContent.Add('extra-index-url =')
        foreach ($pypiSource in $pypiSourceList | Select-Object -Skip 1) {
            $extraUrl = $pypiSource.url
            if ($pypiSource.token) {
                $extraUrl = $extraUrl -replace '^(https?://)', "`$1$($pypiSource.token)@"
            } elseif ($pypiSource.username -and $pypiSource.password) {
                $extraUrl = $extraUrl -replace '^(https?://)', "`$1$($pypiSource.username):$($pypiSource.password)@"
            }
            $pipIniContent.Add("    $extraUrl")
        }
    }
    [System.IO.File]::WriteAllLines("$PSScriptRoot\pip.ini", $pipIniContent, [System.Text.UTF8Encoding]::new($false))
    $env:PIP_CONFIG_FILE = Join-Path $PSScriptRoot 'pip.ini'

    # 建立 package-lock.json
    & pip install `
        "--dry-run" `
        "--ignore-installed" `
        "--report" "package-lock.json" `
        "-r" "requirements.txt" `
        "--cache-dir" "./pip_caches"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] pip install 執行失敗 (pypiSourceList)"
        $exitCode = 1
        break
    }
    Write-Host
    Write-Host
    Write-Host "[INFO] ------------------------------------------------------------------------"
    Write-Host "[INFO] 已建立 package-lock.json"

    # 讀取 package-lock.json
    $lockJson = Get-Content 'package-lock.json' -Encoding UTF8 -Raw | ConvertFrom-Json
    if ($null -eq $lockJson) {
        Write-Host "[ERROR] package-lock.json 解析失敗"
        $exitCode = 1
        break
    }

    # 建立 package-all.txt
    $packageMap = @{}
    foreach ($installItem in $lockJson.install) {
        $name    = $installItem.metadata.name
        $version = $installItem.metadata.version
        if ($name -and $version) {
            $nameVersion = "$name==$version"
            if (-not $packageMap.ContainsKey($nameVersion)) {
                $packageMap[$nameVersion] = @{
                    name    = $name
                    version = $version
                }
            }
        }
    }
    $allList        = @($packageMap.Values | Sort-Object { $_.name })
    $packageContent = $allList | ForEach-Object { "$($_.name)==$($_.version)" }
    Set-Content 'package-all.txt' -Value $packageContent -Encoding UTF8
    Write-Host "[INFO] 已建立 package-all.txt"

    # 建立 package-adding.txt
    $addingList = [System.Collections.Generic.List[string]]::new()
    foreach ($package in $allList) {
        $normalizedName = ($package.name.ToLower() -replace '[-_.]+', '-')
        $packageUrl = "$($pypiRepository.url.TrimEnd('/'))/$normalizedName/"
        $isAdding = $true
        try {
            $null = Invoke-WebRequest -Uri $packageUrl -Method Head -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
            $isAdding = $false
        } catch {
            if ($_.Exception.Response -and $_.Exception.Response.StatusCode.value__ -eq 404) {
                $isAdding = $true
            } else {
                $isAdding = $false
            }
        }
        if ($isAdding) {
            $addingList.Add("$($package.name)==$($package.version)")
        }
    }
    Set-Content 'package-adding.txt' -Value $addingList -Encoding UTF8
    if ($addingList.Count -gt 0) {
        Write-Host "[INFO] 已建立 package-adding.txt ($($addingList.Count)個套件需新套件審查)" -ForegroundColor Red
    } else {
        Write-Host "[INFO] 已建立 package-adding.txt"
    }

    # 建立 package-updating.txt (已列在 package-adding.txt 的套件本來就不存在，不重複列入)
    $updatingList = [System.Collections.Generic.List[string]]::new()
    foreach ($package in $allList) {
        $normalizedName = ($package.name.ToLower() -replace '[-_.]+', '-')
        $packageUrl = "$($pypiRepository.url.TrimEnd('/'))/$normalizedName/"
        $isUpdating = $true
        try {
            $indexPage = Invoke-WebRequest -Uri $packageUrl -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
            if ($indexPage.Content -match [regex]::Escape($package.version)) {
                $isUpdating = $false
            }
        } catch {
            $isUpdating = $true
        }
        $isAdding = $addingList | Where-Object { ($_ -split '==')[0] -eq $package.name }
        if ($isUpdating -and -not $isAdding) {
            $updatingList.Add("$($package.name)==$($package.version)")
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

    # 讀取 package-lock.json 的 metadata，授權優先序：license_expression > License classifier > license (只取首行)
    $licenseMap = @{}
    foreach ($installItem in $lockJson.install) {
        $metadata          = $installItem.metadata
        $licenseClassifier = @($metadata.classifier | Where-Object { $_ -like 'License ::*' -and $_ -ne 'License :: OSI Approved' } | ForEach-Object { ($_ -split '\s*::\s*')[-1] })
        if ($metadata.license_expression) {
            $license = "$($metadata.license_expression)".Trim()
        } elseif ($licenseClassifier.Count -gt 0) {
            $license = $licenseClassifier -join ' OR '
        } elseif ($metadata.license) {
            $license = @("$($metadata.license)" -split '\r?\n' | ForEach-Object { $_.Trim() } | Where-Object { $_ })[0]
            if ($license.Length -gt 80) { $license = $license.Substring(0, 80) }
        } else {
            $license = ''
        }
        $licenseMap["$($metadata.name)==$($metadata.version)"] = $license
    }
    $addingNameList = @($addingList)
    $licenseRowList = [System.Collections.Generic.List[object]]::new()
    foreach ($package in $allList) {
        $packageName = "$($package.name)==$($package.version)"
        $license     = $licenseMap[$packageName]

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
    foreach ($directoryPath in './pip_caches') {
        if (Test-Path $directoryPath) {
            Remove-Item -Path $directoryPath -Recurse -Force
        }
    }

    # 移除檔案
    foreach ($fileName in 'pip.ini') {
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
