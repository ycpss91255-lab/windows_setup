#Requires -Version 5.1
. (Join-Path $PSScriptRoot 'driver_archive_library.ps1')
. (Join-Path $PSScriptRoot 'driver_plan_library.ps1')
function Get-SetupDriverPendingRebootIds {
 # 重開前最終核對：只採信本輪驅動階段之後、同一臺電腦寫出且回報需重開機的安裝結果；
 # 逐裝置只取驅動模組已以即時屬性讀回目標版本（Updated／Current／NewerInstalled）的執行個體。其餘一律回傳空清單。
 param([string]$ResultPath,[Parameter(Mandatory=$true)][datetime]$NotBefore)
 if(-not $ResultPath -or -not (Test-Path -LiteralPath $ResultPath -PathType Leaf)){return @()}
 try{$install=Get-Content -LiteralPath $ResultPath -Raw -Encoding UTF8|ConvertFrom-Json}catch{return @()}
 if(-not $install -or $install.RebootRequired -isnot [bool] -or -not $install.RebootRequired -or [string]$install.Computer -cne [Environment]::MachineName){return @()}
 $completed=[datetimeoffset]::MinValue
 if($install.CompletedAt -is [datetime]){$completed=[datetimeoffset]$install.CompletedAt}
 elseif(-not [datetimeoffset]::TryParse([string]$install.CompletedAt,[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$completed)){return @()}
 if($completed.UtcDateTime -lt $NotBefore.ToUniversalTime()){return @()}
 @($install.Targets|Where-Object {$_.InstanceId -and [string]$_.Status -cin @('Updated','Current','NewerInstalled')}|ForEach-Object {[string]$_.InstanceId}|Select-Object -Unique)
}
function Invoke-SetupDriverVerification {
 param([Parameter(Mandatory=$true)][string]$DriverRoot,[string]$VerificationRunId=([guid]::NewGuid().ToString()),[switch]$InstalledStateOnly,[string[]]$PendingRebootInstanceIds=@())
 $parsed=[guid]::Empty;if(-not [guid]::TryParse($VerificationRunId,[ref]$parsed)){throw '驅動驗證需要合法本輪識別。'}
 $raw=Get-Content -LiteralPath (Join-Path $DriverRoot 'manifest.json') -Raw -Encoding UTF8|ConvertFrom-Json
 if($raw.SchemaVersion -ne 2){throw '舊版驅動包沒有已核官方目標；請取得新版獨立包再驗證。'}
 $auditedAt=[string]$raw.AuditedAt;$auditDate=[datetime]::MinValue
 if(-not [datetime]::TryParseExact($auditedAt,'yyyy-MM-dd',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$auditDate)){throw '官方驅動清單缺少有效的 AuditedAt 查核日期。'}
 $entries=@(Get-SetupDriverManifestEntries -Manifest $raw)
 if($raw.SchemaVersion -eq 2 -and $raw.ProfileId){Add-SetupDriverNamingOnlyMarks -Entries $entries -ProfileId ([string]$raw.ProfileId)}
 # 驅動包不在時只讀回本機已安裝驅動；清單身分由呼叫端以原選擇的雜湊核對。
 if(-not $InstalledStateOnly){foreach($entry in $entries){if((Get-FileHash -LiteralPath (Join-Path $DriverRoot $entry.File) -Algorithm SHA256 -ErrorAction Stop).Hash -ne $entry.SHA256){throw ('驅動封存檔 SHA256 不符：'+$entry.File)}}}
 $allTargets=@($entries|ForEach-Object Drivers)
 Write-Host ('唯讀重新盤點 '+$allTargets.Count+' 個已核官方目標；查核日期 '+$auditedAt) -ForegroundColor Cyan
 $devices=@(Get-SetupDriverDeviceInventory -Targets $allTargets)
 # 重開前最終核對：本輪已安裝的裝置另以 DEVPKEY 即時屬性計畫一次；系統盤點仍是重開前狀態而即時屬性已是目標版本者，標為待重開生效。
 $pendingIds=@($PendingRebootInstanceIds|Where-Object {$_})
 $liveDevices=@()
 if($pendingIds.Count){$liveDevices=@($devices|ForEach-Object {$overlay=$null;if([string]$_.InstanceId -in $pendingIds){$overlay=Get-SetupDriverLiveOverlay -Device $_};if($overlay){$overlay}else{$_}})}
 $build=[int](Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).BuildNumber
 $results=@();$step=0
 foreach($entry in $entries){
  if(Test-SetupDriverScopeAbsent -Entry $entry -Devices $devices -Build $build){$results+=@($entry.Drivers|ForEach-Object {New-SetupDriverScopeSkippedResult -Target $_});continue}
  foreach($target in $entry.Drivers){
  $step++;Write-Host ('['+$step+'/'+$allTargets.Count+'] 核對 '+$entry.Id+' / '+$target.InfPath)
  $plans=@(Get-SetupDriverTargetPlan -Target $target -Devices $devices -Build $build -Architecture amd64 -OwnerTargets $allTargets)
  if($target.ParentTarget){
   $parent=@($entry.Drivers|Where-Object Id -CEQ $target.ParentTarget)[0]
   $parentPlans=@(Get-SetupDriverTargetPlan -Target $parent -Devices $devices -Build $build -Architecture amd64)
   if(@($parentPlans|Where-Object Status -notin @('Absent','NotApplicable')).Count){foreach($plan in $plans){if($plan.Status -eq 'Absent'){$plan.Status='Unverified';$plan.Reason='父裝置存在但必需子元件未枚舉'}}}
  }
  if($pendingIds.Count){
   $livePlans=$null
   foreach($plan in $plans){
    if($plan.Status -in @('Current','NewerInstalled','Absent','NotApplicable') -or -not $plan.InstanceId -or [string]$plan.InstanceId -notin $pendingIds){continue}
    if($null -eq $livePlans){$livePlans=@(Get-SetupDriverTargetPlan -Target $target -Devices $liveDevices -Build $build -Architecture amd64 -OwnerTargets $allTargets)}
    $live=@($livePlans|Where-Object {[string]$_.InstanceId -eq [string]$plan.InstanceId})
    if($live.Count -eq 1 -and $live[0].Status -in @('Current','NewerInstalled')){
     Add-Member -InputObject $plan -NotePropertyName InventoryStatus -NotePropertyValue ([string]$plan.Status) -Force
     Add-Member -InputObject $plan -NotePropertyName InventoryVersion -NotePropertyValue ([string]$plan.CurrentVersion) -Force
     $plan.Status='PendingReboot';$plan.CurrentVersion=[string]$live[0].CurrentVersion
     $plan.Reason='本輪已安裝並以即時屬性讀回目標版本；系統驅動盤點仍為重開機前狀態，待重開機生效後由重開後驗收確認'
    }
   }
  }
  foreach($plan in $plans){$note=if($plan.Status -eq 'PendingReboot'){'；系統盤點仍為 '+$plan.InventoryStatus+' '+$plan.InventoryVersion}else{''};Write-Host ($plan.Status+'；目前 '+$plan.CurrentVersion+'；目標 '+$plan.TargetVersion+$note)}
  $results+=$plans
  }
  foreach($extension in @($entry.Extensions|Where-Object {$_})){
   Write-Host ('核對延伸INF實際關聯：'+$extension.InfPath)
   try{
    $matches=@($devices|Where-Object {$ids=@($_.HardwareIds);@($extension.HardwareIds|Where-Object {$_ -in $ids}).Count -gt 0})
    $xml=if($matches.Count){Get-SetupDriverExtensionInventory}else{[xml]'<pnputil />'}
    $extensionResults=@(Get-SetupDriverExtensionReadback -Target $extension -Devices $devices -Inventory $xml -Build $build)
    foreach($extensionResult in $extensionResults){Write-Host ($extensionResult.Status+' / '+$extensionResult.Association+'；目前 '+$extensionResult.CurrentVersion+'；目標 '+$extensionResult.TargetVersion)}
    $results+=$extensionResults
   }catch{$results+=[pscustomobject]@{InfPath=$extension.InfPath;Status='Unverified';Association='Unknown';Reason=$_.Exception.Message}}
  }
 }
 $failures=@($results|Where-Object Status -notin @('Current','NewerInstalled','Absent','NotApplicable','PendingReboot'))
 $pendingReboot=@($results|Where-Object Status -eq 'PendingReboot').Count
 $matched=@($results|Where-Object InstanceId).Count
 [pscustomobject]@{Success=($failures.Count -eq 0 -and $matched -gt 0);VerificationRunId=$VerificationRunId;Computer=[Environment]::MachineName;UserSID=[Security.Principal.WindowsIdentity]::GetCurrent().User.Value;CheckedAt=(Get-Date).ToString('o');OfficialCheckedAt=$auditedAt;Targets=@($results);MatchedDeviceCount=$matched;FailureCount=$failures.Count;PendingRebootCount=$pendingReboot}
}
function Invoke-SetupLegacyDriverPackages {
 param([object[]]$Entries,[string]$DriverRoot,[string]$LogDirectory,[string]$Stamp)

$reboot=$false
$failed=@()
foreach($entry in $Entries){
 Write-Host ('=== 驅動套件：'+$entry.File+' ===') -ForegroundColor Cyan
 $dest=New-SetupDriverExtractionRoot
 try{
 Expand-DriverArchive -Archive (Join-Path $DriverRoot $entry.File) -Destination $dest
 $infFiles=@()
 if($entry.File -like 'Chipset*'){$infFiles=@(Get-ChildItem $dest -Recurse -Filter '*.inf'|Where-Object FullName -match 'Windows10-x64')}
 elseif($entry.File -like 'SerialIO*'){$infFiles=@(Get-ChildItem $dest -Recurse -Filter '*.inf')}
 elseif($entry.File -like 'UCM*'){$infFiles=@(Get-ChildItem $dest -Recurse -Filter 'TPS659xx.inf')}
 elseif($entry.File -like 'GFX-Radeon*'){
  $amd=@(Get-PnpDevice -Class Display -PresentOnly|Where-Object InstanceId -match 'VEN_1002&DEV_694[CE]')
  if(-not $amd){Write-Host '未偵測到相符的 Radeon Vega M，略過 AMD 顯示驅動。';continue}
  $infFiles=@(Get-ChildItem $dest -Recurse -File|Where-Object Name -in @('u0393589.inf','AtihdWT6.inf'))
 }
 if(-not $infFiles){throw ('找不到預期的 INF：'+$entry.File)}
 # 僅加入與本機硬體 ID 相符的 INF，避免佈建其他平台的晶片組套件。
 $ids=@(Get-PnpDevice -PresentOnly | Get-PnpDeviceProperty -KeyName @('DEVPKEY_Device_HardwareIds','DEVPKEY_Device_CompatibleIds') -ErrorAction SilentlyContinue | ForEach-Object Data | Where-Object { $_ -and $_ -match '^(PCI|ACPI|HDAUDIO)\\' })
 $infFiles=@($infFiles|Where-Object {
   $text=[IO.File]::ReadAllText($_.FullName)
   $match=$false
   foreach($id in $ids){if($text.IndexOf($id,[StringComparison]::OrdinalIgnoreCase) -ge 0){$match=$true;break}}
   $match
 })
 if(-not $infFiles){Write-Host ('未偵測到相符硬體，略過：'+$entry.File);continue}
 $infIndex=0
 foreach($inf in $infFiles){
  $infIndex++
  Write-Progress -Id 3 -Activity '安裝匹配的驅動' -Status ($infIndex.ToString()+'/'+$infFiles.Count+'：'+$inf.Name) -PercentComplete ([int](100*($infIndex-1)/$infFiles.Count))
  Write-Host ('安裝相符裝置驅動：'+$inf.Name)
  $native=Invoke-SetupDriverInfInstall -InfPath $inf.FullName -LogPath (Join-Path $LogDirectory ('pnputil-'+$Stamp+'.log'))
  $code=$native.ExitCode
  if($code -eq 3010){$reboot=$true}elseif($code -notin @(0,259)){$failed+=($inf.Name+': '+$code)}
 }
 }finally{try{$null=Remove-SetupDriverExtractionRoot -Path $dest}catch{Write-Warning ('驅動暫存未清理：'+$_.Exception.Message)}}
}
 [pscustomobject]@{Failures=@($failed);RebootRequired=$reboot;Results=@()}
}
function Invoke-SetupDriverInstallation {
 param([Parameter(Mandatory=$true)][string]$DriverRoot,[Parameter(Mandatory=$true)][string]$LogDirectory)
 $raw=Get-Content -LiteralPath (Join-Path $DriverRoot 'manifest.json') -Raw -Encoding UTF8|ConvertFrom-Json
 $entries=@(Get-SetupDriverManifestEntries -Manifest $raw)
 if($raw.SchemaVersion -eq 2 -and $raw.ProfileId){Add-SetupDriverNamingOnlyMarks -Entries $entries -ProfileId ([string]$raw.ProfileId)}
 foreach($entry in $entries){if((Get-FileHash -LiteralPath (Join-Path $DriverRoot $entry.File) -Algorithm SHA256 -ErrorAction Stop).Hash -ne $entry.SHA256){throw ('驅動封存檔 SHA256 不符：'+$entry.File)}}
 [void][IO.Directory]::CreateDirectory($LogDirectory)
 $stamp=Get-Date -Format yyyyMMdd-HHmmss
 $nativeLog=Join-Path $LogDirectory ('pnputil-'+$stamp+'.log')
 $before=@(Get-CimInstance Win32_PnPSignedDriver -ErrorAction Stop)
 $before|Select-Object DeviceName,DeviceID,DriverVersion,InfName|Export-Csv -LiteralPath (Join-Path $LogDirectory ('before-'+$stamp+'.csv')) -NoTypeInformation -Encoding UTF8
 $failures=@();$targets=@();$reboot=$false
 if($raw.SchemaVersion -eq 2){
  $build=[int](Get-CimInstance Win32_OperatingSystem -ErrorAction Stop).BuildNumber
  foreach($entry in $entries){
   Write-Host ('=== 官方驅動套件：'+$entry.Id+' / '+$entry.PackageVersion+' ===') -ForegroundColor Cyan
   try{$outcome=Invoke-SetupOfficialDriverPackage -Entry $entry -Archive (Join-Path $DriverRoot $entry.File) -Build $build -LogPath $nativeLog;$targets+=@($outcome.Results);$failures+=@($outcome.Failures);$reboot=$reboot -or $outcome.RebootRequired}
   catch{$failures+=($entry.Id+'：'+$_.Exception.Message);Write-Warning $failures[-1]}
  }
 }else{
  $outcome=Invoke-SetupLegacyDriverPackages -Entries $entries -DriverRoot $DriverRoot -LogDirectory $LogDirectory -Stamp $stamp
  $failures+=@($outcome.Failures);$reboot=$outcome.RebootRequired
 }
 $problems=@(Get-PnpDevice -PresentOnly -ErrorAction Stop|Where-Object Status -ne 'OK')
 $problems|Select-Object Status,Class,FriendlyName,InstanceId|Export-Csv -LiteralPath (Join-Path $LogDirectory ('problems-'+$stamp+'.csv')) -NoTypeInformation -Encoding UTF8
 @(Get-CimInstance Win32_PnPSignedDriver -ErrorAction Stop)|Select-Object DeviceName,DeviceID,DriverVersion,InfName|Export-Csv -LiteralPath (Join-Path $LogDirectory ('after-'+$stamp+'.csv')) -NoTypeInformation -Encoding UTF8
 $display=@(Get-CimInstance Win32_VideoController -ErrorAction Stop|Select-Object Name,DriverVersion,ConfigManagerErrorCode)
 $result=[pscustomobject]@{Success=($failures.Count -eq 0 -and $problems.Count -eq 0);SchemaVersion=2;ManifestSchemaVersion=$raw.SchemaVersion;Computer=[Environment]::MachineName;Targets=@($targets);Displays=$display;ProblemCount=$problems.Count;ProblemDevices=@($problems|Select-Object Status,Class,FriendlyName,InstanceId);RebootRequired=$reboot;Failures=@($failures);CompletedAt=(Get-Date).ToString('o')}
 $result|ConvertTo-Json -Depth 10|Set-Content -LiteralPath (Join-Path $LogDirectory 'driver_result.json') -Encoding UTF8
 Write-Host ('驅動檢查結果：'+$targets.Count+' 個目標；異常裝置 '+$problems.Count+'；需重開 '+$reboot)
 foreach($target in $targets){Write-Host ($target.InfPath+'：'+$target.Status+'；目前 '+$target.CurrentVersion+'；目標 '+$target.TargetVersion)}
 return $result
}
