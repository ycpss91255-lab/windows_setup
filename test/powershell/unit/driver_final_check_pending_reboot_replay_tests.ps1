#Requires -Version 5.1
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root 'core/hardware.ps1')
. (Join-Path $root 'modules/drivers/driver_installation_library.ps1')
function Assert([bool]$Value,[string]$Name){Write-Host ('@@ASSERT@@'+(@{Name=$Name;Passed=$Value}|ConvertTo-Json -Compress));if(-not $Value){throw $Name}}
# 重放 #496：首次完整設定時驅動模組已安裝並以即時屬性讀回目標版本（需重開機），
# 但重開前的最終核對改讀系統驅動盤點（Win32_PnPSignedDriver），仍是安裝前狀態而判 UpdateRequired／Unverified。
# 資料見 fixtures/nuc_final_check_pending_reboot_20261129/readme.md。
$fixtures=Join-Path $root 'test/powershell/fixtures/nuc_final_check_pending_reboot_20261129'
$scene=Get-Content -LiteralPath (Join-Path $fixtures 'final_check_scene.json') -Raw -Encoding UTF8|ConvertFrom-Json
$logRows=@(Get-Content -LiteralPath (Join-Path $fixtures 'final_check_log.txt') -Encoding UTF8|ForEach-Object {
 if($_ -match '^(\S+?)(?: / \S+)?；目前 (.*)；目標 (.*)$'){[pscustomobject]@{Status=$Matches[1];Current=$Matches[2];Target=$Matches[3]}}
})
Assert ($scene.Devices.Count -eq 36 -and $logRows.Count -eq 45) '現場資料含 36 個相關裝置與最終核對 45 列逐裝置紀錄'
$script:liveOverride=@{}
function Get-SceneDevice([string]$Id){@($scene.Devices|Where-Object {[string]$_.InstanceId -ceq $Id})[0]}
function Get-CimInstance {
 param($ClassName,$ErrorAction)
 if($ClassName -eq 'Win32_OperatingSystem'){return [pscustomobject]@{BuildNumber=[string]$scene.Build}}
 if($ClassName -ne 'Win32_PnPSignedDriver'){throw ('unexpected class '+$ClassName)}
 foreach($device in $scene.Devices){if($device.Cim){[pscustomobject]@{DeviceID=$device.InstanceId;InfName=$device.Cim.InfName;DriverProviderName=$device.Cim.DriverProviderName;DriverVersion=$device.Cim.DriverVersion;IsSigned=$device.Cim.IsSigned;Signer=''}}}
}
function Get-PnpDevice {param([switch]$PresentOnly,$ErrorAction) foreach($device in $scene.Devices){[pscustomobject]@{InstanceId=$device.InstanceId;FriendlyName='fixture';Class=$device.Class;Status='OK'}}}
function Get-PnpDeviceProperty {
 param($InstanceId,$KeyName,$ErrorAction)
 $device=Get-SceneDevice $InstanceId
 if(-not $device){throw ('快照沒有這個裝置：'+$InstanceId)}
 $live=$device.Live;if($script:liveOverride.ContainsKey([string]$InstanceId)){$live=$script:liveOverride[[string]$InstanceId]}
 switch($KeyName){
  'DEVPKEY_Device_HardwareIds'{return [pscustomobject]@{Data=@($device.HardwareIds)}}
  'DEVPKEY_Device_CompatibleIds'{return [pscustomobject]@{Data=@()}}
  'DEVPKEY_Device_DriverVersion'{return [pscustomobject]@{Data=$live.DriverVersion}}
  'DEVPKEY_Device_DriverProvider'{return [pscustomobject]@{Data=$live.DriverProvider}}
  'DEVPKEY_Device_DriverInfPath'{return [pscustomobject]@{Data=$live.DriverInfPath}}
  default{throw ('快照沒有這個屬性：'+$KeyName)}
 }
}
function Get-SetupDriverEnumDriversXmlText {
 $nodes=@($scene.Devices|ForEach-Object {'<Driver DriverName="'+$_.Live.DriverInfPath+'"><SignerName>Microsoft Windows Hardware Compatibility Publisher</SignerName></Driver>'}) -join ''
 '<?xml version="1.0" encoding="utf-8"?><PnpUtil>'+$nodes+'</PnpUtil>'
}
# 延伸 INF 的關聯讀回不是本案範圍；依現場紀錄回傳同一列 Current / Active。
function Get-SetupDriverExtensionInventory {[xml]'<pnputil />'}
function Get-SetupDriverExtensionReadback {param($Target,$Devices,$Inventory,$Build) @($Devices|Where-Object {$ids=@($_.HardwareIds);@($Target.HardwareIds|Where-Object {$_ -in $ids}).Count}|ForEach-Object {[pscustomobject]@{InfPath=$Target.InfPath;InstanceId=$_.InstanceId;Status='Current';Association='Active';CurrentVersion=[string]$Target.DriverVersion;TargetVersion=[string]$Target.DriverVersion}})}
function Get-ReportedRows($Result){@($Result.Targets|Where-Object {-not ($_.Status -eq 'NotApplicable' -and -not $_.InstanceId -and [string]$_.Reason -like '限定的父硬體*')})}
function Write-InstallResult([string]$Path,[scriptblock]$Mutate){
 $install=$scene.Install|ConvertTo-Json -Depth 6|ConvertFrom-Json
 $install|Add-Member -NotePropertyName Computer -NotePropertyValue ([Environment]::MachineName) -Force
 if($Mutate){& $Mutate $install}
 $install|ConvertTo-Json -Depth 6|Set-Content -LiteralPath $Path -Encoding UTF8
 return $Path
}
# 驅動包清單：v7 實際使用已發行 nuc8 清單，與 repo 清單只差宣告式標記一行（見 driver_naming_only_scene_replay_tests）。
$text=[IO.File]::ReadAllText((Join-Path $root 'drivers/nuc8i7hvk_hnk/manifest.json'))
$stripped=[regex]::Replace($text,'(?m)^[ \t]*"NamingOnly":\s*true,\r?\n','')
$tmp=Join-Path ([IO.Path]::GetTempPath()) ('final_check_pending_'+[guid]::NewGuid().ToString('N'))
[void][IO.Directory]::CreateDirectory($tmp)
try{
 $packageManifest=Join-Path $tmp 'manifest.json'
 [IO.File]::WriteAllBytes($packageManifest,[Text.UTF8Encoding]::new($false).GetBytes($stripped))
 Assert ((Get-FileHash -LiteralPath $packageManifest -Algorithm SHA256).Hash -eq '62F6BB64988EB60C3FCFCF5A7D9BA3A9670FF2CD50770422AF3DD6B6A02FCC20') '重放清單與 v7 Setup-Result 記錄的 ManifestSHA256 逐位元相同'
 $archives=@{}
 foreach($entry in @(Get-SetupDriverManifestEntries -Manifest (Get-Content -LiteralPath $packageManifest -Raw -Encoding UTF8|ConvertFrom-Json))){$archives[$entry.File]=$entry.SHA256}
 function Get-FileHash {param($LiteralPath,$Algorithm,$ErrorAction) $name=(([IO.Path]::GetFullPath($LiteralPath)).Substring([IO.Path]::GetFullPath($tmp).Length+1)) -replace '\\','/';[pscustomobject]@{Hash=$archives[$name]}}

 # 1. 未帶本輪安裝結果（重開後驗收與唯讀驗證的路徑）：逐列重現現場最終核對紀錄，維持嚴格判定。
 $strict=Invoke-SetupDriverVerification -DriverRoot $tmp 6>$null
 $rows=@(Get-ReportedRows $strict)
 $same=($rows.Count -eq $logRows.Count)
 for($i=0;$same -and $i -lt $rows.Count;$i++){if($rows[$i].Status -cne $logRows[$i].Status -or [string]$rows[$i].CurrentVersion -cne $logRows[$i].Current -or [string]$rows[$i].TargetVersion -cne $logRows[$i].Target){Write-Host ('第 '+($i+1)+' 列不同：'+$rows[$i].Status+' '+$rows[$i].CurrentVersion+' / 現場 '+$logRows[$i].Status+' '+$logRows[$i].Current);$same=$false}}
 Assert $same '重放的嚴格最終核對與 v7 現場紀錄 45 列狀態、目前版本、目標版本逐列相同'
 Assert (-not $strict.Success -and $strict.FailureCount -eq 39) '嚴格核對如實重現 39 列未通過（23 UpdateRequired、16 Unverified）'

 # 2. 帶本輪、同機、需重開的安裝結果：已安裝且即時讀回目標版本的列改為待重開生效，不判失敗。
 $installPath=Write-InstallResult (Join-Path $tmp 'driver_result.json') $null
 $notBefore=[datetimeoffset]::Parse('2026-11-29T10:17:00+08:00').UtcDateTime
 $pending=$null;$error496=''
 try{
  $ids=@(Get-SetupDriverPendingRebootIds -ResultPath $installPath -NotBefore $notBefore)
  $pending=Invoke-SetupDriverVerification -DriverRoot $tmp -PendingRebootInstanceIds $ids 6>$null
 }catch{$error496=$_.Exception.Message;Write-Host ('最終核對無法接收本輪安裝結果：'+$error496)}
 Assert ($pending -and $pending.Success -and $pending.FailureCount -eq 0) '本輪已安裝並讀回目標版本、只待重開生效的目標，重開前最終核對不判失敗'
 $pendingRows=@($pending.Targets|Where-Object Status -eq 'PendingReboot')
 Assert ($pendingRows.Count -eq 39 -and $pending.PendingRebootCount -eq 39) '原本 39 列未通過全部改標為待重開生效（PendingReboot）並計數'
 $kaby=@($pendingRows|Where-Object {$_.InfPath -like '*KabylakeSystem.inf'})
 Assert ($kaby.Count -eq 1 -and $kaby[0].CurrentVersion -eq '10.1.10.5' -and $kaby[0].InventoryVersion -eq '10.0.26100.1150') '待重開列同時保留即時讀回版本與系統盤點仍為重開前的版本'
 Assert (@($pending.Targets|Where-Object {$_.Status -eq 'NewerInstalled'}).Count -eq 2 -and @($pending.Targets|Where-Object {$_.Status -eq 'Absent'}).Count -eq 3) '原本通過或不存在的列不受影響'

 # 3. 反例：安裝結果不可信時一律不放寬，維持嚴格判定。
 $cases=[ordered]@{
  '安裝結果不存在'=(Join-Path $tmp 'missing.json')
  '安裝結果未回報需重開'=(Write-InstallResult (Join-Path $tmp 'no_reboot.json') {param($r) $r.RebootRequired=$false})
  '安裝結果來自另一臺電腦'=(Write-InstallResult (Join-Path $tmp 'other_pc.json') {param($r) $r.Computer='another-computer'})
  '安裝結果早於本輪驅動階段'=(Write-InstallResult (Join-Path $tmp 'stale.json') {param($r) $r.CompletedAt='2026-11-28T10:21:13.3181294+08:00'})
 }
 foreach($name in $cases.Keys){
  $ids=@(Get-SetupDriverPendingRebootIds -ResultPath $cases[$name] -NotBefore $notBefore)
  $r=Invoke-SetupDriverVerification -DriverRoot $tmp -PendingRebootInstanceIds $ids 6>$null
  Assert ($ids.Count -eq 0 -and -not $r.Success -and $r.FailureCount -eq 39 -and @($r.Targets|Where-Object Status -eq 'PendingReboot').Count -eq 0) ('不可信安裝結果不放寬：'+$name)
 }

 # 4. 反例：該裝置本輪安裝失敗或未核實，仍如實列為未通過。
 $heci='PCI\VEN_8086&DEV_A13A&SUBSYS_20738086&REV_31\3&00000000&0&B0'
 foreach($status in @('InstallFailed','Unverified')){
  $path=Write-InstallResult (Join-Path $tmp ($status+'.json')) {param($r) foreach($t in $r.Targets){if($t.InstanceId -ceq $heci){$t.Status=$status}}}
  $r=Invoke-SetupDriverVerification -DriverRoot $tmp -PendingRebootInstanceIds @(Get-SetupDriverPendingRebootIds -ResultPath $path -NotBefore $notBefore) 6>$null
  $row=@($r.Targets|Where-Object {$_.InstanceId -ceq $heci})
  Assert (-not $r.Success -and $r.FailureCount -eq 1 -and $row.Count -eq 1 -and $row[0].Status -eq 'UpdateRequired') ('本輪安裝結果為 '+$status+' 的裝置仍如實判 UpdateRequired')
 }

 # 5. 反例：安裝結果說已更新，但即時屬性讀回仍是舊版或讀不到，仍判未通過。
 $lan='PCI\VEN_8086&DEV_15B7&SUBSYS_00008086&REV_31\3&00000000&0&FE'
 $script:liveOverride[$lan]=[pscustomobject]@{DriverVersion='12.19.1.32';DriverProvider='Intel';DriverInfPath='net1ic64.inf'}
 $r=Invoke-SetupDriverVerification -DriverRoot $tmp -PendingRebootInstanceIds @(Get-SetupDriverPendingRebootIds -ResultPath $installPath -NotBefore $notBefore) 6>$null
 $row=@($r.Targets|Where-Object {$_.InstanceId -ceq $lan})
 Assert (-not $r.Success -and $r.FailureCount -eq 1 -and $row[0].Status -eq 'UpdateRequired') '即時讀回版本低於目標時不得標為待重開'
 $script:liveOverride[$lan]=[pscustomobject]@{DriverVersion='';DriverProvider='';DriverInfPath=''}
 $r=Invoke-SetupDriverVerification -DriverRoot $tmp -PendingRebootInstanceIds @(Get-SetupDriverPendingRebootIds -ResultPath $installPath -NotBefore $notBefore) 6>$null
 $row=@($r.Targets|Where-Object {$_.InstanceId -ceq $lan})
 Assert (-not $r.Success -and $r.FailureCount -eq 1 -and $row[0].Status -eq 'UpdateRequired') '即時屬性讀不到時不得標為待重開'
 $script:liveOverride.Clear()
}finally{Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue}
Write-Output 'driver final check pending reboot replay test passed'
