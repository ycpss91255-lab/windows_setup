#Requires -Version 5.1
# 現場重放（#495）：稽核模式 Administrator 桌面同工作階段有暫時的 setup.exe（至少存在 09:39–09:41，09:46 前消失），Init 只重新檢查 6 次（約 30 秒）就拒絕，使用者需等待後重跑。
# 擷取來源、未知與限制見 fixtures/nuc_scene_audit_setup_transient/readme.md。此情境當時身分未確認，因此本檔驗證：除 Edge 安裝程式外（見 init_audit_edge_installer_tests.ps1），其他 setup.exe 不依路徑放行，只延長有上限的等待並記錄程序身分。
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root 'modules/init/init_entry_library.ps1')
$script:failures=@()
function Assert([bool]$Condition,[string]$Name){[Console]::Out.WriteLine('@@ASSERT@@'+(@{Name=$Name;Passed=$Condition}|ConvertTo-Json -Compress));if(-not $Condition){$script:failures+=$Name}}
$scene=Get-Content -LiteralPath (Join-Path $root 'test/powershell/fixtures/nuc_scene_audit_setup_transient/scene.json') -Raw -Encoding UTF8|ConvertFrom-Json
$sid=[string]$scene.Sid;$state=[string]$scene.ImageState
$observed=@{};foreach($p in $scene.ObservedModeFacts.PSObject.Properties){$observed[$p.Name]=$p.Value}
$observed.SetupProcessNames=[string[]]@($scene.ObservedModeFacts.SetupProcessNames);$observed.OobeProcessNames=[string[]]@();$observed.SysprepProcessIds=[int[]]@()
$ready=$observed.Clone();$ready.SetupProcessInSession=$false;$ready.SetupProcessNames=[string[]]@()
$hostPath='C:\Windows\System32\oobe\setup.exe'
function Route($facts,[string]$State=$state){Get-InitRoute -Sid $sid -ImageState $State -IsAdministrator $true -DesktopOwned $true -ModeFacts $facts}
function Try-Call([scriptblock]$Block){try{& $Block}catch [Management.Automation.CommandNotFoundException]{return $null}}

# 1. 現場重放：判斷本身不放寬；同工作階段有 setup.exe 一律不可準備，且屬於可等待的暫時狀態。
Assert ((Route $observed) -ceq [string]$scene.UnfixedRoute -and ((Get-InitRouteRejectReasons -Sid $sid -ImageState $state -IsAdministrator $true -DesktopOwned $true -ModeFacts $observed) -join '；') -ceq [string]$scene.UnfixedReason) '現場事實仍判為拒絕並列出 setup.exe（不放寬判斷）'
$identified=$observed.Clone();$identified.SetupProcesses=@(@{Name='setup.exe';ProcessId=5150;ExecutablePath=$hostPath;CommandLine=$hostPath;ParentProcessId=812;ParentName='explorer.exe';OwnerIsSelf=$true;OwnerIsSystem=$false});$identified.WindowsDirectory='C:\Windows'
Assert ((Route $identified) -ceq 'RejectUnknownSetupState') '即使 setup.exe 位於 System32\oobe 且無參數，身分未確認前仍不放行'
Assert ([bool](Test-InitTransientSetupBlocker -Sid $sid -ImageState $state -IsAdministrator $true -DesktopOwned $true -ModeFacts $observed)) '現場情境屬於只有安裝程序擋住的暫時狀態'
Assert ((Route $ready) -ceq 'PrepareOobe') 'setup.exe 消失後同一狀態可準備新帳號'

# 2. 程序事實蒐集：記錄安裝類程序的路徑、命令列、父程序與擁有者；使用者目錄名稱遮蔽；不影響判斷。
$identity=[pscustomobject]@{Sid=$sid;UserSID=$sid;SessionId=1}
$nativeProfile=[Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile,[Environment+SpecialFolderOption]::DoNotVerify)
$script:procs=@()
function Get-CimInstance {param($ClassName,$Filter,$ErrorAction)
 if($ClassName -eq 'Win32_OperatingSystem'){return [pscustomobject]@{BuildNumber='26300';ProductType=1}}
 if($ClassName -ne 'Win32_Process'){throw 'unapproved native query'}
 if($Filter -match '^ProcessId='){return @([pscustomobject]@{Name='explorer.exe';ProcessId=812})}
 if(-not $Filter.Contains('setup.exe')){throw 'unapproved native query'}
 return $script:procs}
