# NUC 重裝後一鍵流程：GameAssist 預佈建移除回報找不到檔案（2026-11-30，#509）

供 `test/powershell/unit/debloat_gameassist_replay_tests.ps1` 重放。

重新安裝 Windows 後執行一鍵流程，「Win11Debloat 清理」階段的補充清理對 `Microsoft.Edge.GameAssist`
執行 `Remove-AppxProvisionedPackage` 時拋出「系統找不到指定的檔案。」；`Invoke-SetupDebloat` 因此拋出例外，
`apply_debloat.ps1` 後面的 `Invoke-CurrentUserPrivacy` 沒有執行，9 項隱私政策一項都沒寫入。
同一輪讀回時預佈建清單已沒有 GameAssist，但目前使用者仍安裝著它；重開後狀態相同。

## 來源（本機擷取檔，不在 Git 內）

| 內容 | 來源檔 | 來源 SHA256 |
| --- | --- | --- |
| `Setup` 區段（設定階段結果、錯誤原文含結尾 CRLF） | 設定階段的 `Debloat-Result.json` | 48727208D5FB1167AD0FE3B9779925200E804D19A3676ED1CC765774D0DCFEF6 |
| `AfterReboot.DebloatSelectedRemaining`、`AfterReboot.Provisioned` | 重開後 VerifyOnly 的 `Debloat-Result.json` | 5CD473E242A090199E4248694722FCF84B506B78C83843A8832D0E19B33F8BB6 |
| `AfterReboot.PrivacyFailedChecks`、`AfterReboot.PrivacyWriteErrors` | 重開後 VerifyOnly 的 `Privacy-Result.json`（9 項皆為登錄機碼不存在） | 146C9038F832CB18FFFACE220E532D26D37A1B6F993AD49187CABCED4B9652CDD |
| `AfterReboot.Installed` | 重開後現場查詢 `Get-AppxPackage -AllUsers -Name '*GameAssist*'` | 現場命令輸出，無檔案 |

已移除電腦名稱、使用者 SID、帳號、工具包路徑與時間戳；只保留重放需要的欄位。套件完整名稱是 Microsoft 公開的套件身分。

## 推定與合成

- 清理開始前 GameAssist 已安裝給使用者：設定階段結果 `BeforeAppCount` 108、`RemovedApps` 24 項、`AfterAppCount` 84，表示讀回清單全部在清理前就存在，GameAssist 在讀回清單中。
- 補充清理對已安裝的 GameAssist 移除時沒有回報錯誤（結果只有預佈建錯誤），讀回時卻仍安裝著；測試替身因此讓第一次已安裝移除成功，並在預佈建移除失敗時讓它重新出現。Win11Debloat 本身是否先移除過、或移除後何時重新出現，現場沒有那一刻的清單，屬推定。
- 預佈建紀錄的 `PackageName` 採用重開後已安裝的同一完整名稱；現場沒有保留移除前的預佈建名稱。
- 測試替身讓 `Remove-AppxProvisionedPackage` 拋出原文錯誤的同時，把預佈建紀錄移走、並讓 GameAssist 重新裝給使用者，以重現「讀回時預佈建已空、已安裝仍在」。這是依結果推定的時間順序，未確認根因是 Edge 背景更新或並行安裝。
- 替身的 `Remove-AppxPackage -AllUsers` 會成功移除已安裝的 GameAssist；實機是否同樣成功，需另以實機已修版本確認。
