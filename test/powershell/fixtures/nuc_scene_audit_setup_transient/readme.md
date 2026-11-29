# 現場重放 fixture：稽核模式暫時的 setup.exe 使 Init 約 30 秒就拒絕（#495）

用途：`test/powershell/unit/init_audit_setup_wait_tests.ps1` 重放下列現場情境。全新安裝後進入稽核模式，在 Administrator 桌面取消 Sysprep 對話框，接著執行 `init.cmd`。Init 只重新檢查 6 次（約 30 秒），就以 `RejectUnknownSetupState` 拒絕，唯一不符條件是「同一工作階段仍有安裝或系統準備程序（setup.exe）」。使用者等待數分鐘後重跑同一套工具包才通過。

## 欄位來源

- `ObservedModeFacts`、`ObservedContext`、`ImageState`、`UnfixedRechecks`、`UnfixedReason`：取自候選包（含 #482）在現場寫出的兩份本機拒絕紀錄（`RejectRecords`）。兩份內容相同，照原值保留。
- `ObservedSessionProcesses`：同次以診斷腳本列出的同一工作階段相關程序名稱。
- `ObservedTimeline`、`ObservedSetupLifetime`：取自同臺 `C:\Windows\Panther\UnattendGC\setupact.log`、`C:\Windows\Panther\setupact.log` 與 `C:\Windows\System32\Sysprep\Panther\setupact.log`，只保留時間與程序啟動、結束。
- `Sid`：以合成值 `S-1-5-21-1-2-3-500` 取代實際 SID，只保留內建 Administrator 的 `-500` 結尾。

## 已知

- `setup.exe` 是暫時程序。它至少在 09:39:40 到 09:41:16 存在，並在 09:46:14 之前消失；當時同一套工具包第三次執行 Init 已通過，並以本工具的 answer file 執行 Sysprep。
- 它不是 windeploy.exe 在 specialize 階段啟動的 `System32\oobe\setup.exe`：那一個在稽核開機前已結束（exit 0x0）。稽核開機的紀錄只有 `audit.exe /system`、`audit.exe /user` 與 `sysprep.exe /reboot`，沒有任何 `setup.exe` 啟動。

## 未知（待實機確認）

- 現場只記錄程序名稱，**沒有路徑、命令列、父程序與擁有者**。Prefetch 的 `SETUP.EXE-*.pf` 都建立於 09:51 之後，無法回推。
- 因此不依身分放寬判斷，只把等待改為有上限的約 5 分鐘。現場資料只能證明「超過 30 秒、少於約 7 分鐘」，5 分鐘是否足夠仍待實機確認。
- 修正後的拒絕紀錄會保存同工作階段安裝類程序的路徑、命令列、父程序與擁有者類別，供下次實機蒐集。
- 後續實機紀錄已確認該 `setup.exe` 是 Edge 安裝程式，見 `../nuc_scene_audit_edge_installer/readme.md`。

## 限制

- 結果只代表該臺電腦在該次系統狀態，不可直接套用至另一臺電腦。
