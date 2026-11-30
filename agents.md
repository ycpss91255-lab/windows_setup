# Windows 設定工具儲存庫契約

本儲存庫保存 Windows 設定腳本、NUC8 硬體設定檔、設定範本與已釘選的第三方原始碼。使用者名稱、SID、家目錄與磁碟代號須動態取得，不寫死個人帳號或電腦 IP。

## 變更與驗證

- 修改前查看 Git 狀態與相關模組，保留未提交內容；不得以破壞性清理或強制覆蓋取得乾淨工作樹。
- 每個問題修正與功能開發先執行能重現需求的測試，確認因預期行為缺失而失敗；不提交紅燈狀態，在建立 PR 時的描述記錄命令、預期失敗原因、實際失敗輸出及退出碼。環境故障不是紅燈證據，不提交機密或私人紀錄。
- 以最小修改使測試通過，重跑相同測試與受影響案例；測試與對應實作放在同一筆綠色提交，每筆提交都須可獨立建置並通過適用測試。重構另成綠色提交；不可刪除案例、空測或弱化斷言求綠。
- 純文件變更標示為文件並記錄實際核對方式，不偽造紅燈。含可執行契約的變更仍依上述流程驗證。
- 每筆提交以繁體中文標題簡述結果，新提交不使用「測試（紅）」「修改（綠）」等階段前綴；正文記錄理由、影響、真實驗證與限制，進行中狀態須明示。已存在歷史不重寫、不倒填，本規則只適用新工作。
- 驗證個別提交時，使用獨立 detached 工作樹或其他不改寫歷史的快照；不可用 `git rebase --exec` 驗證。
- Windows 腳本須由 Windows PowerShell 5.1 解析；語法檢查不能描述為另一臺全新電腦的實機結果。系統狀態受更新、硬體與網路影響，驗收結果不得直接套用至另一臺電腦。

## 資料與發行

- 不提交密碼、SSH 私鑰、Token、個人登入資料、每機執行結果、診斷紀錄、快取或備份；不得複製既有私鑰至其他電腦，也不可將站點 IP 範例當作實際部署資料。
- 驅動、安裝二進位與 `package_hashes.json` 由既有工具包雜湊流程管理並排除 Git；主包不內嵌驅動 payload，未選驅動包預設略過。Git 不取代驅動包完整性檢查。
- 工具包可放在任意可寫入的非桌面路徑；不自動搬移或綁定特定使用者、磁碟代號。
- 版本由 `.version`、`doc/changelog/changelog.md` 與 Prepare-Release 管理；標籤提交必須在 main 歷史，不得移動或重用已發布標籤。GitHub Release 使用內建來源下載，不另傳重複 ZIP／SHA256；不得把未完成實機驗收寫成通過。
- 操作文件集中於根目錄 `readme.md`；讀者導向變更紀錄放 `doc/changelog/changelog.md`，遵循同目錄 conventions，不新增重複根目錄變更紀錄。

## 合併與歷史

