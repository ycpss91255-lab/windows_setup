#Requires -Version 5.1
# 現場重放（#495）：稽核模式 Administrator 桌面同工作階段有 setup.exe（非常駐，約 5 分鐘內消失；非 windeploy 啟動者），Init 重新檢查 6 次後仍拒絕。擷取來源、未知與限制見 fixtures/nuc_scene_audit_setup_resident/readme.md。
# setup.exe 的路徑與命令列尚未實機確認（Confirmed=false）；本測試只把「稽核模式預期的 Windows 安裝主程序」視為可接受，其餘 setup.exe 仍拒絕。
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root 'modules/init/init_entry_library.ps1')
$script:failures=@()
function Assert([bool]$Condition,[string]$Name){Write-Host ('@@ASSERT@@'+(@{Name=$Name;Passed=$Condition}|ConvertTo-Json -Compress));if(-not $Condition){$script:failures+=$Name}}
$scene=Get-Content -LiteralPath (Join-Path $root 'test/powershell/fixtures/nuc_scene_audit_setup_resident/scene.json') -Raw -Encoding UTF8|ConvertFrom-Json
$sid=[string]$scene.Sid;$state=[string]$scene.ImageState;$windows='C:\Windows'
$hostPath=Join-Path $windows ([string]$scene.AssumedSetupProcess.RelativeExecutablePath)
function New-Proc([string]$Name='setup.exe',[string]$Path=$hostPath,[string]$CommandLine=$hostPath){@{Name=$Name;ProcessId=5150;ExecutablePath=$Path;CommandLine=$CommandLine;ParentProcessId=812;ParentName='windeploy.exe';OwnerIsSelf=$false;OwnerIsSystem=$true}}
$observed=@{};foreach($p in $scene.ObservedModeFacts.PSObject.Properties){$observed[$p.Name]=$p.Value}
$observed.SetupProcessNames=[string[]]@($scene.ObservedModeFacts.SetupProcessNames);$observed.OobeProcessNames=[string[]]@();$observed.SysprepProcessIds=[int[]]@()
$observed.WindowsDirectory=$windows;$observed.SetupProcesses=@((New-Proc))
function Facts([scriptblock]$Change){$f=$observed.Clone();if($Change){& $Change $f};return $f}
function Route($facts,[string]$Sid=$sid,[string]$State=$state,[bool]$Admin=$true,[bool]$Desktop=$true){Get-InitRoute -Sid $Sid -ImageState $State -IsAdministrator $Admin -DesktopOwned $Desktop -ModeFacts $facts}
function Reasons($facts,[string]$Sid=$sid,[string]$State=$state){@(Get-InitRouteRejectReasons -Sid $Sid -ImageState $State -IsAdministrator $true -DesktopOwned $true -ModeFacts $facts)}
function Try-Call([scriptblock]$Block){try{& $Block}catch [Management.Automation.CommandNotFoundException]{return $null}}

# 1. 現場重放：未修版只看名稱即拒絕；稽核模式預期的 Windows 安裝主程序應可準備新帳號。
$legacy=Facts {param($f) $f.Remove('SetupProcesses');$f.Remove('WindowsDirectory')}
Assert ((Route $legacy -Admin ([bool]$scene.ObservedContext.IsAdministrator) -Desktop ([bool]$scene.ObservedContext.DesktopOwned)) -ceq [string]$scene.UnfixedRoute -and ((Reasons $legacy) -join '；') -ceq [string]$scene.UnfixedReason) '缺少程序身分的現場事實仍維持未修版拒絕與原因（不放寬到只有名稱的 setup.exe）'
Assert ((Route $observed -Admin ([bool]$scene.ObservedContext.IsAdministrator) -Desktop ([bool]$scene.ObservedContext.DesktopOwned)) -ceq 'PrepareOobe') '現場重放：稽核模式內建 Administrator 桌面常駐 Windows 安裝主程序（System32\oobe\setup.exe、無參數）時可準備新帳號'
Assert ((Reasons $observed).Count -eq 0) '現場重放：可準備時不回報拒絕原因'
Assert ((Route $observed -State 'IMAGE_STATE_GENERALIZE_RESEAL_TO_AUDIT') -ceq 'PrepareOobe') '另一稽核狀態 GENERALIZE_RESEAL_TO_AUDIT 同樣接受'
Assert ((Route (Facts {param($f) $f.SetupProcesses=@((New-Proc -CommandLine ('"'+$hostPath+'"  ')))})) -ceq 'PrepareOobe') '加引號與尾端空白的無參數命令列也接受'
Assert ((Route (Facts {param($f) $f.SetupProcesses=@((New-Proc -Name 'Setup.exe' -Path $hostPath.ToUpperInvariant() -CommandLine $hostPath.ToLowerInvariant()))})) -ceq 'PrepareOobe') '路徑與名稱大小寫不同仍接受'