function Invoke-CimMethod {param($InputObject,$MethodName,$ErrorAction);if($MethodName -ne 'GetOwnerSid'){throw 'unapproved method'};[pscustomobject]@{ReturnValue=[uint32]0;Sid=$sid}}
function Get-ItemProperty {param($LiteralPath,$ErrorAction);switch -Exact ($LiteralPath){'HKLM:\SYSTEM\Setup'{[pscustomobject]@{SystemSetupInProgress=0;OOBEInProgress=1}} ('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\'+$sid){[pscustomobject]@{ProfileImagePath=$nativeProfile}} default{throw 'unapproved registry path'}}}
function Invoke-InitOobeCompleteNative {return @{Succeeded=$true;Complete=$false}}
function Get-LocalUser {param($SID,$ErrorAction);[pscustomobject]@{SID=$sid;Enabled=$true}}
function Test-Path {param($LiteralPath,$ErrorAction);if($LiteralPath -cne 'HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT'){throw 'unapproved path probe'};return $false}
$script:procs=@([pscustomobject]@{Name='setup.exe';ProcessId=5150;SessionId=1;ExecutablePath=$hostPath;CommandLine=$hostPath;ParentProcessId=812})
$facts=Try-Call {Get-SetupInitPreparationFacts $identity}
$p=@($facts.SetupProcesses)
Assert ($facts.ReadSucceeded -and $p.Count -eq 1 -and $p[0].Name -ceq 'setup.exe' -and $p[0].ProcessId -eq 5150 -and $p[0].ExecutablePath -ceq $hostPath -and $p[0].CommandLine -ceq $hostPath -and $p[0].ParentProcessId -eq 812 -and $p[0].ParentName -ceq 'explorer.exe' -and $p[0].OwnerIsSelf -eq $true -and $p[0].OwnerIsSystem -eq $false) '蒐集同工作階段安裝類程序的路徑、命令列、父程序與擁有者類別'
Assert ($facts.SetupProcessInSession -and (Get-InitRoute -Sid $sid -ImageState $state -IsAdministrator $true -DesktopOwned $true -ModeFacts $facts) -ceq 'RejectUnknownSetupState') '蒐集身分不改變判斷'
$userDl=Join-Path $nativeProfile 'Downloads\setup.exe'
$script:procs=@([pscustomobject]@{Name='setup.exe';ProcessId=5151;SessionId=1;ExecutablePath=$userDl;CommandLine=('"'+$userDl+'" /auto clean');ParentProcessId=812})
$facts=Try-Call {Get-SetupInitPreparationFacts $identity}
$p=@($facts.SetupProcesses)
Assert ($facts.ReadSucceeded -and $p.Count -eq 1 -and [string]$p[0].ExecutablePath -notmatch [regex]::Escape($nativeProfile) -and [string]$p[0].CommandLine -notmatch [regex]::Escape($nativeProfile) -and [string]$p[0].CommandLine -match '<user>\\Downloads\\setup\.exe" /auto clean') '使用者目錄下的 setup.exe 記錄時遮蔽個人目錄名稱'
function Get-CimInstance {param($ClassName,$Filter,$ErrorAction)
 if($ClassName -eq 'Win32_OperatingSystem'){return [pscustomobject]@{BuildNumber='26300';ProductType=1}}
 if($Filter -match '^ProcessId='){throw 'parent lookup failure'}
 return $script:procs}
function Invoke-CimMethod {throw 'owner lookup failure'}
$script:procs=@([pscustomobject]@{Name='setup.exe';ProcessId=5150;SessionId=1;ExecutablePath=$null;CommandLine=$null;ParentProcessId=812})
$facts=Try-Call {Get-SetupInitPreparationFacts $identity}
$p=@($facts.SetupProcesses)
Assert ($facts.ReadSucceeded -and $facts.SetupProcessInSession -and $p.Count -eq 1 -and $null -eq $p[0].ExecutablePath -and $null -eq $p[0].ParentName -and $null -eq $p[0].OwnerIsSelf) '父程序或擁有者查詢失敗時仍讀取成功並保留未知'

# 3. 拒絕紀錄保存程序身分，供下次實機確認路徑與命令列。
$temp=Join-Path ([IO.Path]::GetTempPath()) ('init_audit_setup_'+[guid]::NewGuid().ToString('N'))
try{
 [void][IO.Directory]::CreateDirectory($temp)
 $context=[pscustomobject]@{Sid=$sid;UserSID=$sid;IsAdministrator=$true;ImageState=$state;DesktopOwned=$true;ModeFacts=$identified}
 $path=Write-SetupInitRejectRecord -Root $temp -Context $context -Route 'RejectUnknownSetupState' -Reasons @([string]$scene.UnfixedReason) -Rechecks 30 -SysprepDialogClosed $false
 $raw=[IO.File]::ReadAllText($path);$json=$raw|ConvertFrom-Json;$rp=@($json.ModeFacts.SetupProcesses)
 Assert ($rp.Count -eq 1 -and $rp[0].ExecutablePath -ceq $hostPath -and $rp[0].CommandLine -ceq $hostPath -and $rp[0].ParentName -ceq 'explorer.exe' -and $rp[0].OwnerIsSelf -eq $true -and $raw -notmatch 'S-1-5-') '拒絕紀錄保存安裝類程序的路徑、命令列、父程序與擁有者類別，不含 SID'
}finally{if($temp.StartsWith([IO.Path]::GetTempPath(),[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue}}

# 4. Invoke-SetupInit：只有安裝／OOBE 程序擋住時，以有上限的較長等待取代約 30 秒，持續顯示進度與剩餘時間。
$script:prompts=@();$script:writes=0;$script:contexts=@();$script:reads=0;$script:closeCalls=@();$script:sleeps=@();$script:records=@();$script:lines=@()
function New-Context($facts){[pscustomobject]@{Sid=$sid;UserSID=$sid;IsAdministrator=$true;Is64Bit=$true;Architecture='AMD64';ImageState=$state;DesktopOwned=$true;ModeFacts=$facts}}
function Assert-InitProvisioningAsset {param($AssetRoot);return @{PackageSHA256='fixture'}}
function Invoke-InitProvisioningEntry {return $false}
function Get-SetupInitContext {$i=[Math]::Min($script:reads,$script:contexts.Count-1);$script:reads++;return $script:contexts[$i]}
function Close-SetupInitSysprepDialog {param([int[]]$ProcessIds);$script:closeCalls+=,@($ProcessIds);return $true}
function Write-SetupInitRejectRecord {param([string]$Root,$Context,[string]$Route,[string[]]$Reasons,[int]$Rechecks,[bool]$SysprepDialogClosed);$script:records+=,@{Rechecks=$Rechecks};return 'C:\ProgramData\windows_setup_init_diagnostics\init_reject_fixture.json'}
function Start-Sleep {param([int]$Seconds,[int]$Milliseconds);$script:sleeps+=$Seconds}
function Write-Host {param([Parameter(Position=0)]$Object,$ForegroundColor,[switch]$NoNewline);$script:lines+=[string]$Object}
function Get-Process {param($Name,$ErrorAction);return @()}
function Get-ItemProperty {return [pscustomobject]@{SkuPolicyRequired=0;UnattendFile=$null}}
function Test-Path {param($LiteralPath,$Path,$PathType);return [bool]($LiteralPath -like '*Sysprep.exe')}
function Test-SetupInitInteractiveHost {return $true}
function Read-Host {param($Prompt,[switch]$AsSecureString);$script:prompts+=@($Prompt);return 'NO'}
function New-Item {$script:writes++;throw 'SAFE_MUTATION_SENTINEL'}
function Start-Process {$script:writes++;throw 'SAFE_NATIVE_SENTINEL'}
function Stop-Process {$script:writes++;throw 'SAFE_KILL_SENTINEL'}
function Get-LocalUser {throw 'credentials must not be collected before consent'}
function Invoke-Case([object[]]$Contexts){
 $script:prompts=@();$script:writes=0;$script:contexts=$Contexts;$script:reads=0;$script:closeCalls=@();$script:sleeps=@();$script:records=@();$script:lines=@()
 try{Invoke-SetupInit -EntryPath (Join-Path $root 'modules/init/initialize_nuc.ps1') -ModuleRoot (Join-Path $root 'modules/init');return ''}catch{return $_.Exception.Message}
}
function Reached{$script:prompts.Count -eq 1 -and $script:prompts[0] -match 'YES' -and $script:writes -eq 0}
function Total{[int](($script:sleeps|Measure-Object -Sum).Sum)}
$busy=New-Context $observed
$m=Invoke-Case (@(1..9|ForEach-Object {$busy})+@((New-Context $ready)))
Assert ((Reached) -and $script:reads -eq 10 -and (Total) -gt [int]$scene.UnfixedRechecks*5 -and $script:records.Count -eq 0 -and $script:closeCalls.Count -eq 0) '現場重放：setup.exe 存在超過約 30 秒後消失，Init 持續等待並進入同意提示，不關閉任何程序'
$m=Invoke-Case @($busy)
$total=Total
Assert ($total -ge 240 -and $total -le 300 -and $script:prompts.Count -eq 0 -and $script:writes -eq 0) '等待有上限：最多約 5 分鐘'
Assert ($m -match 'setup\.exe' -and $m -match ('重新檢查 '+$script:sleeps.Count+' 次') -and $m -match ('約 '+$total+' 秒') -and $script:records.Count -eq 1 -and $script:records[0].Rechecks -eq $script:sleeps.Count) '等待上限仍不符時說明次數、時間並寫紀錄'
$progress=@($script:lines|Where-Object {$_ -match '已等待' -and $_ -match 'Ctrl\+C'})
$okProgress=$progress.Count -eq $script:sleeps.Count -and $progress.Count -gt 0
if($okProgress){
 $elapsed=0
 for($i=0;$i -lt $progress.Count;$i++){
  $remaining=$total-$elapsed
  if($progress[$i] -notmatch ('已等待 '+$elapsed+' 秒') -or $progress[$i] -notmatch ('剩餘約 '+$remaining+' 秒') -or $progress[$i] -notmatch 'setup\.exe'){$okProgress=$false}
  $elapsed+=$script:sleeps[$i]
 }
}
Assert $okProgress '每次重新檢查前顯示程序名稱、已等待與剩餘時間，並提示可按 Ctrl+C 中止'
$m=Invoke-Case @((New-Context (& {$f=$observed.Clone();$f.ProfileMatches=$false;$f})))
Assert ($script:sleeps.Count -eq 0 -and $script:records.Count -eq 1 -and $m -match '設定檔') '同時有非暫時條件不符時立即拒絕，不等待'
$m=Invoke-Case @((New-Context (& {$f=$observed.Clone();$f.SetupProcessNames=[string[]]@('setup.exe','sysprep.exe');$f.SysprepProcessIds=[int[]]@(4242);$f})))
Assert ($script:closeCalls.Count -eq 0 -and $script:prompts.Count -eq 0 -and $script:writes -eq 0) 'setup.exe 與 sysprep.exe 並存時不關閉任何程序'

if($script:failures.Count){throw ('FAIL '+$script:failures.Count+'：'+($script:failures -join ' | '))}
[Console]::Out.WriteLine('ALL PASS: Audit-mode setup.exe other than the Edge installer is not allowed by identity; transient Setup/OOBE blockers get a bounded 5-minute wait with progress; process identity is recorded')
