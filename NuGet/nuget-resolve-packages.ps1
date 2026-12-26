param(
    [switch]$Pause
)
Set-Location -Path $PSScriptRoot
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# ===== Variables =====
$scriptVersion = '20261226-00'
$exitCode = 0
$nugetSourceList = @(
    @{ id = 'nuget.org'; url = 'https://api.nuget.org/v3/index.json' }
)
$nugetRepository = @{ id = 'nuget.org'; url = 'https://api.nuget.org/v3/index.json' }
do {


    # ===== Require =====
    # 檢查檔案
    $csprojFile = Get-ChildItem -Path . -Filter '*.csproj' -File | Select-Object -First 1
    if (-not $csprojFile) {
        Write-Host "[ERROR] 找不到 .csproj 檔案"
        $exitCode = 1
        break
    }
    if ($exitCode -ne 0) { break }

    # 移除資料夾
    foreach ($directoryPath in './nuget_caches', './obj', './packages') {
        if (Test-Path $directoryPath) {
            Remove-Item -Path $directoryPath -Recurse -Force
        }
    }

    # 移除檔案
    foreach ($fileName in 'nuget.config', 'package-lock.json', 'package-all.txt', 'package-adding.txt', 'package-updating.txt', 'package-license.txt') {
        if (Test-Path $fileName) {
            Remove-Item $fileName -Force
        }
    }

    # 整併 nugetRepository 至 nugetSourceList
    if (-not ($nugetSourceList | Where-Object { $_.url -eq $nugetRepository.url })) {

        # nugetSourceId
        $suffix = 2
        $nugetSourceId = $nugetRepository.id
        while ($nugetSourceList | Where-Object { $_.id -eq $nugetSourceId }) {
            $nugetSourceId = "$($nugetRepository.id)$suffix"
            $suffix++
        }

        # nugetSource
        $nugetSource = $nugetRepository.Clone()
        $nugetSource.id = $nugetSourceId
        $nugetSourceList += $nugetSource
    }


    # ===== Execute =====
    Write-Host "-------------------------------------------------------------------------------"
    Write-Host "nuget-resolve-packages"
    Write-Host "-------------------------------------------------------------------------------"
    Write-Host

    # 建立 nuget.config (nugetSourceList)
    $nugetConfigContent = [System.Collections.Generic.List[string]]::new()
    $nugetConfigContent.Add('<?xml version="1.0" encoding="utf-8"?>')
    $nugetConfigContent.Add('<configuration>')
    $nugetConfigContent.Add('    <packageSources>')
    $nugetConfigContent.Add('        <clear />')
    foreach ($nugetSource in $nugetSourceList) {
        $nugetConfigContent.Add("        <add key=""$($nugetSource.id)"" value=""$($nugetSource.url)"" />")
    }
    $nugetConfigContent.Add('    </packageSources>')
    $nugetConfigContent.Add('    <packageSourceCredentials>')
    foreach ($nugetSource in $nugetSourceList) {
        if ($nugetSource.token) {
            $nugetConfigContent.Add("        <$($nugetSource.id)>")
            $nugetConfigContent.Add("            <add key=""Username"" value=""PAT"" />")
            $nugetConfigContent.Add("            <add key=""ClearTextPassword"" value=""$($nugetSource.token)"" />")
            $nugetConfigContent.Add("        </$($nugetSource.id)>")
        } elseif ($nugetSource.username -and $nugetSource.password) {
            $nugetConfigContent.Add("        <$($nugetSource.id)>")
            $nugetConfigContent.Add("            <add key=""Username"" value=""$($nugetSource.username)"" />")
            $nugetConfigContent.Add("            <add key=""ClearTextPassword"" value=""$($nugetSource.password)"" />")
            $nugetConfigContent.Add("        </$($nugetSource.id)>")
        }
    }
    $nugetConfigContent.Add('    </packageSourceCredentials>')
    $nugetConfigContent.Add('    <config>')
    $nugetConfigContent.Add('        <add key="PackageSaveMode" value="nuspec;nupkg" />')
    $nugetConfigContent.Add('    </config>')
    $nugetConfigContent.Add('</configuration>')
    Set-Content 'nuget.config' -Value $nugetConfigContent -Encoding UTF8

#$NugetExe = "C:\Users\B2999\Desktop\package\nuget.exe"

    # 建立 package-all.txt
    #& $NugetExe restore `
	& "$PSScriptRoot\nuget.exe" restore `
        $csprojFile.FullName `
        "-ConfigFile" "nuget.config" `
        "-PackagesDirectory" "./nuget_caches" `
        "-NoHttpCache" `
        "-NonInteractive"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] nuget restore 執行失敗 (nugetSourceList)"
        $exitCode = 1
        break
    }           
    $allList = @(Get-ChildItem -Path './nuget_caches' -Filter '*.nuspec' -File -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
        [xml]$nuspecXml = Get-Content $_.FullName -Encoding UTF8
        $versionParts   = $nuspecXml.package.metadata.version.Split('-', 2)
        $versionLabel   = $versionParts[0]
        $versionRelease = $versionParts[1]
        $versionSegments = @($versionLabel.Split('.'))
        if ($versionSegments.Count -lt 3) {
            $versionSegments = $versionSegments + (@('0') * (3 - $versionSegments.Count))
        } elseif ($versionSegments.Count -eq 4 -and $versionSegments[3] -eq '0') {
            $versionSegments = $versionSegments[0..2]
        }
        $versionLabel = $versionSegments -join '.'
        if ($versionRelease) {
            $versionLabel = "$versionLabel-$versionRelease"
        }
        [PSCustomObject]@{
            name    = $nuspecXml.package.metadata.id
            version = $versionLabel
        }
    } | Where-Object { $_.name -and $_.version } | Sort-Object -Property name, version -Unique)
    Set-Content 'package-all.txt' -Value ($allList | ForEach-Object { "$($_.name) $($_.version)" }) -Encoding UTF8
    Write-Host
    Write-Host 
    Write-Host "[INFO] ------------------------------------------------------------------------"
    Write-Host "[INFO] 已建立 package-all.txt"

    # 取得 packageBaseUrl 
    $packageBaseUrl = $null
    $resourceMode   = $null
    try {
        $serviceIndex = Invoke-RestMethod -Uri $nugetRepository.url -Method Get -TimeoutSec 15 -ErrorAction Stop
        if (-not $packageBaseUrl) {
            $packageBaseUrl = ($serviceIndex.resources | Where-Object { $_.'@type' -like 'PackageBaseAddress/*' } | Select-Object -First 1).'@id'
            if ($packageBaseUrl) { $resourceMode = 'flat' }
        }
        if (-not $packageBaseUrl) {
            $packageBaseUrl = ($serviceIndex.resources | Where-Object { $_.'@type' -eq 'RegistrationsBaseUrl' } | Select-Object -First 1).'@id'
            if ($packageBaseUrl) { $resourceMode = 'registration' }
        }
    } catch {
        $packageBaseUrl = $null
    }
    if (-not $packageBaseUrl) {
        Write-Host "[ERROR] 無法解析 nugetRepository 的 PackageBaseAddress 或 RegistrationsBaseUrl"
        $exitCode = 1
        break
    }
    $packageBaseUrl = $packageBaseUrl.TrimEnd('/')

    # 建立 package-adding.txt
    $addingList = [System.Collections.Generic.List[object]]::new()
    foreach ($package in $allList) {
        $packageId  = $package.name.ToLower()
        $packageUrl = "$packageBaseUrl/$packageId/index.json"
        $isAdding = $true
        try {
            $null = Invoke-WebRequest -Uri $packageUrl -Method Head -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
            $isAdding = $false
        } catch { }
        if ($isAdding) {
            $addingList.Add($package)
        }
    }
    Set-Content 'package-adding.txt' -Value ($addingList | ForEach-Object { "$($_.name) $($_.version)" }) -Encoding UTF8
    if ($addingList.Count -gt 0) {
        Write-Host "[INFO] 已建立 package-adding.txt ($($addingList.Count)個套件需新套件審查)" -ForegroundColor Red
    } else {
        Write-Host "[INFO] 已建立 package-adding.txt"
    }

    # 建立 package-updating.txt 
    $updatingList = [System.Collections.Generic.List[string]]::new()
    foreach ($package in $allList) {
        $packageId      = $package.name.ToLower()
        $packageVersion = $package.version.ToLower()
        $packageUrl     = $null
        $isUpdating     = $true
        switch ($resourceMode) {
            'flat'         { $packageUrl = "$packageBaseUrl/$packageId/$packageVersion/$packageId.$packageVersion.nupkg" }
            'registration' { $packageUrl = "$packageBaseUrl/$packageId/$packageVersion.json" }
            default {
                Write-Host "[ERROR] 未知的 resourceMode: $resourceMode"
                $exitCode = 1
                break
            }
        }
        try {
            $null = Invoke-WebRequest -Uri $packageUrl -Method Head -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
            $isUpdating = $false
        } catch { }
        $isAdding = $addingList | Where-Object { $_.name -eq $package.name }
        if ($isUpdating -and -not $isAdding) {
            $updatingList.Add("$($package.name) $($package.version)")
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

    # 讀取 nuspec 的授權 (license expression / license file / licenseUrl)，版本格式與 package-all.txt 相同
    $licenseMap = @{}
    foreach ($nuspecFile in Get-ChildItem -Path './nuget_caches' -Filter '*.nuspec' -File -Recurse -ErrorAction SilentlyContinue) {
        $licenseNuspecXml = [xml](Get-Content $nuspecFile.FullName -Encoding UTF8)
        $licenseVersionParts    = $licenseNuspecXml.package.metadata.version.Split('-', 2)
        $licenseVersionSegments = @($licenseVersionParts[0].Split('.'))
        if ($licenseVersionSegments.Count -lt 3) {
            $licenseVersionSegments = $licenseVersionSegments + (@('0') * (3 - $licenseVersionSegments.Count))
        } elseif ($licenseVersionSegments.Count -eq 4 -and $licenseVersionSegments[3] -eq '0') {
            $licenseVersionSegments = $licenseVersionSegments[0..2]
        }
        $licenseVersion = $licenseVersionSegments -join '.'
        if ($licenseVersionParts[1]) {
            $licenseVersion = "$licenseVersion-$($licenseVersionParts[1])"
        }
        $licenseNode = $licenseNuspecXml.package.metadata.license
        $licenseUrl  = "$($licenseNuspecXml.package.metadata.licenseUrl)".Trim()
        if ($licenseNode -is [System.Xml.XmlElement]) {
            $license = $(if ($licenseNode.type -eq 'file') { "file:$($licenseNode.InnerText.Trim())" } else { $licenseNode.InnerText.Trim() })
        } elseif ($licenseNode) {
            $license = "$licenseNode".Trim()
        } elseif ($licenseUrl -match '^https?://licenses\.nuget\.org/(.+)$') {
            $license = [System.Uri]::UnescapeDataString($Matches[1])
        } else {
            $license = $licenseUrl
        }
        $licenseMap["$($licenseNuspecXml.package.metadata.id) $licenseVersion"] = $license
    }
    $addingNameList = @($addingList | ForEach-Object { "$($_.name) $($_.version)" })
    $licenseRowList = [System.Collections.Generic.List[object]]::new()
    foreach ($package in $allList) {
        $packageName = "$($package.name) $($package.version)"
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
    foreach ($directoryPath in './nuget_caches', './obj') {
        if (Test-Path $directoryPath) {
            Remove-Item -Path $directoryPath -Recurse -Force
        }
    }

    # 移除檔案
    foreach ($fileName in 'nuget.config') {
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