# 2. 收窄：其他 setup.exe、其他映像狀態或帳號一律拒絕。
$reject=@(
 @{Name='使用者下載的 setup.exe';Change={param($f) $f.SetupProcesses=@((New-Proc -Path 'C:\Users\Public\Downloads\setup.exe' -CommandLine 'C:\Users\Public\Downloads\setup.exe'))}},
 @{Name='System32 下非 oobe 的 setup.exe';Change={param($f) $p=Join-Path $windows 'System32\setup.exe';$f.SetupProcesses=@((New-Proc -Path $p -CommandLine $p))}},
 @{Name='安裝媒體 setup.exe';Change={param($f) $f.SetupProcesses=@((New-Proc -Path 'D:\setup.exe' -CommandLine 'D:\setup.exe /auto clean'))}},
 @{Name='命令列帶參數';Change={param($f) $f.SetupProcesses=@((New-Proc -CommandLine ($hostPath+' /auto upgrade')))}},
 @{Name='命令列指向另一個程式';Change={param($f) $f.SetupProcesses=@((New-Proc -CommandLine 'C:\Temp\setup.exe'))}},
 @{Name='路徑未讀到';Change={param($f) $p=New-Proc;$p.ExecutablePath=$null;$f.SetupProcesses=@($p)}},
 @{Name='命令列未讀到';Change={param($f) $p=New-Proc;$p.CommandLine=$null;$f.SetupProcesses=@($p)}},
 @{Name='兩個 setup.exe';Change={param($f) $f.SetupProcesses=@((New-Proc),(New-Proc))}},
 @{Name='另有 setuphost.exe';Change={param($f) $f.SetupProcessNames=[string[]]@('setup.exe','setuphost.exe');$f.SetupProcesses=@((New-Proc),(New-Proc -Name 'setuphost.exe' -Path 'C:\$WINDOWS.~BT\Sources\SetupHost.exe' -CommandLine 'C:\$WINDOWS.~BT\Sources\SetupHost.exe'))}},
 @{Name='另有 setupprep.exe';Change={param($f) $f.SetupProcessNames=[string[]]@('setup.exe','setupprep.exe');$f.SetupProcesses=@((New-Proc),(New-Proc -Name 'setupprep.exe' -Path 'D:\sources\setupprep.exe' -CommandLine 'D:\sources\setupprep.exe'))}},
 @{Name='名稱不是 setup.exe';Change={param($f) $f.SetupProcesses=@((New-Proc -Name 'setuphost.exe'))}},
 @{Name='程序名稱與身分清單不一致';Change={param($f) $f.SetupProcessNames=[string[]]@('setupprep.exe')}},
 @{Name='缺少 Windows 目錄';Change={param($f) $f.Remove('WindowsDirectory')}},
 @{Name='程序身分清單為空';Change={param($f) $f.SetupProcesses=@()}},
 @{Name='同時有 OOBE 程序';Change={param($f) $f.OobeProcessInSession=$true;$f.OobeProcessNames=[string[]]@('msoobe.exe')}},
 @{Name='OOBE 已完成';Change={param($f) $f.OobeComplete=$true}},
 @{Name='非本機內建帳號';Change={param($f) $f.LocalBuiltin=$false}},
 @{Name='設定檔不符';Change={param($f) $f.ProfileMatches=$false}}
)
foreach($case in $reject){$f=Facts $case.Change;$r=Reasons $f;Assert ((Route $f) -ceq 'RejectUnknownSetupState' -and $r.Count -ge 1 -and ($r -join '') -notmatch '[A-Za-z]:\\') ('仍拒絕且原因不含路徑：'+$case.Name)}
foreach($s in @('IMAGE_STATE_UNDEPLOYABLE','IMAGE_STATE_SPECIALIZE_RESEAL_TO_OOBE','IMAGE_STATE_GENERALIZE_RESEAL_TO_OOBE','IMAGE_STATE_COMPLETE')){Assert ((Route $observed -State $s) -ceq 'RejectUnknownSetupState') ('非稽核映像狀態不接受常駐 setup.exe：'+$s)}
Assert ((Route $observed -Sid 'S-1-5-21-1-2-3-1001') -ceq 'RejectUnknownSetupState') '非內建 Administrator 不接受常駐 setup.exe'
Assert ((Route $observed -Admin $false) -ceq 'RejectUnknownSetupState') '未提權不接受常駐 setup.exe'
Assert ((Route $observed -Desktop $false) -ceq 'RejectUnknownSetupState') '非擁有桌面不接受常駐 setup.exe'