- 日常變更走工作分支與 Pull Request，最終 PR HEAD 須通過 `classify` 依變更選出的必要檢查及 `ci-rollup` 後才合併，不以直接推送 main 繞過門檻。main 使用 merge queue：PR 階段只要求最終 PR HEAD 通過 `classify` 選中的檢查與 `ci-rollup`；加入佇列後，`merge_group` 對「合進 main 之後的結果」執行完整套件，必要檢查 `ci-rollup` 通過才合併。純文件 PR（根目錄 `*.md`、`license`、`doc/**/*.md`、`.github/pull_request_template.md`）只需跑輕量文件檢查，不跑 PowerShell 全源量測、isolated-tests、docker-tests；含程式碼的 PR 只跑受影響的 suite（由測試與程式內容的引用鏈推導）、合併標題核對與設定包唯讀驗證，不跑全來源覆蓋率、聚合、需求驗收與容器測試；共用或全域路徑（workflow、Go、依賴、容器、測試輔助）、無任何測試引用的路徑、受影響範圍過大、分類失敗或無法判斷時，一律跑完整套件，並在 classify 與 `ci-rollup` 的 step summary 明確標示「改跑完整套件」及原因。push 到 main、merge_group 與 tag 一律跑完整套件，並強制全來源覆蓋率與容器測試，且不接受任何分類略過；`ci-rollup` 只在對應 `select_*` 明確為 `false` 時接受該工作被略過。
- PR 事件的來源前置核對只要求事件 SHA 自洽（PR 身分、head 未被替換、checkout tree 等於事件合併結果），不要求 base 等於當下 main；`merge_group` 事件維持嚴格核對，合併前驗證的是佇列合成後的實際組合。main push 的品質索引與 Pages 發布只處理仍為 main 最新的 run；被後續合併取代的 run（其 SHA 是當前 main 的祖先）明確跳過，來源欄位（分支、事件、嘗試次數、run id）不符或非祖先關係仍使工作失敗。
- 建立 PR 時在描述記錄相關範圍與初始測試證據；建立後所有補充資訊（包括新增 TDD 紅／綠燈證據、重測、CI 與獨立審查）使用 `gh pr comment` 新增留言，不修改原描述補充資訊。
- 只使用 merge commit；禁止 squash、rebase merge、fixup 及任何改寫已推送歷史的做法。合併提交標題使用「合併：」加中文結果。既有提交與 SHA 保留。
- `git log --first-parent` 顯示主線合併總覽，`git log` 顯示完整提交歷史。合併佇列產生的合併提交使用 GitHub 預設標題（`Merge pull request #<編號> from <owner>/<分支>`），無法自訂；PR 標題維持繁體中文「領域：結果」並作為合併提交正文，mergecheck 會在 pull_request、push、tag 與 merge_group 事件核對標題格式、正文與第二個父提交必須是該 PR 的 head。人工合併仍使用「合併：」加中文結果。合併佇列的合併方式固定為 merge commit（ruleset `main merge queue`：`MERGE`、`ci-rollup` 必要、禁止 force push 與刪除、無繞過者），不得改為 squash 或 rebase，也不得移除必要檢查。
- PR 階段的合併標題檢查除「合併：」外，只另接受 GitHub「更新分支」同步主線產生的 `Merge branch 'main' into <本 PR 的 head 分支>`，且須通過結構核對：第一個父提交為 PR 分支原有提交、第二個父提交為 base 當時 main 的祖先、tree 等於兩父提交無衝突合併的結果；有衝突或帶入額外內容的同步仍須人工合併並使用「合併：」標題。此例外用於 pull_request、merge_group、main push 事件，以及 tag 與 main 手動執行的歷史掃描（沿 main 第一父鏈逐步套用 main push 核對）；合併佇列與 main push（before 之後）範圍內的同步合併，其分支名稱須由範圍內已核對的佇列合併提交（`Merge pull request #<n> from <本倉庫>/<分支>`）背書。
- 提交訊息輔助檢查依 `readme.md` 明確選用，不自動安裝或覆蓋既有 hook；工具只提供有限提示，實際 TDD、單一任務與機密排除仍須人工審查。

## 編碼與架構

- PowerShell 腳本維持 UTF-8 BOM，以相容 Windows PowerShell 5.1；SSH 設定檔使用 UTF-8 無 BOM。自有目錄使用小寫與底線，第三方內容保留上游原名與授權。
- 新增自有通用流程的檔案與函式採中性 setup 命名；NUC 字樣用於 NUC8 硬體專屬邏輯。既有部署相容所需的舊入口轉接或名稱映射可以保留。
- 每個設定模組可獨立執行，一鍵入口依序呼叫；新增檢查須如實回報失敗。
- `core`／`modules` 是 Windows 執行樹；`script/test`、`script/release`、`script/package` 是維護工具；`test/powershell` 與 `test/go` 放分層案例。Go 模組僅管理維護工具，一般 Windows 使用者不需安裝 Go。
- 依賴只能由維護工具與案例指向 runtime；runtime 不得引用 `script`、`test`、`.github`。既有 ProgramData、排程工作、防火牆規則、RunOnce、互斥鎖與初始化所有權標記識別保留，避免破壞續跑與部署；沿用 `NUC8-LAN-Ping-v4`／`NUC8-LAN-Ping-v6` 及 `NUC LAN Ping ICMPv4`／`NUC LAN Ping ICMPv6` 顯示名稱。
