#Requires -Version 5.1
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
function Assert([bool]$Condition,[string]$Message){Write-Host ('@@ASSERT@@'+(@{Name=$Message;Passed=$Condition}|ConvertTo-Json -Compress));if(-not $Condition){throw $Message}}
# 取得固定 Pester 時遇到暫態下載失敗（逾時、408、429、5xx）要有上限地重試並記錄原因；
# 其他錯誤立即停止；重試不放寬 SHA512 核對，也不留下可冒用的部分檔。全程以替身取代網路與等待。
$source=Join-Path $root 'script/test/powershell_coverage.ps1'
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseFile($source,[ref]$tokens,[ref]$errors)
$function=$ast.FindAll({param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] -and $node.Name -ceq 'Get-PinnedPester'},$true)|Select-Object -First 1
Assert ($null -ne $function) '覆蓋率腳本提供固定版本 Pester 的取得函式'
. (Join-Path $root 'script/docker/download_library.ps1')
class PesterDownloadFixtureResponse : System.Net.WebResponse {
 [int]$StatusCode
 PesterDownloadFixtureResponse([int]$Code){$this.StatusCode=$Code}
}
$work=Join-Path $env:TEMP ('pester_retry_'+[guid]::NewGuid().ToString('N'))
$savedTemp=$env:TEMP;$savedTmp=$env:TMP;$savedPackage=$env:WINDOWS_SETUP_PESTER_PACKAGE_PATH
try{
 [void][IO.Directory]::CreateDirectory($work)
 # 以真正的 zip 當作官方套件，雜湊由測試自己計算，不連網。
 $zipPath=Join-Path $work 'official.zip'
 Add-Type -AssemblyName System.IO.Compression
 $stream=[IO.File]::Open($zipPath,'Create')
 $archive=New-Object IO.Compression.ZipArchive($stream,[IO.Compression.ZipArchiveMode]::Create)
 $entry=$archive.CreateEntry('Pester.psd1');$writer=New-Object IO.StreamWriter($entry.Open());$writer.Write("@{ModuleVersion='6.0.0'}");$writer.Dispose()
 $archive.Dispose();$stream.Dispose()
 $script:official=[IO.File]::ReadAllBytes($zipPath)
 $packageHash=[Convert]::ToBase64String([Security.Cryptography.SHA512]::Create().ComputeHash($script:official))
 $tempRoot=Join-Path $work 'temp';[void][IO.Directory]::CreateDirectory($tempRoot)
 $env:TEMP=$tempRoot;$env:TMP=$tempRoot;Remove-Item Env:\WINDOWS_SETUP_PESTER_PACKAGE_PATH -ErrorAction SilentlyContinue
 $cacheDir=Join-Path $tempRoot 'windows_setup_pester_6_0_0'
 $cacheZip=Join-Path $cacheDir 'pester.zip'
 # 替身：依 $script:codes 逐次回應；0 成功、-1 逾時、-3 成功但內容被竄改、其他為 HTTP 狀態碼。
 function Invoke-WebRequest {
  param($Uri,$OutFile,[switch]$UseBasicParsing,$ErrorAction,$TimeoutSec)
  $script:calls++
  $script:requests+=@([pscustomobject]@{Uri=[string]$Uri;TimeoutSec=$TimeoutSec;Tls=[Net.ServicePointManager]::SecurityProtocol})
  $code=$script:codes[[Math]::Min($script:calls-1,$script:codes.Count-1)]
  [IO.File]::WriteAllBytes($OutFile,[byte[]](9,9,9))
  if($code -eq -1){throw [Net.WebException]::new('fixture timeout',$null,[Net.WebExceptionStatus]::Timeout,$null)}
  if($code -gt 0){throw [Net.WebException]::new('fixture HTTP',$null,[Net.WebExceptionStatus]::ProtocolError,[PesterDownloadFixtureResponse]::new($code))}
  if($code -eq -3){[IO.File]::WriteAllBytes($OutFile,[byte[]](1,2,3));return}
  [IO.File]::WriteAllBytes($OutFile,$script:official)
 }
 function Start-Sleep {param($Seconds);$script:sleeps+=@($Seconds)}
 . ([scriptblock]::Create($function.Extent.Text))
 function Invoke-Case([int[]]$Codes){
  Remove-Item -LiteralPath $cacheDir -Recurse -Force -ErrorAction SilentlyContinue
  $script:calls=0;$script:sleeps=@();$script:requests=@();$script:codes=$Codes
  $failure='';$result=$null
  $records=@(try{Get-PinnedPester 6>&1}catch{$failure=$_.Exception.Message})
  $result=@($records|Where-Object {$_ -is [string]})|Select-Object -Last 1
  $log=(@($records|Where-Object {$_ -is [Management.Automation.InformationRecord]}|ForEach-Object {[string]$_.MessageData}) -join "`n")
  $leftover=@(Get-ChildItem -LiteralPath $cacheDir -File -ErrorAction SilentlyContinue|Where-Object {$_.Name -like '*.download' -or $_.Name -like '*.partial'})
  return [pscustomobject]@{Failure=$failure;Result=$result;Log=$log;Calls=$script:calls;Sleeps=($script:sleeps -join ',');Leftover=$leftover.Count;Cached=(Test-Path -LiteralPath $cacheZip -PathType Leaf);Requests=$script:requests}
 }

 $case=Invoke-Case @(502,0)
 Assert ($case.Failure -eq '' -and $null -ne $case.Result -and (Test-Path -LiteralPath $case.Result -PathType Leaf)) ('一次 502 後重試成功並回傳可載入的 Pester 清單檔：'+$case.Failure)
 Assert ($case.Calls -eq 2 -and $case.Sleeps -ceq '1') '502 後只多試一次，等待有上限'
 Assert ($case.Log -match 'HTTP 502' -and $case.Log -match 'retry=true') '暫態失敗原因與是否重試記錄在輸出'
 Assert ($case.Cached -and $case.Leftover -eq 0) '成功後發布快取且不留下載或部分檔'
 Assert (@($case.Requests|Where-Object {$_.Uri -cne 'https://www.powershellgallery.com/api/v2/package/Pester/6.0.0' -or $_.TimeoutSec -ne 120 -or -not ($_.Tls -band [Net.SecurityProtocolType]::Tls12)}).Count -eq 0) '每次請求固定官方 URL、TLS 1.2 與單次逾時上限'

 $case=Invoke-Case @(-1,503,0)
 Assert ($case.Failure -eq '' -and $case.Calls -eq 3 -and $case.Sleeps -ceq '1,2') '逾時與 503 連續發生仍在三次內成功'

 $case=Invoke-Case @(502)
 Assert ($case.Failure -ne '' -and $case.Calls -eq 3 -and $case.Sleeps -ceq '1,2') '持續 502 最多三次後失敗，等待總和有上限'
 Assert (-not $case.Cached -and $case.Leftover -eq 0) '持續失敗不產生快取也不留部分檔'
 Assert (([regex]::Matches($case.Log,'HTTP 502')).Count -eq 3 -and $case.Log -match 'retry=false') '每次失敗原因都記錄，最後一次標明不再重試'

 $case=Invoke-Case @(404)
 Assert ($case.Failure -ne '' -and $case.Calls -eq 1 -and $case.Sleeps -ceq '' -and -not $case.Cached) '404 不重試並立即失敗'

 $case=Invoke-Case @(502,-3)
 Assert ($case.Failure -like '*SHA512*' -and $case.Calls -eq 2 -and -not $case.Cached -and $case.Leftover -eq 0) '重試後下載內容雜湊不符仍拒絕，不發布快取'

 # 預備套件缺失時不退回網路。
 $env:WINDOWS_SETUP_PESTER_PACKAGE_PATH=Join-Path $work 'missing.zip'
 $case=Invoke-Case @(0)
 Assert ($case.Failure -ne '' -and $case.Calls -eq 0) '預備套件缺失時拒絕且不連網'
 Remove-Item Env:\WINDOWS_SETUP_PESTER_PACKAGE_PATH
}finally{
 $env:TEMP=$savedTemp;$env:TMP=$savedTmp
 if($null -ne $savedPackage){$env:WINDOWS_SETUP_PESTER_PACKAGE_PATH=$savedPackage}else{Remove-Item Env:\WINDOWS_SETUP_PESTER_PACKAGE_PATH -ErrorAction SilentlyContinue}
 if($work.StartsWith([IO.Path]::GetFullPath($savedTemp),[StringComparison]::OrdinalIgnoreCase)){Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue}
}
Write-Host 'ALL PASS: Pester download retry fixture only; no network'
