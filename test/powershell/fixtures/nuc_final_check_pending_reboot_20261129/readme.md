# NUC 首次完整設定：重開前最終驅動核對讀到安裝前狀態（2026-11-29，#496）

供 `test/powershell/unit/driver_final_check_pending_reboot_replay_tests.ps1` 重放。

第一次完整執行 `windows.cmd` 時，驅動模組 29 個目標 `Updated`、需重開機；約 2 分鐘後的最終驅動核對改讀 `Win32_PnPSignedDriver`，
33 個目標中 39 列仍是安裝前狀態（23 列 `UpdateRequired`、16 列 `Unverified`），整輪判失敗。重開後實機讀回全部為目標版本。

## 來源（本機擷取檔，不在 Git 內）

| 內容 | 來源檔 | 來源 SHA256 |
| --- | --- | --- |
| `final_check_scene.json` 的 `Install`、`Devices[].Live`、裝置與目標對應 | `driver_logs/driver_result.json` | CEACC6CB04FD80350AFF7F5F349F5EF85583027181E7B818A038600E9E9F5D5B |
| `final_check_scene.json` 的 `Devices[].Cim` | `driver_logs/after-20261129-101708.csv`（驅動模組結束時的 `Win32_PnPSignedDriver`） | D4599531E51EEAF0BA1BA4B35194A986851133884E098ED2F6884C2CC72B9424 |
| `final_check_log.txt` | `reports/Setup-20261129-095358.log` 第 809～889 行，原文不改 | 5B7DC2E16D21F7B1FA7C7BF7DCFA0871880DEB1CA3D06F8035B711B4F621833F |

驅動包清單使用 repo 的 `drivers/nuc8i7hvk_hnk/manifest.json` 去除宣告式標記一行，測試核對其 SHA256 與該次 `Setup-Result.json` 記錄的 `ManifestSHA256`（62F6BB64…FCC20）逐位元相同。

## 推定與合成（測試以「重放輸出與 `final_check_log.txt` 45 列逐列相同」驗證推定不改變判定）

- 裝置硬體 ID：未擷取，取該裝置在 `driver_result.json` 中對應目標的硬體 ID 裡、與執行個體識別碼前綴相符者（去除 `&REV_` 後比對）；SWD 子元件取對應目標的 `SWC\` ID。
- CIM 供應商與 IsSigned：CSV 只有版本與 INF 名稱。Windows 內建 INF（machine、pci、display、hdaudio、sdbus）記為 `Microsoft`，其餘記為目標供應商；有版本的列 IsSigned 記為 true，版本與 INF 皆空白的列記為 null。CSV 沒有的 SWD／ROOT 裝置表示當時沒有 CIM 列。
- 即時屬性（DEVPKEY）：取驅動模組讀回為 `Updated`／`Current`／`NewerInstalled` 的目前版本與目標供應商；已發佈 INF 名稱 `oem1xx.inf` 與其簽署者（Microsoft Windows Hardware Compatibility Publisher）為合成值，實機驅動模組已以真實簽署者核實這些裝置。
- 延伸 INF `amdwddme.inf` 的關聯讀回不在本案範圍，測試依現場紀錄回傳 `Current / Active`。
- 作業系統組建取 26300（同次 Windows Update 紀錄為 26300.9974）。

## 去識別

- 執行個體識別碼中的機器專屬雜湊段（`\3&xxxxxxxx&`、`&5&xxxxxxx&` 這類 6～8 位十六進位段）改為 `00000000`，其餘保留。
- 不保留電腦名稱、使用者名稱、SID 與本機路徑；`Install.Computer` 由測試在執行時填入本機名稱。保留安裝結果的完成時間，供「早於本輪驅動階段」反例使用。

## 沒有擷取到

- 最終核對當下的即時屬性（DEVPKEY）快照；只有驅動模組結束前的讀回。重開後驗收已在實機讀回全部目標版本。
- v6 同一流程的 CIM 快照，因此無法比對 v6 首次執行時 CIM 為何已更新；兩次驅動階段到最終核對的間隔都約 2 分鐘，最終核對的讀取路徑在兩版之間沒有程式變更。
