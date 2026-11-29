#Requires -Version 5.1
# 一鍵入口最開頭的自動登入密碼：當場驗證、錯誤重問、跨提權只交 DPAPI 交接檔，且單獨模組仍自己詢問。
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
function Assert([bool]$Value,[string]$Name){Write-Host ('@@ASSERT@@'+(@{Name=$Name;Passed=$Value}|ConvertTo-Json -Compress));if(-not $Value){throw $Name}}
$library=Join-Path $root 'core/autologon_preflight_library.ps1'
Assert (Test-Path -LiteralPath $library -PathType Leaf) '一鍵入口有最開頭詢問自動登入密碼的程式庫'
. $library
function Secure([string]$Text){ConvertTo-SecureString -String $Text -AsPlainText -Force}
function Plain([securestring]$Value){[Net.NetworkCredential]::new('',$Value).Password}
$script:codes=@();$script:prompts=0;$script:checked=@()
function Read-Host {param($Prompt,[switch]$AsSecureString);$script:prompts++;if(-not $AsSecureString){throw '密碼必須以 SecureString 讀取'};if($script:nullRead){return $null};return (Secure ('typed-'+$script:prompts))}
function Test-SetupAutoLogonPassword {param($UserName,[securestring]$Password);$script:checked+=($UserName+':'+(Plain $Password));$code=$script:codes[$script:checked.Count-1];return $code}
function Run([int[]]$Codes){$script:codes=$Codes;$script:prompts=0;$script:checked=@();$script:nullRead=$false;$script:result=$null;$script:failure='';$script:output=''
 try{$script:output=(@(& {$script:result=Read-SetupAutoLogonCredential -UserName 'fixture-user'} 6>&1)|ForEach-Object{[string]$_}) -join "`n"}catch{$script:failure=$_.Exception.Message}}
