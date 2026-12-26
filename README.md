# CLK.PackageLab

套件管理工具集，提供 Maven、NPM、NuGet、PyPI 套件的計算與下載腳本。

---

## 套件計算腳本 (Maven / NPM / NuGet / PyPI)

### 功能說明

從套件引用檔解析所有相依套件（含遞移相依），並產生以下輸出檔案：

| 檔案 | 說明 |
|------|------|
| `package-lock.*` | 相依套件的鎖定清單（**Maven** 用 `.xml`，**NPM / NuGet** 用 `.json`） |
| `package-all.txt` | 完整相依的套件清單 |
| `package-adding.txt` | **需要新套件審查**的套件清單 |
| `package-updating.txt` | **需要升級套件版本**的套件清單 |
| `package-license.txt` | **授權不在允許清單內**的套件清單，並標註是否屬於 adding / updating |

### 腳本清單

| 類型   | PowerShell | Batch |
|--------|-----------|-------|
| Maven  | [Maven/maven-resolve-packages.ps1](Maven/maven-resolve-packages.ps1) | [Maven/maven-resolve-packages.bat](Maven/maven-resolve-packages.bat) |
| NPM    | [NPM/npm-resolve-packages.ps1](NPM/npm-resolve-packages.ps1) | [NPM/npm-resolve-packages.bat](NPM/npm-resolve-packages.bat) |
| NuGet  | [NuGet/nuget-resolve-packages.ps1](NuGet/nuget-resolve-packages.ps1) | [NuGet/nuget-resolve-packages.bat](NuGet/nuget-resolve-packages.bat) |
| PyPI   | [PyPI/pypi-resolve-packages.ps1](PyPI/pypi-resolve-packages.ps1) | [PyPI/pypi-resolve-packages.bat](PyPI/pypi-resolve-packages.bat) |

### 操作說明

1. 建立一個空資料夾，將腳本與套件引用檔一同放入。

   目錄結構範例：
   ```
   my-folder/
   ├── pom.xml                        ← Maven 套件引用檔
   ├── maven-resolve-packages.bat
   ├── package.json                   ← NPM 套件引用檔
   ├── npm-resolve-packages.bat
   ├── package.csproj                 ← NuGet 套件引用檔
   ├── nuget-resolve-packages.bat
   ├── requirements.txt                ← PyPI 套件引用檔
   └── pypi-resolve-packages.bat
   ```

2. 執行腳本：

   ```batch
   :: Maven
   maven-resolve-packages.bat

   :: NPM
   npm-resolve-packages.bat

   :: NuGet
   nuget-resolve-packages.bat

   :: PyPI
   pypi-resolve-packages.bat
   ```

3. 腳本執行中，看到下列畫面，代表執行完畢：

   <!-- 截圖 -->

4. 執行完成後，確認 `package-lock.*`、`package-all.txt`、`package-adding.txt`、`package-updating.txt`、`package-license.txt` 已產生。

### 授權檢查

腳本會讀取解析過程中已取得的套件資訊來判定授權，不需要另外安裝工具：

| 類型  | 授權來源 |
|-------|---------|
| Maven | `.m2` 內的 pom `<licenses>`，自身未宣告時往 parent pom 查找 |
| NPM   | `package-lock.json` 的 `license`，未記錄時查詢來源 registry |
| NuGet | nuspec 的 `<license>` / `<licenseUrl>` |
| PyPI  | pip report 的 `license_expression` / License classifier / `license` |

授權規則設定在腳本後段「建立 package-license.txt」區塊的開頭，四支腳本必須保持一致（測試會檢查）：

| 設定 | 說明 |
|------|------|
| `$licenseShortList` | 授權簡寫對照表：授權名稱完整符合正規表示式（不分大小寫）時轉成簡寫，例如 `The Apache Software License, Version 2.0` → `Apache-2.0`。由上往下比對，都不符合時維持原名稱；網址、檔案等無法判定的授權轉成 `unknown` |
| `$licenseAllowList` | 授權允許清單：列出允許的授權簡寫，例如 `MIT`、`Apache-2.0` |

- 授權簡寫不在允許清單內，或找不到授權（`unknown`）的套件，會列入 `package-license.txt`，腳本以 exit code `1` 結束。
- Maven 的 `pom` 套件（parent pom / BOM，只是建置設定、不含程式碼）不做授權檢查，但仍會列在 `package-adding.txt`、`package-updating.txt`。
- 多重授權用 `OR`、`+`、` / ` 分隔時，只要其中一個在清單內就算允許；用 `AND` 分隔時，每一個都要在清單內。

`package-license.txt` 欄位順序：類型、授權（簡寫）、套件。類型是 `adding`（需要新套件審查）、`updating`（需要升級套件版本）或 `-`（兩者皆非）。