# 3. 稽核模式自動開啟的 Sysprep 對話框與常駐安裝主程序並存：可關閉對話框，其他 setup.exe 並存仍不關閉。
$withDialog={param($f) $f.SetupProcessNames=[string[]]@('setup.exe','sysprep.exe');$f.SysprepProcessIds=[int[]]@(4242);$f.SetupProcesses=@((New-Proc),(New-Proc -Name 'sysprep.exe' -Path (Join-Path $windows 'System32\Sysprep\sysprep.exe') -CommandLine (Join-Path $windows 'System32\Sysprep\sysprep.exe')))}
function Eligible($facts,[string]$State=$state){[bool](Test-InitSysprepDialogOnlyBlocker -Sid $sid -ImageState $State -IsAdministrator $true -DesktopOwned $true -ModeFacts $facts)}
Assert ((Route (Facts $withDialog)) -ceq 'RejectUnknownSetupState') 'Sysprep 對話框仍開著時不直接準備'
Assert (Eligible (Facts $withDialog)) '常駐安裝主程序與 Sysprep 對話框並存時可自動關閉對話框'
Assert (-not (Eligible (Facts {param($f) & $withDialog $f;$f.SetupProcesses=@((New-Proc -Path 'D:\setup.exe' -CommandLine 'D:\setup.exe'),$f.SetupProcesses[1])}))) '其他 setup.exe 與 Sysprep 對話框並存不自動關閉'
Assert (-not (Eligible (Facts $withDialog) -State 'IMAGE_STATE_SPECIALIZE_RESEAL_TO_OOBE')) '非稽核狀態不自動關閉'

# 4. 程序事實蒐集：記錄安裝類程序的路徑、命令列、父程序與擁有者供下次診斷；使用者目錄名稱遮蔽。
$identity=[pscustomobject]@{Sid=$sid;UserSID=$sid;SessionId=1}
$nativeProfile=[Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile,[Environment+SpecialFolderOption]::DoNotVerify)
$script:procs=@()
function Get-CimInstance {param($ClassName,$Filter,$ErrorAction)
 if($ClassName -eq 'Win32_OperatingSystem'){return [pscustomobject]@{BuildNumber='26300';ProductType=1}}
 if($ClassName -ne 'Win32_Process'){throw 'unapproved native query'}
 if($Filter -match '^ProcessId='){return @([pscustomobject]@{Name='windeploy.exe';ProcessId=812;ExecutablePath=(Join-Path $windows 'System32\oobe\windeploy.exe')})}
 if(-not $Filter.Contains('setup.exe')){throw 'unapproved native query'}
 return $script:procs}
