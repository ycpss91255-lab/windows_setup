#Requires -Version 5.1
# 一鍵入口在最開頭詢問並驗證自動登入密碼；密碼只以 SecureString 或目前使用者 DPAPI 密文存在，不進命令列、轉錄或報告。
function Test-SetupAutoLogonPassword {
 # 回傳 Windows 錯誤碼；0 表示密碼正確。密碼以非受控記憶體傳給 LogonUser，用完立即清零。
 param([string]$UserName=$env:USERNAME,[securestring]$Password)
 if(-not ('WindowsSetup.AutoLogonCredential' -as [type])){Add-Type -TypeDefinition 'using System;using System.Runtime.InteropServices;namespace WindowsSetup{public static class AutoLogonCredential{[DllImport("advapi32.dll",SetLastError=true,CharSet=CharSet.Unicode)]public static extern bool LogonUserW(string user,string domain,IntPtr password,int logonType,int provider,out IntPtr token);[DllImport("kernel32.dll",SetLastError=true)]public static extern bool CloseHandle(IntPtr handle);}}' -ErrorAction Stop}
 $pointer=[Runtime.InteropServices.Marshal]::SecureStringToGlobalAllocUnicode($Password);$token=[IntPtr]::Zero
 try{
  if([WindowsSetup.AutoLogonCredential]::LogonUserW($UserName,'.',$pointer,2,0,[ref]$token)){return 0}
  return [Runtime.InteropServices.Marshal]::GetLastWin32Error()
 }finally{
  [Runtime.InteropServices.Marshal]::ZeroFreeGlobalAllocUnicode($pointer)
  if($token -ne [IntPtr]::Zero){[void][WindowsSetup.AutoLogonCredential]::CloseHandle($token)}
 }
}
function Get-SetupAutoLogonPasswordFailure {
 param([int]$Code)
 switch($Code){
  1909 {'帳號已被鎖定，暫時無法驗證密碼；請稍後或解除鎖定後重新執行。'}
  1330 {'帳號密碼已過期；請先登入 Windows 變更密碼後重新執行。'}
  1907 {'帳號必須先變更密碼；請先登入 Windows 變更密碼後重新執行。'}
  1331 {'帳號已停用，無法設定自動登入。'}
  default {'無法驗證自動登入密碼（Windows 錯誤碼 '+$Code+'）。'}
 }
}
function Read-SetupAutoLogonCredential {
 # 錯誤密碼（1326）當場重問；密碼正確但登入受限（1327 空白密碼、1385 登入類型未授權）視為正確；其他狀態直接停止。
 param([string]$UserName=$env:USERNAME,[int]$MaxAttempts=5)
 Write-Host '自動登入需要目前帳號的 Windows 密碼。請在這裡輸入一次，確認正確後其餘設定會自動完成，不再詢問密碼。' -ForegroundColor Cyan
 for($attempt=1;$attempt -le $MaxAttempts;$attempt++){
  $secure=Read-Host '請輸入自動登入帳號的現有密碼' -AsSecureString
  if($null -eq $secure){throw '沒有讀到自動登入密碼，已停止；請重新執行 windows.cmd。'}
  $code=Test-SetupAutoLogonPassword -UserName $UserName -Password $secure
  if($code -in @(0,1327,1385)){Write-Host '密碼正確。' -ForegroundColor Green;return $secure}
  $secure.Dispose()
  if($code -ne 1326){throw (Get-SetupAutoLogonPasswordFailure -Code $code)}
  if($attempt -lt $MaxAttempts){Write-Host ('密碼不正確，請重新輸入（還可再試 '+($MaxAttempts-$attempt)+' 次）。') -ForegroundColor Yellow}
 }
 throw '密碼連續輸入錯誤，已停止以免帳號被鎖定；確認密碼後重新執行 windows.cmd。'
}
function Test-SetupAutoLogonHandoffPath {
 # 交接檔只能是目前使用者暫存資料夾裡固定格式的檔名，不能指向其他位置。
 param([string]$Path)
 if(-not $Path -or -not $env:TEMP){return $false}
 try{
  if(-not [IO.Path]::IsPathRooted($Path)){return $false}
  $full=[IO.Path]::GetFullPath($Path)
  $parent=[IO.Path]::GetDirectoryName($full).TrimEnd('\')
  $temp=[IO.Path]::GetFullPath($env:TEMP).TrimEnd('\')
  return (([IO.Path]::GetFileName($full) -cmatch '\Awindows_setup_autologon_[0-9a-f]{32}\.dat\z') -and [string]::Equals($parent,$temp,[StringComparison]::OrdinalIgnoreCase))
 }catch{return $false}
}
function Protect-SetupAutoLogonHandoff {
 # 跨提權邊界只交出檔案路徑；內容是目前使用者 DPAPI 密文，只有同一帳號能解開。
 param([securestring]$Credential)
 $path=Join-Path $env:TEMP ('windows_setup_autologon_'+[guid]::NewGuid().ToString('N')+'.dat')
 [IO.File]::WriteAllText($path,(ConvertFrom-SecureString -SecureString $Credential),[Text.Encoding]::ASCII)
 return $path
}
function Remove-SetupAutoLogonHandoff {
 # 刪除只核對絕對路徑與固定檔名：換成另一個帳號提權時，交接檔在原使用者的 TEMP，不在目前程序的 TEMP。
 param([string]$Path)
 if(-not $Path){return}
 try{
  if(-not [IO.Path]::IsPathRooted($Path)){return}
  $full=[IO.Path]::GetFullPath($Path)
  if(([IO.Path]::GetFileName($full) -cmatch '\Awindows_setup_autologon_[0-9a-f]{32}\.dat\z') -and [IO.File]::Exists($full)){[IO.File]::Delete($full)}
 }catch{return}
}
function Receive-SetupAutoLogonHandoff {
 # 讀出後立即刪檔，再解密；失敗也不留下交接檔。
 param([string]$Path)
 if(-not (Test-SetupAutoLogonHandoffPath -Path $Path)){throw '自動登入密碼交接檔位置不符合預期，已停止。'}
 try{$text=[IO.File]::ReadAllText($Path)}catch{throw '找不到提權前輸入的自動登入密碼；請重新執行 windows.cmd。'}finally{Remove-SetupAutoLogonHandoff -Path $Path}
 try{return (ConvertTo-SecureString -String $text.Trim() -ErrorAction Stop)}catch{throw '無法讀取提權前輸入的自動登入密碼；請重新執行 windows.cmd。'}
}