Run @(0)
Assert ($script:prompts -eq 1 -and (Plain $script:result) -ceq 'typed-1' -and $script:checked[0] -ceq 'fixture-user:typed-1' -and -not $script:failure) '正確密碼只問一次並回傳 SecureString'
Assert ($script:output -notmatch 'typed-') '畫面不顯示輸入的密碼'
Run @(1326,0)
Assert ($script:prompts -eq 2 -and (Plain $script:result) -ceq 'typed-2' -and $script:output -match '密碼不正確' -and -not $script:failure) '密碼錯誤當場重問，第二次正確才繼續'
foreach($code in @(1327,1385)){Run @($code);Assert ($script:prompts -eq 1 -and $script:result -and -not $script:failure) ('密碼正確但登入受限仍接受 '+$code)}
Run @(1909)
Assert ($script:prompts -eq 1 -and $script:failure -match '鎖定' -and -not $script:result) '帳號鎖定不重問直接停止'
Run @(1326,1326,1326,1326,1326)
Assert ($script:prompts -eq 5 -and $script:failure -match '連續輸入錯誤' -and -not $script:result) '連續錯誤到上限即停止以免鎖定帳號'
$script:codes=@(0);$script:prompts=0;$script:checked=@();$script:nullRead=$true;$failure=''
try{$null=Read-SetupAutoLogonCredential -UserName 'fixture-user' 6>$null}catch{$failure=$_.Exception.Message}
Assert ($failure -match '沒有讀到' -and $script:checked.Count -eq 0) '讀不到輸入時停止，不以空值驗證'
Remove-Item Function:\Read-Host,Function:\Test-SetupAutoLogonPassword
. $library
$missing='windows_setup_no_such_user_'+[guid]::NewGuid().ToString('N').Substring(0,8)
Assert ((Test-SetupAutoLogonPassword -UserName $missing -Password (Secure 'fixture-wrong')) -eq 1326) '真 LogonUser 對不存在的本機帳號回報密碼錯誤'
$fixture=Join-Path $env:TEMP ('autologon_preflight_'+[guid]::NewGuid().ToString('N'));[void][IO.Directory]::CreateDirectory($fixture)
$oldTemp=$env:TEMP
try{
 $env:TEMP=$fixture
 $path=Protect-SetupAutoLogonHandoff -Credential (Secure 'fixture-secret')
 Assert (Test-SetupAutoLogonHandoffPath -Path $path) '交接檔位於目前使用者暫存資料夾'
 Assert ([string]::Equals([IO.Path]::GetDirectoryName($path),$fixture,[StringComparison]::OrdinalIgnoreCase) -and [IO.Path]::GetFileName($path) -cmatch '\Awindows_setup_autologon_[0-9a-f]{32}\.dat\z') '交接檔名稱固定格式'
 Assert (-not ([IO.File]::ReadAllText($path).Contains('fixture-secret'))) '交接檔不含明文密碼'
 $received=Receive-SetupAutoLogonHandoff -Path $path
 Assert ((Plain $received) -ceq 'fixture-secret' -and -not [IO.File]::Exists($path)) '提權後讀回同一密碼並立即刪除交接檔'
 $failure='';try{$null=Receive-SetupAutoLogonHandoff -Path $path}catch{$failure=$_.Exception.Message}
 Assert ($failure -match '找不到') '交接檔只能使用一次'
 $outside=Join-Path ([IO.Path]::GetDirectoryName($fixture)) ('windows_setup_autologon_'+[guid]::NewGuid().ToString('N')+'.dat');[IO.File]::WriteAllText($outside,'x')
 try{$failure='';try{$null=Receive-SetupAutoLogonHandoff -Path $outside}catch{$failure=$_.Exception.Message}
  Assert ($failure -match '位置不符合' -and [IO.File]::Exists($outside)) '暫存資料夾以外的檔案不讀不刪'}finally{[IO.File]::Delete($outside)}
 foreach($bad in @('relative.dat',(Join-Path $fixture 'other.dat'),(Join-Path $fixture 'windows_setup_autologon_ABC.dat'),'')){Assert (-not (Test-SetupAutoLogonHandoffPath -Path $bad)) ('拒絕非交接檔路徑 '+$bad)}
 # 換成另一個帳號提權：提權後程序的 TEMP 不同，仍須刪掉原使用者留下的交接檔；名稱不符的檔案不刪。
 $original=Protect-SetupAutoLogonHandoff -Credential (Secure 'fixture-secret');$foreign=Join-Path $fixture 'foreign.dat';[IO.File]::WriteAllText($foreign,'x')
 $otherTemp=Join-Path $fixture 'other_admin_temp';[void][IO.Directory]::CreateDirectory($otherTemp);$env:TEMP=$otherTemp
 Remove-SetupAutoLogonHandoff -Path $original;Remove-SetupAutoLogonHandoff -Path $foreign;Remove-SetupAutoLogonHandoff -Path 'windows_setup_autologon_0123456789abcdef0123456789abcdef.dat'
 Assert (-not [IO.File]::Exists($original) -and [IO.File]::Exists($foreign)) '提權後 TEMP 不同時仍刪除固定格式的交接檔，不刪其他檔案'
 $env:TEMP=$fixture
 $broken=Join-Path $fixture ('windows_setup_autologon_'+[guid]::NewGuid().ToString('N')+'.dat');[IO.File]::WriteAllText($broken,'not-dpapi')
 $failure='';try{$null=Receive-SetupAutoLogonHandoff -Path $broken}catch{$failure=$_.Exception.Message}
 Assert ($failure -match '無法讀取' -and -not [IO.File]::Exists($broken)) '無法解密時停止且不留下交接檔'
}finally{$env:TEMP=$oldTemp;Remove-Item -LiteralPath $fixture -Recurse -Force -ErrorAction SilentlyContinue}
$module=[IO.File]::ReadAllText((Join-Path $root 'modules/accounts/apply_autologon_settings.ps1'))
Assert ($module -match "Read-Host '請輸入自動登入帳號的現有密碼' -AsSecureString" -and $module -match 'if \(-not \$AutoLogonPassword\)') '單獨執行自動登入模組仍自己詢問密碼'
Write-Host 'ALL PASS: autologon preflight'
