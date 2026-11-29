#Requires -Version 5.1
# Replays the de-identified field scene of #509 (fixtures/nuc_debloat_gameassist_20261130).
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root 'modules/debloat/debloat_library.ps1')
function Assert([bool]$Value,[string]$Name){Write-Host ('@@ASSERT@@'+(@{Name=$Name;Passed=$Value}|ConvertTo-Json -Compress));if(-not $Value){throw $Name}}
$scene=Get-Content -LiteralPath (Join-Path $root 'test/powershell/fixtures/nuc_debloat_gameassist_20261130/scene.json') -Raw -Encoding UTF8|ConvertFrom-Json
$target='Microsoft.Edge.GameAssist'
$fieldName=$scene.AfterReboot.Installed[0].PackageFullName
$fieldMessage=[string]$scene.Setup.ProvisionedRemovalMessage
Assert ($fieldMessage.EndsWith("`r`n") -and $scene.Setup.AdditionalApps.Errors[0] -ceq ($target+' 預佈建套件移除失敗：'+$fieldMessage)) '重放資料保留現場錯誤原文與結尾換行'
function New-InstalledPackage([string]$FullName){$parts=$FullName.Split('_');[pscustomobject]@{Name=$parts[0];PackageFullName=$FullName;PackageFamilyName=($parts[0]+'_'+$parts[4]);IsBundle=$false;PackageUserInformation=@([pscustomobject]@{InstallState='Installed'})}}
function Reset-Scene([string]$Mode){
 # Field counts (108 before - 24 removed = 84 after) show GameAssist was already installed when cleanup started.
 $script:mode=$Mode;$script:installed=@(New-InstalledPackage $fieldName);$script:provisioned=@([pscustomobject]@{DisplayName=$target;PackageName=$fieldName})
 $script:removed=@();$script:provisionedCalls=0;$script:installedCalls=0;$script:waits=0;$script:waitSeconds=0;$script:provisionedQueryFail=$false
 # Field events: Remove-AppxPackage -AllUsers also deprovisions and reports success, yet the package stays Installed.
 $script:stickyInstalled=($Mode -in @('field','manual'))
 if($Mode -eq 'manual'){$script:provisioned=@()}
}
function Get-AppxPackage {param([switch]$AllUsers,$PackageTypeFilter) if(-not $AllUsers){throw 'all users required'};if('Bundle' -notin $PackageTypeFilter){return @($script:installed|Where-Object {-not $_.IsBundle})};$script:installed}
function Get-AppxProvisionedPackage {param([switch]$Online) if(-not $Online){throw 'online required'};if($script:provisionedQueryFail){throw 'fixture provisioned query failed'};$script:provisioned}
function Remove-AppxPackage {param($Package,[switch]$AllUsers)
 if(-not $AllUsers){throw 'all users required'};$script:installedCalls++;$script:removed+=('installed:'+$Package)
 if($script:mode -in @('field','manual','removable')){$script:provisioned=@($script:provisioned|Where-Object {$_.PackageName -cne $Package})}
 if(-not $script:stickyInstalled){$script:installed=@($script:installed|Where-Object {$_.PackageFullName -cne $Package})}
}
function Remove-AppxProvisionedPackage {param($PackageName,[switch]$Online)
 if(-not $Online){throw 'online required'};$script:provisionedCalls++;$script:removed+=('provisioned:'+$PackageName)
 # Field event 801: the AllUserStore key was already gone, so the second deletion reports file not found.
 if(-not @($script:provisioned|Where-Object {$_.PackageName -ceq $PackageName}).Count){throw (New-Object IO.FileNotFoundException $fieldMessage)}
 switch($script:mode){
  'stuck' {throw (New-Object IO.FileNotFoundException $fieldMessage)}
  'flaky' {if($script:provisionedCalls -eq 1){throw (New-Object IO.FileNotFoundException $fieldMessage)}}
  'rereadFail' {$script:provisionedQueryFail=$true;throw (New-Object IO.FileNotFoundException $fieldMessage)}
 }
 $script:provisioned=@($script:provisioned|Where-Object {$_.PackageName -cne $PackageName})
}
$sw=[Diagnostics.Stopwatch]::StartNew();Wait-SetupDebloatRetry -Seconds 0;Assert ($sw.Elapsed.TotalSeconds -lt 5) '實際重試等待包裝可呼叫'
function Wait-SetupDebloatRetry {param([int]$Seconds) $script:waits++;$script:waitSeconds=$Seconds}
function Invoke-SetupDebloatNative {param($Arguments) 0}
function Invoke-SetupDebloatOneDrive {param($ModuleRoot)}
function Get-SetupDebloatFeaturePlan {param($ModuleRoot) @()}
function Test-SetupDebloatFeatures {param($ModuleRoot) [pscustomobject]@{Success=$true;Features=@();Scope='fixture'}}
$ownedTemp=[IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\','/')
$fixture=[IO.Path]::GetFullPath((Join-Path $ownedTemp ('debloat_gameassist_'+[guid]::NewGuid().ToString('N'))))
if(-not $fixture.StartsWith($ownedTemp+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){throw 'fixture 超出 TEMP'}
[void][IO.Directory]::CreateDirectory($fixture)
try {
 $module=Join-Path $fixture 'module';[void][IO.Directory]::CreateDirectory($module)
 [IO.File]::WriteAllText((Join-Path $module 'debloat_apps.txt'),$target)
 [IO.File]::WriteAllText((Join-Path $module 'debloat_profile.json'),'{"Features":["Fixture"]}')
 $report=Join-Path $fixture 'report/result.json'
 # Field replay: removal reports success but GameAssist stays; the stage must fail with the real cause, not the stale not-found message.
 Reset-Scene 'field';$thrown=$null
 try{Invoke-SetupDebloat -ModuleRoot $module -ReportPath $report|Out-Null}catch{$thrown=$_.Exception.Message}
 $saved=Get-Content -LiteralPath $report -Raw -Encoding UTF8|ConvertFrom-Json
 $stillThere=@($saved.AdditionalApps.Errors|Where-Object {$_ -like ($target+' 移除指令已執行*讀回仍存在*'+$fieldName+'*')})
 Assert ($stillThere.Count -eq 1 -and @($saved.AdditionalApps.Errors).Count -eq 1) '現場重放：移除指令回報成功但等待後讀回仍存在，如實回報為失敗原因'
 Assert (@($saved.AdditionalApps.Notes|Where-Object {$_ -like ('*'+$fieldMessage.Trim()+'*重新讀取確認已不在預佈建清單*')}).Count -eq 1) '現場重放：預佈建找不到檔案經重新讀取確認後記為備註，不當成失敗原因'
 Assert ($null -ne $thrown -and -not $saved.Success -and -not $saved.AdditionalApps.Success -and $target -in $saved.SelectedRemaining) '現場重放：GameAssist 仍安裝時清理階段判失敗，不放寬'
 Assert ($script:waits -eq 3 -and $script:waitSeconds -ge 10 -and $script:installedCalls -eq 3 -and $script:provisionedCalls -eq 1) '現場重放：移除後等待再讀回，有上限重試（3 次讀回、2 次重新移除）'
 # Manual re-run scene: no provisioned record, removal reports success, package stays; the helper must not claim success.
 Reset-Scene 'manual'
 $m=Invoke-SetupDebloatMissingApps -AppIds @($target)
 Assert (-not $m.Success -and @($m.Errors|Where-Object {$_ -like '*讀回仍存在*'}).Count -eq 1 -and $script:waits -eq 3) '手動重跑重放：移除回報成功但仍存在時補充清理不得回報成功'
 # Removal that really takes effect passes after the settle wait.
 Reset-Scene 'removable'
 $m=Invoke-SetupDebloatMissingApps -AppIds @($target)
 Assert ($m.Success -and @($m.Errors).Count -eq 0 -and $script:waits -eq 1 -and $script:installedCalls -eq 1 -and @($script:installed).Count -eq 0 -and @($script:provisioned).Count -eq 0) '確實移除時等待後讀回不存在才判成功'
 # Bounded retry when the provisioned record is still there after each failure.
 Reset-Scene 'stuck'
 $m=Invoke-SetupDebloatMissingApps -AppIds @($target)
 Assert (-not $m.Success -and @($m.Errors|Where-Object {$_ -like ($target+' 預佈建套件移除失敗*'+$fieldMessage.Trim()+'*')}).Count -eq 1) '重新讀取仍在預佈建清單時如實回報失敗'
 Assert ($script:provisionedCalls -eq 3 -and $script:waits -eq 2) '預佈建移除有上限重試 3 次'
 Reset-Scene 'stuck';$failed=$false
 try{Invoke-SetupDebloat -ModuleRoot $module -ReportPath $report|Out-Null}catch{$failed=$true}
 $saved=Get-Content -LiteralPath $report -Raw -Encoding UTF8|ConvertFrom-Json
 Assert ($failed -and -not $saved.Success -and $target -in $saved.ProvisionedRemaining) '預佈建最終仍存在時清理階段失敗'
 Reset-Scene 'flaky'
 $m=Invoke-SetupDebloatMissingApps -AppIds @($target)
 Assert ($m.Success -and $script:provisionedCalls -eq 2 -and $script:waits -eq 2 -and @($m.Errors).Count -eq 0) '重試後成功移除不回報失敗'
 Reset-Scene 'rereadFail'
 $m=Invoke-SetupDebloatMissingApps -AppIds @($target)
 Assert (-not $m.Success -and @($m.Errors|Where-Object {$_ -like ('*'+$fieldMessage.Trim()+'*') -and $_ -like '*重新讀取*'}).Count -eq 1 -and $script:provisionedCalls -eq 1) '移除失敗後無法重新讀取時不得視為已移除'
 # Redeployed with a mismatched identity: never removed by guess.
 $bad=New-InstalledPackage $fieldName;$bad.PackageFamilyName=$target+'_other'
 Reset-Scene 'removable'
 function Wait-SetupDebloatRetry {param([int]$Seconds) $script:waits++;$script:installed=@($bad)}
 $m=Invoke-SetupDebloatMissingApps -AppIds @($target)
 Assert (-not $m.Success -and $script:installedCalls -eq 1 -and @($m.Errors|Where-Object {$_ -like '*身分不符*'}).Count -eq 1) '重新查詢到身分不符的已安裝套件不移除'
} finally {
 $resolved=[IO.Path]::GetFullPath((Resolve-Path -LiteralPath $fixture).ProviderPath)
 if(-not $resolved.Equals($fixture,[StringComparison]::OrdinalIgnoreCase) -or -not $resolved.StartsWith($ownedTemp+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){throw '拒絕清理非自有 TEMP fixture'}
 Remove-Item -LiteralPath $resolved -Recurse -Force
}
# Entry ordering: a Debloat failure must not skip the privacy policies, and both outcomes stay reported.
$stage=[IO.Path]::GetFullPath((Join-Path $ownedTemp ('debloat_stage_'+[guid]::NewGuid().ToString('N'))))
if(-not $stage.StartsWith($ownedTemp+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase)){throw 'fixture 超出 TEMP'}
try {
 $debloatDir=Join-Path $stage 'modules/debloat';$privacyDir=Join-Path $stage 'modules/privacy'
 [void][IO.Directory]::CreateDirectory($debloatDir);[void][IO.Directory]::CreateDirectory($privacyDir)
 $text=[IO.File]::ReadAllText((Join-Path $root 'modules/debloat/apply_debloat.ps1'))
 $text=$text -replace '(?m)^#Requires -RunAsAdministrator\r?\n',''
 $entry=Join-Path $debloatDir 'apply_debloat.ps1'
 [IO.File]::WriteAllText($entry,$text,(New-Object Text.UTF8Encoding $true))
 [IO.File]::WriteAllText((Join-Path $debloatDir 'debloat_library.ps1'),'function Invoke-SetupDebloat {param($ModuleRoot,[switch]$VerifyOnly,$VerificationRunId) $global:DebloatStageFixture.Debloat++;if($global:DebloatStageFixture.DebloatFails){throw ''清理或所選功能登錄讀回未成功，請查看 Debloat-Result.json。''}}',(New-Object Text.UTF8Encoding $true))
 [IO.File]::WriteAllText((Join-Path $privacyDir 'privacy_library.ps1'),'function Invoke-CurrentUserPrivacy {$global:DebloatStageFixture.Privacy++;if($global:DebloatStageFixture.PrivacyFails){throw ''隱私政策寫入或讀回未成功。''}}',(New-Object Text.UTF8Encoding $true))
 foreach($case in @(
  @{Name='清理失敗仍寫入隱私政策，最終回報失敗';DebloatFails=$true;PrivacyFails=$false;Verify=$false;Privacy=1;Throws=$true;Contains=@('Debloat-Result.json')},
  @{Name='隱私失敗在清理成功後仍回報失敗';DebloatFails=$false;PrivacyFails=$true;Verify=$false;Privacy=1;Throws=$true;Contains=@('隱私政策寫入或讀回未成功')},
  @{Name='兩者都失敗時各自如實回報';DebloatFails=$true;PrivacyFails=$true;Verify=$false;Privacy=1;Throws=$true;Contains=@('Debloat-Result.json','隱私政策寫入或讀回未成功')},
  @{Name='兩者成功時不拋出';DebloatFails=$false;PrivacyFails=$false;Verify=$false;Privacy=1;Throws=$false;Contains=@()},
  @{Name='VerifyOnly 不寫入隱私政策且清理失敗仍回報';DebloatFails=$true;PrivacyFails=$false;Verify=$true;Privacy=0;Throws=$true;Contains=@('Debloat-Result.json')}
 )){
  $global:DebloatStageFixture=@{Debloat=0;Privacy=0;DebloatFails=$case.DebloatFails;PrivacyFails=$case.PrivacyFails};$message=$null
  try{& $entry -VerifyOnly:$case.Verify *>$null}catch{$message=$_.Exception.Message}
  $ok=($global:DebloatStageFixture.Debloat -eq 1 -and $global:DebloatStageFixture.Privacy -eq $case.Privacy -and (($null -ne $message) -eq $case.Throws))
  foreach($part in $case.Contains){if(-not ([string]$message).Contains($part)){$ok=$false}}
  Assert $ok ('入口：'+$case.Name)
 }
} finally {
 Remove-Variable -Name DebloatStageFixture -Scope Global -ErrorAction SilentlyContinue
 if(Test-Path -LiteralPath $stage){
  $resolved=[IO.Path]::GetFullPath((Resolve-Path -LiteralPath $stage).ProviderPath)
  if(-not $resolved.Equals($stage,[StringComparison]::OrdinalIgnoreCase)){throw '拒絕清理非自有 TEMP fixture'}
  Remove-Item -LiteralPath $resolved -Recurse -Force
 }
}
Write-Host 'ALL PASS: debloat GameAssist replay tests; no host changes'
