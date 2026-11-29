# 現場重放 fixture：稽核模式同工作階段的 Edge 安裝程式使 Init 等待約 5 分鐘後仍拒絕（#495）

用途：`test/powershell/unit/init_audit_edge_installer_tests.ps1` 重放下列現場情境。全新安裝後進入稽核模式，在 Administrator 桌面執行 `init.cmd`。候選包已含有上限的約 5 分鐘等待與程序身分紀錄，Init 重新檢查 30 次後仍以 `RejectUnknownSetupState` 拒絕，唯一不符條件是「同一工作階段仍有安裝或系統準備程序（setup.exe）」。

## 欄位來源

- `RejectRecord`：現場本機拒絕紀錄（`init_reject_*.json`）原文。紀錄本身不含 SID、主機名稱與 IP。
- `ObservedProcess`：由該紀錄的 `ModeFacts.SetupProcesses` 還原的事實蒐集輸入（名稱、程序識別碼、路徑、命令列、父程序識別碼）。`SessionId` 為測試身分的工作階段。
- `ProgramFilesX86`：該路徑在 Windows 預設的 `%ProgramFiles(x86)%`。測試執行期間暫時設定此環境變數，結束後還原。
- `Sid`：合成值 `S-1-5-21-1-2-3-500`，只保留內建 Administrator 的 `-500` 結尾。

## 已知

- 擋住 Init 的 `setup.exe` 是 Edge 安裝程式：路徑位於 `%ProgramFiles(x86)%\Microsoft\Edge\Application\<版本>\Installer\`，命令列含 `--msedge --system-level`，擁有者是目前帳號，父程序已結束（`ParentName` 為空）。
- 等待約 5 分鐘後它仍存在，因此單靠延長等待無法解決。

## 判斷範圍

- 只有路徑符合上述格式（`%ProgramFiles(x86)%` 由環境變數取得，比對不分大小寫，版本段為數字點分）且命令列含 `--msedge` 時，才不視為 Windows 安裝程序阻擋；身分仍記錄在拒絕紀錄。
- 其他 `setup.exe`，取不到路徑、命令列或 `%ProgramFiles(x86)%` 時，一律照舊等待後拒絕。

## 限制

- 結果只代表該臺電腦在該次系統狀態，不可直接套用至另一臺電腦。
