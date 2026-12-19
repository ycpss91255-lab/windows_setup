#Requires -Version 5.1
param([switch]$AfterRestart,[switch]$VerifyOnly,[string]$DriverPackagePath,[string]$ConfirmedBoard,[string]$ConfirmationComputer,[switch]$NonInteractive)
$ErrorActionPreference='Stop'
if($AfterRestart -and $VerifyOnly){throw 'AfterRestart 與 VerifyOnly 不可同時指定。'}
$entry=if($AfterRestart){'verify_after_restart.ps1'}elseif($VerifyOnly){'verify_only.ps1'}else{'configure_setup.ps1'}
if($AfterRestart -or $VerifyOnly){
 if($DriverPackagePath -or $ConfirmedBoard -or $ConfirmationComputer){throw '重開後／只驗證使用同機紀錄的驅動選擇；如要重新選擇請執行一般 Windows 入口。'}
 & (Join-Path $PSScriptRoot $entry)
}else{
 . (Join-Path $PSScriptRoot 'network_preflight_library.ps1')
 . (Join-Path $PSScriptRoot 'hardware.ps1')
 . (Join-Path $PSScriptRoot 'autologon_preflight_library.ps1')
 $interactive=(-not $NonInteractive) -and (Test-SetupInteractiveHost)
 # 需要回答的問題全部在最開頭：先問並驗證自動登入密碼，再網路預檢與選包，之後全自動。
 $credential=@{};if($interactive){$credential.AutoLogonCredential=Read-SetupAutoLogonCredential -UserName $env:USERNAME}
 Show-SetupNetworkPreflight -Interactive:$interactive
 try{$request=Select-SetupDriverRequest -PackageRoot (Split-Path -Parent $PSScriptRoot) -DriverPackagePath $DriverPackagePath -PathSpecified:$PSBoundParameters.ContainsKey('DriverPackagePath') -ConfirmedBoard $ConfirmedBoard -ConfirmationComputer $ConfirmationComputer -Interactive:$interactive}
 catch{Write-SetupAbortedDriverChoice -PackageRoot (Split-Path -Parent $PSScriptRoot) -ErrorRecord $_;throw}
 & (Join-Path $PSScriptRoot $entry) -DriverPackagePath $request.DriverPackagePath -ConfirmedBoard $request.ConfirmedBoard -ConfirmationComputer $request.ConfirmationComputer -SelectionRecord ([string]$request.SelectionRecord) -NonInteractive:$NonInteractive @credential
}