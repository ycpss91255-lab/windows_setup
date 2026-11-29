#Requires -Version 5.1
#Requires -RunAsAdministrator
param([switch]$VerifyOnly,[string]$VerificationRunId)
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'debloat_library.ps1')
# App cleanup and the privacy policies are independent: one failing must not skip the other, and both are reported.
$failures=New-Object System.Collections.Generic.List[string]
try{Invoke-SetupDebloat -ModuleRoot $PSScriptRoot -VerifyOnly:$VerifyOnly -VerificationRunId $VerificationRunId|Out-Null}catch{$failures.Add('清理：'+$_.Exception.Message)}
if(-not $VerifyOnly){
 try{
  . (Join-Path $PSScriptRoot '../privacy/privacy_library.ps1')
  Invoke-CurrentUserPrivacy|Out-Null
 }catch{$failures.Add('隱私政策：'+$_.Exception.Message)}
}
if($failures.Count){throw ($failures -join '；')}
Write-Host 'Win11Debloat 清理與適用功能登錄讀回完成。' -ForegroundColor Green