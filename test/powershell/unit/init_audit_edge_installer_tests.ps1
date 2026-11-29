#Requires -Version 5.1
# 現場重放（#495）：稽核模式 Administrator 桌面同工作階段的 setup.exe 經實機紀錄確認為 Edge 安裝程式（%ProgramFiles(x86)%\Microsoft\Edge\Application\<版本>\Installer\setup.exe --msedge ...）。
# 等待 30 次（約 5 分鐘）仍存在，Init 以 RejectUnknownSetupState 拒絕。擷取來源與限制見 fixtures/nuc_scene_audit_edge_installer/readme.md。
# 只有路徑與 --msedge 同時符合時才不視為 Windows 安裝程序阻擋；其他 setup.exe、取不到路徑或命令列時一律照舊拒絕。
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root 'modules/init/init_entry_library.ps1')
$script:failures=@()
function Assert([bool]$Condition,[string]$Name){[Console]::Out.WriteLine('@@ASSERT@@'+(@{Name=$Name;Passed=$Condition}|ConvertTo-Json -Compress));if(-not $Condition){$script:failures+=$Name}}
$scene=Get-Content -LiteralPath (Join-Path $root 'test/powershell/fixtures/nuc_scene_audit_edge_installer/scene.json') -Raw -Encoding UTF8|ConvertFrom-Json
$sid=[string]$scene.Sid;$state=[string]$scene.ImageState
function To-Facts($source){$f=@{};foreach($p in $source.PSObject.Properties){$f[$p.Name]=$p.Value};$f.SetupProcessNames=[string[]]@($source.SetupProcessNames);$f.OobeProcessNames=[string[]]@($source.OobeProcessNames);$f.SysprepProcessIds=[int[]]@($source.SysprepProcessIds);return $f}
function Route($facts){Get-InitRoute -Sid $sid -ImageState $state -IsAdministrator $true -DesktopOwned $true -ModeFacts $facts}

# 0. 未修行為：現場紀錄的事實判為拒絕，唯一原因是 setup.exe。
$recorded=To-Facts $scene.RejectRecord.ModeFacts
Assert ((Route $recorded) -ceq [string]$scene.UnfixedRoute -and ((Get-InitRouteRejectReasons -Sid $sid -ImageState $state -IsAdministrator $true -DesktopOwned $true -ModeFacts $recorded) -join '；') -ceq [string]$scene.UnfixedReason) '現場紀錄：未修版本以 setup.exe 為唯一原因拒絕'

# 1. 以現場程序重放事實蒐集。
$identity=[pscustomobject]@{Sid=$sid;UserSID=$sid;SessionId=1}
$nativeProfile=[Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile,[Environment+SpecialFolderOption]::DoNotVerify)
$script:procs=@()
function Get-CimInstance {param($ClassName,$Filter,$ErrorAction)
 if($ClassName -eq 'Win32_OperatingSystem'){return [pscustomobject]@{BuildNumber='26300';ProductType=1}}
 if($ClassName -ne 'Win32_Process'){throw 'unapproved native query'}
 if($Filter -match '^ProcessId='){return @()}
 if(-not $Filter.Contains('setup.exe')){throw 'unapproved native query'}
 return $script:procs}
