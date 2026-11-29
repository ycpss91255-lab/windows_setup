# 現場重放 fixture：稽核模式 setup.exe 常駐使 Init 一律被拒（#495）

用途：`test/powershell/unit/init_audit_setup_host_tests.ps1` 重放全新安裝後在稽核模式 Administrator 桌面執行 `init.cmd`，重新檢查 6 次（約 30 秒）後仍以 `RejectUnknownSetupState` 拒絕，唯一不符條件為「同一工作階段仍有安裝或系統準備程序（setup.exe）」的問題。

## 欄位來源

- `UnfixedRoute`、`UnfixedRechecks`、`UnfixedReason`、`ImageState`：候選包（含 #482）在該次執行顯示的拒絕訊息原文（螢幕擷取）。
- `ObservedModeFacts`、`ObservedContext`：由拒絕訊息反推。#482 的拒絕訊息會逐條列出全部不符條件，當次只列出 setup.exe 一項，因此其餘條件（組建、產品類型、WinPE、OOBE API、設定檔、桌面擁有者、OOBE 程序）當時皆相符；`Build` 取自同次訊息顯示的 Windows 10.0.26300。
- `ObservedSessionProcesses`：同次以診斷腳本列出同一工作階段的相關程序名稱。
- `Sid`：以合成值 `S-1-5-21-1-2-3-500` 取代實際 SID，只保留內建 Administrator 的 `-500` 結尾。

## 未知（待實機確認）

- 現場只記錄程序名稱，**沒有路徑、命令列、父程序與擁有者**。`AssumedSetupProcess` 標示 `Confirmed=false`：依據是 Windows 本機 `System32\oobe\windeploy.exe` 內嵌字串 `%windir%\system32\oobe\setup.exe`（以無參數形式啟動），並非現場量測，也不是 Microsoft 公開文件記載。
- 修正後的拒絕紀錄會保存同工作階段安裝類程序的路徑、命令列、父程序與擁有者，實機未修／已修對照時應先以此確認上述假設。

## 限制

- 結果只代表該台電腦在該次系統狀態，不可直接套用至另一臺電腦。
