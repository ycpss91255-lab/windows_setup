#Requires -Version 5.1
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
function Assert([bool]$Value,[string]$Name){Write-Host ('@@ASSERT@@'+(@{Name=$Name;Passed=$Value}|ConvertTo-Json -Compress));if(-not $Value){throw $Name}}
$library=Join-Path $root 'core/configuration_library.ps1'
Assert (Test-Path -LiteralPath $library) '主流程提供可直接安全執行的具名來源'
. $library
$fixture=Join-Path $env:TEMP ('configuration_'+[guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($fixture)
$source=[IO.File]::ReadAllText($library)
$names=@([regex]::Matches($source,"File='([^']+\.ps1)'" )|ForEach-Object {$_.Groups[1].Value})+@('apply_uac_settings.ps1','apply_autologon_settings.ps1','audit_nuc.ps1')
foreach($name in $names){[IO.File]::WriteAllText((Join-Path $fixture $name),@'
param($UserName,$AutoLogonPassword,$DriverPackagePath,$ConfirmedBoard,$ConfirmationComputer,[switch]$NonInteractive,[switch]$ApplyPolicy)
$name=[IO.Path]::GetFileName($PSCommandPath);$global:configurationFixture.Calls.Add($name)
if($name -eq 'install_drivers.ps1'){$global:configurationFixture.Driver=@{Path=$DriverPackagePath;Board=$ConfirmedBoard;Computer=$ConfirmationComputer;NonInteractive=[bool]$NonInteractive}}
if($name -eq 'apply_autologon_settings.ps1'){$global:configurationFixture.PasswordReceived=($AutoLogonPassword -ceq 'fixture-secret')}
if($name -eq $global:configurationFixture.Fail){throw 'fixture failure'}
if($name -eq 'apply_start_menu_settings.ps1'){[pscustomobject]@{Success=$true;Status='Confirmed';PinCount=0}}
'@,[Text.UTF8Encoding]::new($true))}
Copy-Item -LiteralPath (Join-Path $root 'modules/start_menu/start_pins_policy_library.ps1') -Destination $fixture
Copy-Item -LiteralPath (Join-Path $root 'modules/start_menu/start_pins_asset_library.ps1') -Destination $fixture
[IO.File]::WriteAllText((Join-Path $fixture 'verification_library.ps1'),@'
function Invoke-SetupDriverFreshVerification {
 param($DriverPackagePath,$VerificationRunId,$PendingRebootResultPath,$PendingRebootNotBefore)
 $global:configurationFixture.Calls.Add('driver_final_snapshot')
 $global:configurationFixture.Pending=@{Path=$PendingRebootResultPath;NotBefore=$PendingRebootNotBefore}
 [pscustomobject]@{Success=$true;VerificationRunId=$VerificationRunId;Targets=@([pscustomobject]@{InfPath='fixture.inf';InstanceId='PCI\FIXTURE';Status='PendingReboot';CurrentVersion='2.0';InventoryVersion='1.0';TargetVersion='2.0'},[pscustomobject]@{InfPath='other.inf';InstanceId='PCI\OTHER';Status='Current';CurrentVersion='1.0';TargetVersion='1.0'})}
}
'@,[Text.UTF8Encoding]::new($true))
function Test-SetupDriverPayload {param($Hardware,$DriverPackagePath)}
function Resolve-NucPath {param($Name) Join-Path $fixture $Name}
function Get-SetupModuleDecision {param($Module,$Hardware) $unknown=($Module -eq $global:configurationFixture.Unknown);[pscustomobject]@{Applicable=($Module -ne $global:configurationFixture.Skip -and -not $unknown);Status=$(if($unknown){'Unknown'}else{'Applicable'});Reason=$(if($unknown){'fixture language unknown'}else{'fixture skipped'})}}
function Get-ItemProperty {param($Path) [pscustomobject]@{DefaultUserName='fixture';AutoAdminLogon='1'}}
function Get-PnpDevice {param([switch]$PresentOnly) if($global:configurationFixture.Problem){[pscustomobject]@{Status='Error'}}}
function Start-Transcript {param($Path) $global:configurationFixture.Transcript=$Path}
function Stop-Transcript {$global:configurationFixture.Stopped=$true;$global:configurationFixture.PasswordCleared=([string]::IsNullOrEmpty($AutoLogonPassword))}
function Test-Path {param($LiteralPath,$Path,$PathType) $p=if($LiteralPath){$LiteralPath}else{$Path};if($p -like 'HKLM:*'){return $false};Microsoft.PowerShell.Management\Test-Path -LiteralPath $p}
try{
 foreach($mode in @('success','module_failure','device_failure','audit_failure','skip','unknown_layout')){
  $global:configurationFixture=@{Calls=[Collections.Generic.List[string]]::new();Fail=$(if($mode -eq 'module_failure'){'apply_power_settings.ps1'}elseif($mode -eq 'audit_failure'){'audit_nuc.ps1'}else{''});Skip=$(if($mode -eq 'skip'){'install_drivers.ps1'}else{''});Unknown=$(if($mode -eq 'unknown_layout'){'desktop_icon_layout.ps1'}else{''});Problem=($mode -eq 'device_failure');Stopped=$false}
  $completion={$global:configurationFixture.CompletionCalls++;$global:configurationFixture.CompletionBeforeStop=-not $global:configurationFixture.Stopped;if($mode -eq 'audit_failure'){throw 'fixture completion failure'}}
  $global:configurationFixture.CompletionCalls=0
  $caught='';try{Invoke-SetupConfiguration -Hardware ([pscustomobject]@{}) -UserName fixture -AutoLogonPassword fixture-secret -DriverPackagePath 'fixture drivers' -ConfirmedBoard NUC8i7HVB -ConfirmationComputer fixture -Completion $completion -NonInteractive}catch{$caught=$_.Exception.Message}
  Assert ($global:configurationFixture.CompletionCalls -eq 1 -and $global:configurationFixture.CompletionBeforeStop -and $global:configurationFixture.Stopped) ('結束前處理只執行一次且在轉錄結束前 '+$mode)
  Assert (-not $caught.Contains('fixture completion failure')) ('結束前處理失敗不覆蓋本輪原本結果 '+$mode)
  if($caught){Write-Host ('caught='+$caught)}
  $r=Get-Content -LiteralPath (Join-Path $fixture 'Setup-Result.json') -Raw|ConvertFrom-Json
  Assert ($r.Success -eq ($mode -in @('success','skip'))) ('真主流程結果 '+$mode)
  Assert (($mode -eq 'unknown_layout' -or $global:configurationFixture.Calls.Contains('desktop_icon_layout.ps1')) -and $global:configurationFixture.Calls.Contains('audit_nuc.ps1')) ('早期錯誤仍續跑後續與最終檢查 '+$mode)
  Assert ($global:configurationFixture.Stopped -and $global:configurationFixture.PasswordReceived -and $global:configurationFixture.PasswordCleared) ('密碼只傳自動登入且 finally 清空 '+$mode)
  Assert (-not ([IO.File]::ReadAllText((Join-Path $fixture 'Setup-Result.json')).Contains('fixture-secret'))) ('摘要不含密碼 '+$mode)
  if($mode -eq 'unknown_layout'){Assert (-not $global:configurationFixture.Calls.Contains('desktop_icon_layout.ps1') -and $r.FailedModules -contains 'desktop_icon_layout.ps1' -and ((@($r.StageErrors) -join ' ') -match 'Unknown|未知') -and (@($r.SkippedModules|Where-Object Status -eq 'Unknown').Count -eq 1)) '圖示語言 Unknown 不執行、列為失敗與錯誤而非略過'}
  if($mode -in @('module_failure','device_failure','audit_failure','unknown_layout')){Assert ($caught -like '部分步驟或裝置檢查未完成*') ('失敗保留真例外 '+$mode)}else{Assert (-not $caught) ('成功不誤拋 '+$mode)}
  if($mode -eq 'skip'){Assert ($r.SkippedModules.Count -eq 1 -and -not $global:configurationFixture.Calls.Contains('install_drivers.ps1')) '不適用模組不執行'}else{Assert ($global:configurationFixture.Driver.Path -eq 'fixture drivers' -and $global:configurationFixture.Driver.Board -eq 'NUC8i7HVB' -and $global:configurationFixture.Driver.NonInteractive) '驅動參數完整傳遞'}
  if($mode -eq 'success'){$calls=@($global:configurationFixture.Calls);Assert ($calls.IndexOf('install_windows_updates.ps1') -lt $calls.IndexOf('install_drivers.ps1') -and $calls.IndexOf('install_drivers.ps1') -lt $calls.IndexOf('apply_amd_privacy_settings.ps1') -and $calls.IndexOf('install_drivers.ps1') -lt $calls.IndexOf('apply_display_settings.ps1') -and $calls.IndexOf('install_drivers.ps1') -lt $calls.IndexOf('apply_theme_settings.ps1') -and $calls[4] -eq 'apply_ssh_settings.ps1') '真主流程 SSH第四階段且更新先於驅動與畫面設定'}
  if($mode -eq 'success'){$calls=@($global:configurationFixture.Calls);Assert ($calls.IndexOf('driver_final_snapshot') -gt $calls.IndexOf('apply_theme_settings.ps1')) '初次完整流程最後重新讀回已選驅動，不沿用安裝階段結果'}
  if($mode -eq 'success'){
   $pending=$global:configurationFixture.Pending
   Assert ([string]$pending.Path -like '*\driver_logs\driver_result.json' -and (Split-Path -Parent (Split-Path -Parent $pending.Path)) -eq $fixture -and $pending.NotBefore -is [datetime] -and $pending.NotBefore -le (Get-Date)) '重開前最終核對只帶本輪驅動階段開始後的驅動模組安裝結果'
   Assert ($r.Success -and @($r.DriverPendingReboot).Count -eq 1 -and $r.DriverPendingReboot[0].InfPath -eq 'fixture.inf' -and $r.DriverPendingReboot[0].InventoryVersion -eq '1.0') '待重開生效的驅動列不判失敗，並逐列寫入 Setup-Result.json'
  }
  $progress=Get-Content -LiteralPath (Join-Path $fixture 'Setup-Progress.json') -Raw|ConvertFrom-Json
  Assert ($progress.Step -eq 19 -and $progress.Total -eq 19) '19 階段進度保存'
 }
}finally{if($fixture.StartsWith([IO.Path]::GetFullPath($env:TEMP),[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $fixture -Recurse -Force}}