function Invoke-CimMethod {param($InputObject,$MethodName,$ErrorAction);if($MethodName -ne 'GetOwnerSid'){throw 'unapproved method'};[pscustomobject]@{ReturnValue=[uint32]0;Sid=$sid}}
function Get-ItemProperty {param($LiteralPath,$ErrorAction);switch -Exact ($LiteralPath){'HKLM:\SYSTEM\Setup'{[pscustomobject]@{SystemSetupInProgress=0;OOBEInProgress=1}} ('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\'+$sid){[pscustomobject]@{ProfileImagePath=$nativeProfile}} default{throw 'unapproved registry path'}}}
function Invoke-InitOobeCompleteNative {return @{Succeeded=$true;Complete=$false}}
function Get-LocalUser {param($SID,$ErrorAction);[pscustomobject]@{SID=$sid;Enabled=$true}}
function Test-Path {param($LiteralPath,$ErrorAction);if($LiteralPath -cne 'HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT'){throw 'unapproved path probe'};return $false}
$field=$scene.ObservedProcess
function New-Proc([string]$Path,[string]$Command,[string]$Name='setup.exe',[int]$ProcessId=[int]$field.ProcessId){[pscustomobject]@{Name=$Name;ProcessId=$ProcessId;SessionId=1;ExecutablePath=$(if($Path){$Path}else{$null});CommandLine=$(if($Command){$Command}else{$null});ParentProcessId=[int]$field.ParentProcessId}}
function Collect([object[]]$Procs){$script:procs=$Procs;try{Get-SetupInitPreparationFacts $identity}catch [Management.Automation.CommandNotFoundException]{$null}}
$envName='ProgramFiles(x86)';$savedRoot=[Environment]::GetEnvironmentVariable($envName)
try{
 [Environment]::SetEnvironmentVariable($envName,[string]$scene.ProgramFilesX86)
 $edgePath=[string]$field.ExecutablePath;$edgeCommand=[string]$field.CommandLine

 $facts=Collect @((New-Proc $edgePath $edgeCommand))
 $p=@($facts.SetupProcesses)
 Assert ($facts.ReadSucceeded -and $facts.SetupProcessInSession -eq $false -and @($facts.SetupProcessNames).Count -eq 0) '現場 Edge 安裝程式（路徑與 --msedge 皆符合）不視為 Windows 安裝程序阻擋'
 Assert ((Route $facts) -ceq 'PrepareOobe') '現場情境排除 Edge 安裝程式後可準備新帳號'
 Assert ($p.Count -eq 1 -and $p[0].ExecutablePath -ceq $edgePath -and $p[0].CommandLine -ceq $edgeCommand -and $p[0].EdgeInstaller -eq $true) '排除的 Edge 安裝程式仍保留身分紀錄並標示'

 $facts=Collect @((New-Proc $edgePath.ToUpperInvariant() ($edgeCommand.ToUpperInvariant() -replace '--MSEDGE','--msedge')))
 Assert ($facts.SetupProcessInSession -eq $false) '路徑比對不分大小寫'

 $stillBlocked=[ordered]@{
  '其他目錄的 setup.exe 即使帶 --msedge'=@((New-Proc 'C:\Windows\System32\oobe\setup.exe' 'C:\Windows\System32\oobe\setup.exe --msedge'))
  '64 位元 Program Files 下的同名路徑'=@((New-Proc 'C:\Program Files\Microsoft\Edge\Application\152.0.4191.66\Installer\setup.exe' $edgeCommand))
  '版本段不是數字點分'=@((New-Proc 'C:\Program Files (x86)\Microsoft\Edge\Application\latest\Installer\setup.exe' $edgeCommand))
  '版本段含上層目錄跳脫'=@((New-Proc 'C:\Program Files (x86)\Microsoft\Edge\Application\152.0\..\..\Installer\setup.exe' $edgeCommand))
  '路徑之後多一層目錄'=@((New-Proc 'C:\Program Files (x86)\Microsoft\Edge\Application\152.0.4191.66\Installer\x\setup.exe' $edgeCommand))
  '命令列沒有 --msedge'=@((New-Proc $edgePath ('"'+$edgePath+'" --system-level')))
  '命令列只有 --msedge-beta'=@((New-Proc $edgePath ('"'+$edgePath+'" --msedge-beta --system-level')))
  '取不到路徑'=@((New-Proc $null $edgeCommand))
  '取不到命令列'=@((New-Proc $edgePath $null))
  'Edge 安裝程式同時有另一支 setup.exe'=@((New-Proc $edgePath $edgeCommand),(New-Proc 'C:\Windows\System32\oobe\setup.exe' 'C:\Windows\System32\oobe\setup.exe' 'setup.exe' 7001))
 }
 foreach($case in $stillBlocked.GetEnumerator()){
  $facts=Collect $case.Value
  Assert ($facts.ReadSucceeded -and $facts.SetupProcessInSession -eq $true -and @($facts.SetupProcessNames) -contains 'setup.exe' -and (Route $facts) -ceq 'RejectUnknownSetupState') ('照舊拒絕：'+$case.Key)
 }
 # Edge 安裝程式與 Sysprep 對話框並存（稽核桌面預設會開啟對話框）：排除 Edge 後只剩 sysprep.exe，交由 #482 的「只有 Sysprep 對話框」流程處理。
 $facts=Collect @((New-Proc $edgePath $edgeCommand),(New-Proc 'C:\Windows\System32\Sysprep\sysprep.exe' 'C:\Windows\System32\Sysprep\sysprep.exe' 'sysprep.exe' 4242))
 $p=@($facts.SetupProcesses)
 Assert ($facts.SetupProcessInSession -eq $true -and (@($facts.SetupProcessNames) -join ',') -ceq 'sysprep.exe' -and (@($facts.SysprepProcessIds) -join ',') -ceq '4242' -and $p.Count -eq 2 -and @($p|Where-Object {$_.Name -ceq 'setup.exe' -and $_.EdgeInstaller -eq $true}).Count -eq 1 -and @($p|Where-Object {$_.Name -ceq 'sysprep.exe' -and $_.EdgeInstaller -eq $false}).Count -eq 1) 'Edge 安裝程式與 Sysprep 對話框並存時只列 sysprep.exe，兩者身分皆保留'
 Assert ((Route $facts) -ceq 'RejectUnknownSetupState' -and [bool](Test-InitSysprepDialogOnlyBlocker -Sid $sid -ImageState $state -IsAdministrator $true -DesktopOwned $true -ModeFacts $facts)) 'Edge 安裝程式與 Sysprep 對話框並存時屬於只有 Sysprep 對話框擋住的情境'
 $facts=Collect @((New-Proc 'C:\Windows\System32\oobe\setup.exe' 'C:\Windows\System32\oobe\setup.exe' 'setup.exe' 7001),(New-Proc 'C:\Windows\System32\Sysprep\sysprep.exe' 'C:\Windows\System32\Sysprep\sysprep.exe' 'sysprep.exe' 4242))
 Assert (-not [bool](Test-InitSysprepDialogOnlyBlocker -Sid $sid -ImageState $state -IsAdministrator $true -DesktopOwned $true -ModeFacts $facts)) '其他 setup.exe 與 Sysprep 對話框並存時照舊不關閉對話框'

 [Environment]::SetEnvironmentVariable($envName,$null)
 $facts=Collect @((New-Proc $edgePath $edgeCommand))
 Assert ($facts.SetupProcessInSession -eq $true -and (Route $facts) -ceq 'RejectUnknownSetupState') '照舊拒絕：取不到 %ProgramFiles(x86)%'
}finally{[Environment]::SetEnvironmentVariable($envName,$savedRoot)}

if($script:failures.Count){throw ('FAIL '+$script:failures.Count+'：'+($script:failures -join ' | '))}
[Console]::Out.WriteLine('ALL PASS: The Edge installer under %ProgramFiles(x86)% with --msedge no longer blocks Init; every other setup.exe, or one whose path or command line is unreadable, still rejects')
