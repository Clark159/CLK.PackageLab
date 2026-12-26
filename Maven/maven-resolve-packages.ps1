param(
    [switch]$Pause
)
Set-Location -Path $PSScriptRoot
$OutputEncoding = [System.Text.Encoding]::UTF8
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8

# ===== Variables =====
$scriptVersion = '20261226-00'
$exitCode = 0
$projectGroupId    = 'com.example'
$projectArtifactId = 'packages'
$projectVersion    = '1.0.0'
$mavenSourceList   = @(
    @{ id = 'central'; url = 'https://repo.maven.apache.org/maven2/' }
    @{ id = 'atlassian'; url = 'https://maven.artifacts.atlassian.com/' }
)
$mavenRepository   = @{ id = 'central'; url = 'https://repo.maven.apache.org/maven2/' }
do {


    # ===== Require =====
    # 檢查檔案
    foreach ($fileName in 'pom.xml') {
        if (-not (Test-Path $fileName)) {
            Write-Host "[ERROR] 找不到 $fileName"
            $exitCode = 1
            break
        }
    }
    if ($exitCode -ne 0) { break }

    # 移除資料夾
    foreach ($directoryPath in './.m2', './packages') {
        if (Test-Path $directoryPath) {
            Remove-Item -Path $directoryPath -Recurse -Force
        }
    }

    # 移除檔案
    foreach ($fileName in 'settings.xml', 'package-lock.xml', 'package-all.txt', 'package-adding.txt', 'package-updating.txt', 'package-license.txt') {
        if (Test-Path $fileName) {
            Remove-Item $fileName -Force
        }
    }

    # 整併 mavenRepository 至 mavenSourceList
    if (-not ($mavenSourceList | Where-Object { $_.url -eq $mavenRepository.url })) {

        # mavenSourceId
        $suffix = 2
        $mavenSourceId = $mavenRepository.id        
        while ($mavenSourceList | Where-Object { $_.id -eq $mavenSourceId }) {
            $mavenSourceId = "$($mavenRepository.id)$suffix"
            $suffix++
        }

        # mavenSource
        $mavenSource = $mavenRepository.Clone()
        $mavenSource.id = $mavenSourceId
        $mavenSourceList += $mavenSource
    }


    # ===== Execute =====
    Write-Host "-------------------------------------------------------------------------------"
    Write-Host "maven-resolve-packages"
    Write-Host "-------------------------------------------------------------------------------"
    Write-Host

    # 建立 settings.xml (mavenSourceList)
    $settingsContent = [System.Collections.Generic.List[string]]::new()
    $settingsContent.Add('<?xml version="1.0" encoding="UTF-8"?>')
    $settingsContent.Add('<settings xmlns="http://maven.apache.org/SETTINGS/1.0.0"')
    $settingsContent.Add('          xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"')
    $settingsContent.Add('          xsi:schemaLocation="http://maven.apache.org/SETTINGS/1.0.0 https://maven.apache.org/xsd/settings-1.0.0.xsd">')
    $settingsContent.Add('    <profiles>')
    $settingsContent.Add('        <profile>')
    $settingsContent.Add('            <id>default</id>')
    $settingsContent.Add('            <repositories>')
    foreach ($mavenSource in $mavenSourceList) {
        $settingsContent.Add('                <repository>')
        $settingsContent.Add("                    <id>$($mavenSource.id)</id>")
        $settingsContent.Add("                    <url>$($mavenSource.url)</url>")
        $settingsContent.Add('                </repository>')
    }
    $settingsContent.Add('            </repositories>')
    $settingsContent.Add('            <pluginRepositories>')
    foreach ($mavenSource in $mavenSourceList) {
        $settingsContent.Add('                <pluginRepository>')
        $settingsContent.Add("                    <id>$($mavenSource.id)</id>")
        $settingsContent.Add("                    <url>$($mavenSource.url)</url>")
        $settingsContent.Add('                </pluginRepository>')
    }
    $settingsContent.Add('            </pluginRepositories>')
    $settingsContent.Add('        </profile>')
    $settingsContent.Add('    </profiles>')
    $settingsContent.Add('    <mirrors>')
    foreach ($mavenSource in $mavenSourceList) {
        $settingsContent.Add('        <mirror>')
        $settingsContent.Add("            <id>$($mavenSource.id)</id>")
        $settingsContent.Add("            <mirrorOf>$($mavenSource.id)</mirrorOf>")
        $settingsContent.Add("            <url>$($mavenSource.url)</url>")
        $settingsContent.Add('        </mirror>')
    }
    $settingsContent.Add('        <mirror>')
    $settingsContent.Add('            <id>default-other</id>')
    $settingsContent.Add("            <mirrorOf>*$(($mavenSourceList | ForEach-Object { ",!$($_.id)" }) -join '')</mirrorOf>")
    $settingsContent.Add("            <url>$($mavenSourceList[0].url)</url>")
    $settingsContent.Add('            <blocked>true</blocked>')
    $settingsContent.Add('        </mirror>')
    $settingsContent.Add('    </mirrors>')
    $settingsContent.Add('    <servers>')
    foreach ($mavenSource in $mavenSourceList) {
        if ($mavenSource.token) {
            $settingsContent.Add('        <server>')
            $settingsContent.Add("            <id>$($mavenSource.id)</id>")
            if ($mavenSource.username) {
                $settingsContent.Add("            <username>$($mavenSource.username)</username>")
            }
            $settingsContent.Add("            <password>$($mavenSource.token)</password>")
            $settingsContent.Add('        </server>')
        } elseif ($mavenSource.username -and $mavenSource.password) {
            $settingsContent.Add('        <server>')
            $settingsContent.Add("            <id>$($mavenSource.id)</id>")
            $settingsContent.Add("            <username>$($mavenSource.username)</username>")
            $settingsContent.Add("            <password>$($mavenSource.password)</password>")
            $settingsContent.Add('        </server>')
        }
    }
    $settingsContent.Add('    </servers>')
    $settingsContent.Add('    <activeProfiles>')
    $settingsContent.Add('        <activeProfile>default</activeProfile>')
    $settingsContent.Add('    </activeProfiles>')
    $settingsContent.Add('    <localRepository>./.m2</localRepository>')
    $settingsContent.Add('</settings>')
    Set-Content 'settings.xml' -Value $settingsContent -Encoding UTF8

    # 建立 package-all.txt (專案依賴)
    & mvn dependency:list `
        "-DoutputFile=$PSScriptRoot/package-all.txt" `
        "-Dsort=true" `
        "-Dstyle.color=never" `
        "-DappendOutput=true" `
        "-DexcludeTransitive=false" `
        "-s" "settings.xml" `
        "-gs" "settings.xml"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] mvn dependency:list 執行失敗 (mavenSourceList)"
        $exitCode = 1
        break
    }

    # 建立 package-all.txt (編譯依賴)
    & mvn dependency:resolve-plugins `
        "-DoutputFile=$PSScriptRoot/package-all.txt" `
        "-Dsort=true" `
        "-Dstyle.color=never" `
        "-DappendOutput=true" `
        "-DexcludeTransitive=false" `
        "-s" "settings.xml" `
        "-gs" "settings.xml"
    if ($LASTEXITCODE -ne 0) {
        Write-Host "[ERROR] mvn dependency:resolve-plugins 執行失敗 (mavenSourceList)"
        $exitCode = 1
        break
    }

    # 建立 package-all.txt (下載依賴)
    $repositoryFiles = Get-ChildItem -Path (Join-Path $PSScriptRoot '.m2') -Recurse -File -Include '*.pom', '*.jar' -ErrorAction SilentlyContinue
    $repositoryList = foreach ($repositoryFile in $repositoryFiles) {
        $relativePath = $repositoryFile.FullName.Substring((Join-Path $PSScriptRoot '.m2').Length).TrimStart('\', '/')
        $pathSegments = $relativePath -split '[\\/]'
        if ($pathSegments.Count -lt 4) { continue }
        $version    = $pathSegments[$pathSegments.Count - 2]
        $artifactId = $pathSegments[$pathSegments.Count - 3]
        $groupId    = ($pathSegments[0..($pathSegments.Count - 4)] -join '.')
        $packaging  = $repositoryFile.Extension.TrimStart('.')
        $namePrefix = "$artifactId-$version"
        if ($repositoryFile.BaseName -eq $namePrefix) {
            "    $($groupId):$($artifactId):$($packaging):$($version):compile"
        } elseif ($repositoryFile.BaseName.StartsWith("$namePrefix-")) {
            $classifier = $repositoryFile.BaseName.Substring($namePrefix.Length + 1)
            "    $($groupId):$($artifactId):$($packaging):$($classifier):$($version):compile"
        } else {
            continue
        }
    }
    Add-Content 'package-all.txt' -Value $repositoryList -Encoding UTF8
    Write-Host
    Write-Host
    Write-Host "[INFO] ------------------------------------------------------------------------"

    # 讀取 package-all.txt
    $mavenScopeList = 'compile', 'provided', 'runtime', 'test', 'system', 'import'
    $allList = Get-Content 'package-all.txt' -Encoding UTF8 | Where-Object { $_ -match '\S+:\S+:\S+' } | ForEach-Object {
        $packageParts = ($_ -replace '\s*-- module.*', '' -replace '\s*\(optional\)\s*', '').Trim() -split ':'
        if ($packageParts.Count -ge 6) {
            [PSCustomObject]@{
                GroupId    = $packageParts[0]
                ArtifactId = $packageParts[1]
                Packaging  = $packageParts[2]
                Classifier = $packageParts[3]
                Version    = $packageParts[4]
            }
        } elseif ($packageParts.Count -eq 5 -and $packageParts[4] -notin $mavenScopeList) {
            [PSCustomObject]@{
                GroupId    = $packageParts[0]
                ArtifactId = $packageParts[1]
                Packaging  = $packageParts[2]
                Classifier = $packageParts[3]
                Version    = $packageParts[4]
            }
        } elseif ($packageParts.Count -eq 5 -or $packageParts.Count -eq 4) {
            [PSCustomObject]@{
                GroupId    = $packageParts[0]
                ArtifactId = $packageParts[1]
                Packaging  = $packageParts[2]
                Classifier = ''
                Version    = $packageParts[3]
            }
        } else {
            [PSCustomObject]@{
                GroupId    = $packageParts[0]
                ArtifactId = $packageParts[1]
                Packaging  = 'jar'
                Classifier = ''
                Version    = $packageParts[2]
            }
        }
    }

    # 整理 package-all.txt (合併重複，移除type為maven-plugin)
    foreach ($package in $allList) {
        if ($package.Packaging -eq 'maven-plugin') {
            $package.Packaging = 'jar'
        }
    }

    # 整理 package-all.txt (合併重複，移除有對應jar的pom)
    $jarPackageList = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($package in $allList) {
        if ($package.Packaging -eq 'jar') {
            [void]$jarPackageList.Add("$($package.GroupId):$($package.ArtifactId):$($package.Version)")
        }
    }
    $allList = $allList | Where-Object {
        -not ($_.Packaging -eq 'pom' -and $jarPackageList.Contains("$($_.GroupId):$($_.ArtifactId):$($_.Version)"))
    }

    # 整理 package-all.txt (合併重複，保留第一筆)
    $allList = $allList | Group-Object GroupId, ArtifactId, Packaging, Classifier, Version | ForEach-Object {
        $_.Group[0]
    }

    # 整理 package-all.txt (輸出檔案)
    $packageContent = $allList | Sort-Object GroupId, ArtifactId, Packaging, Classifier, Version | ForEach-Object {
        if ($_.Classifier) {
            "$($_.GroupId):$($_.ArtifactId):$($_.Packaging):$($_.Classifier):$($_.Version)"
        } else {
            "$($_.GroupId):$($_.ArtifactId):$($_.Packaging):$($_.Version)"
        }
    }
    Set-Content 'package-all.txt' -Value $packageContent -Encoding UTF8
    Write-Host "[INFO] 已建立 package-all.txt"

    # 建立 package-lock.xml
    $lockContent = [System.Collections.Generic.List[string]]::new()
    $lockContent.Add('<?xml version="1.0" encoding="UTF-8"?>')
    $lockContent.Add('<project xmlns="http://maven.apache.org/POM/4.0.0"')
    $lockContent.Add('         xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"')
    $lockContent.Add('         xsi:schemaLocation="http://maven.apache.org/POM/4.0.0 https://maven.apache.org/xsd/maven-4.0.0.xsd">')
    $lockContent.Add("    <modelVersion>4.0.0</modelVersion>")
    $lockContent.Add('')
    $lockContent.Add("    <groupId>$projectGroupId</groupId>")
    $lockContent.Add("    <artifactId>$projectArtifactId-lock</artifactId>")
    $lockContent.Add("    <version>$projectVersion</version>")
    $lockContent.Add('    <packaging>pom</packaging>')
    $lockContent.Add('')
    $lockContent.Add('    <dependencyManagement>')
    $lockContent.Add('        <dependencies>')
    foreach ($package in $allList) {
        $lockContent.Add('            <dependency>')
        $lockContent.Add("                <groupId>$($package.GroupId)</groupId>")
        $lockContent.Add("                <artifactId>$($package.ArtifactId)</artifactId>")
        $lockContent.Add("                <version>$($package.Version)</version>")
        if ($package.Packaging -ne 'jar') {
            $lockContent.Add("                <type>$($package.Packaging)</type>")
        }
        if ($package.Classifier) {
            $lockContent.Add("                <classifier>$($package.Classifier)</classifier>")
        }
        $lockContent.Add('            </dependency>')
    }
    $lockContent.Add('        </dependencies>')
    $lockContent.Add('    </dependencyManagement>')
    $lockContent.Add('</project>')
    Set-Content 'package-lock.xml' -Value $lockContent -Encoding UTF8
    Write-Host "[INFO] 已建立 package-lock.xml"

    # 建立 package-adding.txt
    $addingList = [System.Collections.Generic.List[object]]::new()
    foreach ($package in $allList) {
        $groupPath  = $package.GroupId -replace '\.', '/'
        $artifactId = $package.ArtifactId
        $packageUrl = "$($mavenRepository.url.TrimEnd('/'))/$groupPath/$artifactId/"
        $isAdding = $true
        try {
            $null = Invoke-WebRequest -Uri $packageUrl -Method Head -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
            $isAdding = $false
        } catch { }
        if ($isAdding) {
            $addingList.Add($package)
        }
    }
    $addingContent = $addingList | ForEach-Object {
        if ($_.Classifier) {
            "$($_.GroupId):$($_.ArtifactId):$($_.Packaging):$($_.Classifier):$($_.Version)"
        } else {
            "$($_.GroupId):$($_.ArtifactId):$($_.Packaging):$($_.Version)"
        }
    }
    Set-Content 'package-adding.txt' -Value $addingContent -Encoding UTF8
    if ($addingList.Count -gt 0) {
        Write-Host "[INFO] 已建立 package-adding.txt ($($addingList.Count)個套件需新套件審查)" -ForegroundColor Red
    } else {
        Write-Host "[INFO] 已建立 package-adding.txt"
    }

    # 建立 package-updating.txt 
    $artifactSpecMap = @{
        'pom'         = @{ ext = 'pom'; classifier = ''        }
        'jar'         = @{ ext = 'jar'; classifier = ''        }
        'war'         = @{ ext = 'war'; classifier = ''        }
        'ear'         = @{ ext = 'ear'; classifier = ''        }
        'aar'         = @{ ext = 'aar'; classifier = ''        }
        'rar'         = @{ ext = 'rar'; classifier = ''        }
        'zip'         = @{ ext = 'zip'; classifier = ''        }
        'bundle'      = @{ ext = 'jar'; classifier = ''        }
        'ejb'         = @{ ext = 'jar'; classifier = ''        }
        'hk2-jar'     = @{ ext = 'jar'; classifier = ''        }
        'ejb-client'  = @{ ext = 'jar'; classifier = 'client'  }
        'test-jar'    = @{ ext = 'jar'; classifier = 'tests'   }
        'java-source' = @{ ext = 'jar'; classifier = 'sources' }
        'javadoc'     = @{ ext = 'jar'; classifier = 'javadoc' }
    }
    $updatingList = [System.Collections.Generic.List[string]]::new()
    foreach ($package in $allList) {
        $groupPath  = $package.GroupId -replace '\.', '/'
        $artifactId = $package.ArtifactId
        $type       = $package.Packaging
        $version    = $package.Version
        $ext        = if ($artifactSpecMap.ContainsKey($type)) { $artifactSpecMap[$type].ext } else { 'jar' }
        $classifier = if ($package.Classifier) { $package.Classifier } elseif ($artifactSpecMap.ContainsKey($type)) { $artifactSpecMap[$type].classifier } else { '' }
        $packageUrl = if ($classifier) { "$($mavenRepository.url.TrimEnd('/'))/$groupPath/$artifactId/$version/$artifactId-$version-$classifier.$ext" } else { "$($mavenRepository.url.TrimEnd('/'))/$groupPath/$artifactId/$version/$artifactId-$version.$ext" }
        $isUpdating = $true
        try {
            $null = Invoke-WebRequest -Uri $packageUrl -Method Head -UseBasicParsing -TimeoutSec 15 -ErrorAction Stop
            $isUpdating = $false
        } catch { }
        $isAdding = $addingList | Where-Object { $_.GroupId -eq $package.GroupId -and $_.ArtifactId -eq $package.ArtifactId }
        if ($isUpdating -and -not $isAdding) {
            $updatingList.Add($(if ($package.Classifier) {
                "$($package.GroupId):$($package.ArtifactId):$($package.Packaging):$($package.Classifier):$($package.Version)"
            } else {
                "$($package.GroupId):$($package.ArtifactId):$($package.Packaging):$($package.Version)"
            }))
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

    # 讀取 .m2 內 pom 的授權，自身未宣告授權時往 parent pom 查找
    $addingNameList = @($addingContent)
    $licenseRowList = [System.Collections.Generic.List[object]]::new()
    foreach ($package in $allList | Sort-Object GroupId, ArtifactId, Packaging, Classifier, Version) {
        # 排除 pom (parent pom / BOM 只是建置設定，不含程式碼)
        if ($package.Packaging -eq 'pom') { continue }
        $packageName = $(if ($package.Classifier) { "$($package.GroupId):$($package.ArtifactId):$($package.Packaging):$($package.Classifier):$($package.Version)" } else { "$($package.GroupId):$($package.ArtifactId):$($package.Packaging):$($package.Version)" })
        $license       = ''
        $pomGroupId    = $package.GroupId
        $pomArtifactId = $package.ArtifactId
        $pomVersion    = $package.Version
        for ($pomDepth = 0; $pomDepth -lt 10 -and -not $license -and $pomGroupId -and $pomArtifactId -and $pomVersion; $pomDepth++) {
            $pomPath = Join-Path '.m2' "$($pomGroupId -replace '\.', '\')\$pomArtifactId\$pomVersion\$pomArtifactId-$pomVersion.pom"
            if (-not (Test-Path $pomPath)) { break }
            try {
                $pomXml = [xml](Get-Content $pomPath -Encoding UTF8 -Raw)
            } catch { break }
            # 用 SelectSingleNode 讀子元素，避免 $_.name 取到 XmlElement 自身名稱 (license)
            $license = (@($pomXml.SelectNodes("/*[local-name()='project']/*[local-name()='licenses']/*[local-name()='license']")) | ForEach-Object {
                $pomNameNode = $_.SelectSingleNode("*[local-name()='name']")
                $pomUrlNode  = $_.SelectSingleNode("*[local-name()='url']")
                if ($pomNameNode -and $pomNameNode.InnerText.Trim()) { $pomNameNode.InnerText.Trim() } elseif ($pomUrlNode -and $pomUrlNode.InnerText.Trim()) { $pomUrlNode.InnerText.Trim() }
            } | Where-Object { $_ }) -join ' OR '
            $pomGroupId    = $pomXml.project.parent.groupId
            $pomArtifactId = $pomXml.project.parent.artifactId
            $pomVersion    = $pomXml.project.parent.version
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
    foreach ($directoryPath in './.m2') {
        if (Test-Path $directoryPath) {
            Remove-Item -Path $directoryPath -Recurse -Force
        }
    }

    # 移除檔案
    foreach ($fileName in 'settings.xml') {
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