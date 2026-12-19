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
| `ManualRerun`（手動依序執行隱私與清理後的結果、上游輸出、AppXDeploymentServer 事件 400／801、套件來源） | 手動重跑的 `Debloat-Result.json`、`Privacy-Result.json` 與 transcript | 95087A11811336A0AAD1F55662CC117193232B6E8BEF7E1AD84F1AE5F648FEDB、A3DE56F86961BDB6C980AF63B61E4C804ABD46175923465D0F6ED455B4CF5DAA、46C76F4861193FB365C86337D9C3FB57EFB9A780373C1AF7C75C592AFB69F73B |
| `AfterReboot.Installed` | 重開後現場查詢 `Get-AppxPackage -AllUsers -Name '*GameAssist*'` | 現場命令輸出，無檔案 |

已移除電腦名稱、使用者 SID、帳號、工具包路徑與時間戳；只保留重放需要的欄位。套件完整名稱是 Microsoft 公開的套件身分。

## 已確認（實機）

- 清理開始前 GameAssist 已安裝給使用者：設定階段 `BeforeAppCount` 108、`RemovedApps` 24 項、`AfterAppCount` 84，讀回清單全部在清理前就存在。
- Win11Debloat 上游明確跳過 GameAssist（`not supported and will be skipped`），由本工具的補充清理處理。
- `Remove-AppxPackage -AllUsers` 四次都回報成功（事件 400），同一操作也移除了預佈建紀錄；每次之後讀回仍是 Installed。
- 「系統找不到指定的檔案」來自之後的 `Remove-AppxProvisionedPackage`：事件 801 打不開已刪除的 `AppxAllUserStore` 機碼，錯誤 0x80070002。
- 套件由 Edge 158 自帶的 `EdgeGameAssist.msix` 部署（SignatureKind=Developer），使用者登入後與一鍵流程期間系統曾自動重新註冊。
- 單獨執行隱私模組時 9 項政策全部寫入，先前未寫入是因為清理拋出例外。

## 推定與合成

- 預佈建紀錄的 `PackageName` 採用已安裝的同一完整名稱；現場沒有保留移除前的預佈建名稱。
- 測試替身讓 `Remove-AppxPackage` 回報成功、移走預佈建紀錄但已安裝套件不變；之後的 `Remove-AppxProvisionedPackage` 因紀錄已不在而拋出原文錯誤。這是依事件順序合成的行為。
- 這次重裝停在 OOBE 約 8 小時，期間 Edge 已更新到 158；前幾次未出現可能與 Edge 版本或部署時間有關，屬推定、未證實。
