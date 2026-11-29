# 現場重放 fixture：稽核模式同工作階段 setup.exe 使 Init 被拒（#495）

用途：`test/powershell/unit/init_audit_setup_host_tests.ps1` 重放下列現場情境。全新安裝後在稽核模式 Administrator 桌面執行 `init.cmd`，重新檢查 6 次（約 30 秒）後仍以 `RejectUnknownSetupState` 拒絕，唯一不符條件是「同一工作階段仍有安裝或系統準備程序（setup.exe）」。

## 欄位來源

- `ObservedModeFacts`、`ObservedContext`、`ImageState`、`UnfixedRechecks`、`UnfixedReason`：取自候選包（含 #482）在現場寫出的兩份本機拒絕紀錄（`RejectRecords`），兩份內容相同，照原值保留。
- `ObservedSessionProcesses`：同次以診斷腳本列出的同一工作階段相關程序名稱。
- `ObservedTimeline`：取自同臺 `C:\Windows\Panther\UnattendGC\setupact.log` 與 `C:\Windows\Panther\setupact.log` 的 windeploy、audit、Sysprep 紀錄，只保留時間與程序啟動。
- `Sid`：以合成值 `S-1-5-21-1-2-3-500` 取代實際 SID，只保留內建 Administrator 的 `-500` 結尾。

## 未知（待實機確認）

- 現場只記錄程序名稱，**沒有路徑、命令列、父程序與擁有者**。
- 紀錄顯示 windeploy.exe 在 specialize 階段啟動的 `System32\oobe\setup.exe` 已在稽核模式開機前結束（exit 0x0）。稽核開機只記錄 `audit.exe /system`、`audit.exe /user` 與 `sysprep.exe /reboot`，沒有任何 `setup.exe` 啟動紀錄，因此被拒時的 `setup.exe` 不是 windeploy 啟動的那一個，啟動來源未知。
- 09:46 Init 已通過並執行 Sysprep，可見該 `setup.exe` 約 5 分鐘內已不在同工作階段，不是常駐程序。
- `AssumedSetupProcess`（`System32\oobe\setup.exe`、無參數）標示 `Confirmed=false`，只是測試用的假設，不是現場量測，也不是 Microsoft 公開文件記載。在稽核模式重新蒐集身分與存活時間之前，不據此放寬判斷。
- 修正後的拒絕紀錄會保存同工作階段安裝類程序的路徑、命令列、父程序與擁有者，供下次實機蒐集。

## 限制

- 結果只代表該臺電腦在該次系統狀態，不可直接套用至另一臺電腦。