```
-        GPL-2.0-FOSS           | com.mysql:mysql-connector-j:jar:8.0.33
updating MetaStuff, Ltd License | dom4j:dom4j:jar:1.6.1-atlassian-4
-        unknown                | oro:oro:jar:2.0.8
```

### 測試

| 測試 | 說明 |
|------|------|
| `Tests\license-tests.bat` | 單元測試：從四支腳本擷取授權掃描區塊，搭配測試資料執行，驗證允許清單判定、各類型授權讀取、畫面訊息與 exit code；並檢查四支腳本的允許清單一致、不使用 function、與加入授權掃描前的版本相比只修改畫面輸出。不需連網，約一分鐘內完成 |
| `Tests\resolve-tests.bat` | 端對端測試：用各資料夾的套件引用檔實際執行四支腳本，比對 `package-adding.txt`、`package-updating.txt`、`package-license.txt`、畫面訊息與 exit code 是否與 `Tests\expected\` 一致，需要連網，約需數分鐘 |

各資料夾的套件引用檔內含測試案例：

| 類型  | 測試案例 |
|-------|---------|
| Maven | `mysql-connector-j`（授權不在清單）、`atlassian-util-concurrent`（adding）、`commons-httpclient:3.1-atlassian-2`（updating）、`dom4j:1.6.1-atlassian-4`（updating + 授權不在清單） |
| NPM   | `@ckeditor/ckeditor5-utils`（GPL）、`@fortawesome/fontawesome-free`（AND 組合中含不在清單的 OFL） |
| NuGet | `iTextSharp`（AGPL）、`Newtonsoft.Json 6.0.8`（licenseUrl 無法判定） |
| PyPI  | `html2text`（GPL） |

修改套件引用檔或允許清單後，先確認輸出內容正確，再執行 `resolve-tests.ps1 -Update` 更新預期結果（可用 `-Type Maven` 只跑單一類型）。

看到 `[SUCCESS] 所有測試通過` 代表全部通過，有失敗時會列出 `[FAIL]` 的差異。

---

## 套件下載腳本 (Maven / NPM / NuGet / PyPI)

### 功能說明

根據 `package.txt` 清單，從來源 Registry 下載套件，並產生以下輸出資料夾：

| 資料夾 | 說明 |
|--------|------|
| `packages/` | 所有下載的套件檔案 |

### 腳本清單

| 類型   | PowerShell | Batch |
|--------|-----------|-------|
| Maven  | [Maven/maven-fetch-packages.ps1](Maven/maven-fetch-packages.ps1) | [Maven/maven-fetch-packages.bat](Maven/maven-fetch-packages.bat) |
| NPM    | [NPM/npm-fetch-packages.ps1](NPM/npm-fetch-packages.ps1) | [NPM/npm-fetch-packages.bat](NPM/npm-fetch-packages.bat) |
| NuGet  | [NuGet/nuget-fetch-packages.ps1](NuGet/nuget-fetch-packages.ps1) | [NuGet/nuget-fetch-packages.bat](NuGet/nuget-fetch-packages.bat) |
| PyPI   | [PyPI/pypi-fetch-packages.ps1](PyPI/pypi-fetch-packages.ps1) | [PyPI/pypi-fetch-packages.bat](PyPI/pypi-fetch-packages.bat) |

### 操作說明

> **注意：下載腳本必須放在需求單資料夾內才能正確執行。**
>
> 資料夾名稱格式：`XXXXXXXXXXXX-XX`（12 位數字 + 連字號 + 2 位數字）
>
> 範例：`202406240001-01`

1. 在需求單資料夾中建立對應的子資料夾，並將腳本與 `package.txt` 一同放入。

   目錄結構範例：
   ```
   202406240001-01/
   ├── package.txt
   ├── maven-fetch-packages.ps1
   ├── maven-fetch-packages.bat
   ```

2. 確認 `package.txt` 存在，格式依生態系不同：

   | 類型   | 格式 | 範例 |
   |--------|------|------|
   | Maven  | `groupId:artifactId:version` | `org.springframework:spring-core:6.1.0` |
   | NPM    | `name@version` | `lodash@4.17.21` |
   | NuGet  | `name/version` | `Newtonsoft.Json/13.0.3` |
   | PyPI   | `name==version` | `requests==2.31.0` |

3. 執行腳本：

   ```batch
   :: Maven
   maven-fetch-packages.bat

   :: NPM
   npm-fetch-packages.bat

   :: NuGet
   nuget-fetch-packages.bat

   :: PyPI
   pypi-fetch-packages.bat
   ```

4. 執行腳本後，看到下列畫面，代表執行完畢：

   <!-- 截圖 -->

5. 執行完成後，確認 `packages/` 資料夾已產生，內含所有套件檔案。

   <!-- 截圖 -->