function Invoke-CimMethod {param($InputObject,$MethodName,$ErrorAction);if($MethodName -ne 'GetOwnerSid'){throw 'unapproved method'};[pscustomobject]@{ReturnValue=[uint32]0;Sid='S-1-5-18'}}
function Get-ItemProperty {param($LiteralPath,$ErrorAction);switch -Exact ($LiteralPath){'HKLM:\SYSTEM\Setup'{[pscustomobject]@{SystemSetupInProgress=0;OOBEInProgress=0}} ('HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\ProfileList\'+$sid){[pscustomobject]@{ProfileImagePath=$nativeProfile}} default{throw 'unapproved registry path'}}}
function Invoke-InitOobeCompleteNative {return @{Succeeded=$true;Complete=$false}}
function Get-LocalUser {param($SID,$ErrorAction);[pscustomobject]@{SID=$sid;Enabled=$true}}
function Test-Path {param($LiteralPath,$ErrorAction);if($LiteralPath -cne 'HKLM:\SYSTEM\CurrentControlSet\Control\MiniNT'){throw 'unapproved path probe'};return $false}
$realWindows=[Environment]::GetFolderPath([Environment+SpecialFolder]::Windows)
$realHost=Join-Path $realWindows 'System32\oobe\setup.exe'
$script:procs=@([pscustomobject]@{Name='setup.exe';ProcessId=5150;SessionId=1;ExecutablePath=$realHost;CommandLine=$realHost;ParentProcessId=812})
$facts=Try-Call {Get-SetupInitPreparationFacts $identity}
$p=@($facts.SetupProcesses)
Assert ($facts.ReadSucceeded -and $facts.WindowsDirectory -ieq $realWindows -and $p.Count -eq 1 -and $p[0].ExecutablePath -ceq $realHost -and $p[0].CommandLine -ceq $realHost -and $p[0].ParentName -ceq 'windeploy.exe' -and $p[0].OwnerIsSystem -eq $true -and $p[0].OwnerIsSelf -eq $false) '蒐集同工作階段安裝類程序的路徑、命令列、父程序與擁有者'
Assert ((Get-InitRoute -Sid $sid -ImageState $state -IsAdministrator $true -DesktopOwned $true -ModeFacts $facts) -ceq 'PrepareOobe') '由原生蒐集到的稽核模式安裝主程序事實可準備新帳號'
$userDl=Join-Path $nativeProfile 'Downloads\setup.exe'
$script:procs=@([pscustomobject]@{Name='setup.exe';ProcessId=5151;SessionId=1;ExecutablePath=$userDl;CommandLine=('"'+$userDl+'" /auto clean');ParentProcessId=999})
$facts=Try-Call {Get-SetupInitPreparationFacts $identity}
$p=@($facts.SetupProcesses)
Assert ($facts.ReadSucceeded -and $p.Count -eq 1 -and [string]$p[0].ExecutablePath -notmatch [regex]::Escape($nativeProfile) -and [string]$p[0].CommandLine -notmatch [regex]::Escape($nativeProfile) -and [string]$p[0].CommandLine -match 'Downloads\\setup\.exe" /auto clean' -and (Get-InitRoute -Sid $sid -ImageState $state -IsAdministrator $true -DesktopOwned $true -ModeFacts $facts) -ceq 'RejectUnknownSetupState') '使用者目錄下的 setup.exe 記錄時遮蔽個人目錄且仍拒絕'
$script:procs=@([pscustomobject]@{Name='setup.exe';ProcessId=5150;SessionId=1;ExecutablePath=$null;CommandLine=$null;ParentProcessId=812})
$facts=Try-Call {Get-SetupInitPreparationFacts $identity}
Assert ($facts.ReadSucceeded -and (Get-InitRoute -Sid $sid -ImageState $state -IsAdministrator $true -DesktopOwned $true -ModeFacts $facts) -ceq 'RejectUnknownSetupState') '讀不到路徑與命令列時仍拒絕'

# 5. 拒絕紀錄保存程序身分，供實機未修／已修對照確認。
$temp=Join-Path ([IO.Path]::GetTempPath()) ('init_audit_setup_'+[guid]::NewGuid().ToString('N'))
try{
 [void][IO.Directory]::CreateDirectory($temp)
 $bad=Facts {param($f) $f.SetupProcesses=@((New-Proc -CommandLine ($hostPath+' /auto upgrade')))}
 $context=[pscustomobject]@{Sid=$sid;UserSID=$sid;IsAdministrator=$true;ImageState=$state;DesktopOwned=$true;ModeFacts=$bad}
 $path=Write-SetupInitRejectRecord -Root $temp -Context $context -Route 'RejectUnknownSetupState' -Reasons (Reasons $bad) -Rechecks 6 -SysprepDialogClosed $false
 $json=[IO.File]::ReadAllText($path)|ConvertFrom-Json;$rp=@($json.ModeFacts.SetupProcesses)
 Assert ($rp.Count -eq 1 -and $rp[0].ExecutablePath -ceq $hostPath -and $rp[0].CommandLine -ceq ($hostPath+' /auto upgrade') -and $rp[0].ParentName -ceq 'windeploy.exe' -and $rp[0].OwnerIsSystem -eq $true -and $json.ModeFacts.WindowsDirectory -ceq $windows) '拒絕紀錄保存安裝類程序的路徑、命令列、父程序與擁有者'
}finally{if($temp.StartsWith([IO.Path]::GetTempPath(),[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $temp -Recurse -Force -ErrorAction SilentlyContinue}}

# 6. Invoke-SetupInit：現場情境不再等待 30 秒後拒絕，直接進入同意提示；不關閉或結束 setup.exe。
$script:prompts=@();$script:writes=0;$script:contexts=@();$script:reads=0;$script:closeCalls=@();$script:sleeps=@();$script:records=@()
function New-Context($facts,[string]$State=$state){[pscustomobject]@{Sid=$sid;UserSID=$sid;IsAdministrator=$true;Is64Bit=$true;Architecture='AMD64';ImageState=$State;DesktopOwned=$true;ModeFacts=$facts}}
function Assert-InitProvisioningAsset {param($AssetRoot);return @{PackageSHA256='fixture'}}
function Invoke-InitProvisioningEntry {return $false}
function Get-SetupInitContext {$i=[Math]::Min($script:reads,$script:contexts.Count-1);$script:reads++;return $script:contexts[$i]}
function Close-SetupInitSysprepDialog {param([int[]]$ProcessIds);$script:closeCalls+=,@($ProcessIds);return $true}
function Write-SetupInitRejectRecord {param([string]$Root,$Context,[string]$Route,[string[]]$Reasons,[int]$Rechecks,[bool]$SysprepDialogClosed);$script:records+=,@{Rechecks=$Rechecks};return 'C:\ProgramData\windows_setup_init_diagnostics\init_reject_fixture.json'}
function Start-Sleep {param([int]$Seconds,[int]$Milliseconds);$script:sleeps+=$Seconds}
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
 $script:prompts=@();$script:writes=0;$script:contexts=$Contexts;$script:reads=0;$script:closeCalls=@();$script:sleeps=@();$script:records=@()
 try{Invoke-SetupInit -EntryPath (Join-Path $root 'modules/init/initialize_nuc.ps1') -ModuleRoot (Join-Path $root 'modules/init');return ''}catch{return $_.Exception.Message}
}
function Reached{$script:prompts.Count -eq 1 -and $script:prompts[0] -match 'YES' -and $script:writes -eq 0}
$m=Invoke-Case @((New-Context $observed))
Assert ((Reached) -and $script:sleeps.Count -eq 0 -and $script:records.Count -eq 0 -and $script:closeCalls.Count -eq 0) '現場重放：常駐安裝主程序不再等待 6 次後拒絕，直接進入同意提示且不關閉任何程序'
$m=Invoke-Case @((New-Context (Facts $withDialog)),(New-Context $observed))
Assert ((Reached) -and $script:closeCalls.Count -eq 1 -and @($script:closeCalls[0])[0] -eq 4242 -and $script:sleeps.Count -eq 0) '常駐安裝主程序與 Sysprep 對話框並存：只關閉對話框後繼續'
$m=Invoke-Case @((New-Context (Facts {param($f) $f.SetupProcesses=@((New-Proc -Path 'D:\setup.exe' -CommandLine 'D:\setup.exe'))})))
Assert ($m -match 'setup\.exe' -and $script:records.Count -eq 1 -and $script:prompts.Count -eq 0 -and $script:writes -eq 0 -and $script:closeCalls.Count -eq 0) '其他 setup.exe 仍拒絕並寫紀錄'

if($script:failures.Count){throw ('FAIL '+$script:failures.Count+'：'+($script:failures -join ' | '))}
Write-Host 'ALL PASS: audit-mode resident Windows Setup host accepted only by exact path and argument-free command line; other setup.exe still rejected'
