#Requires -Version 5.1
# #499：Init 產生的 oobeSystem 答案檔須帶入目前系統的地區、鍵盤、時區與 OOBE 頁面設定，使 OOBE 不再詢問。
# 所有系統值皆由注入來源提供，不讀取或變更本機設定。
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
. (Join-Path $root 'modules/init/oobe_library.ps1')
$script:failures=@()
function Assert([bool]$Condition,[string]$Name){[Console]::Out.WriteLine('@@ASSERT@@'+(@{Name=$Name;Passed=$Condition}|ConvertTo-Json -Compress));if(-not $Condition){$script:failures+=$Name}}
function Lang([string]$Tag,[string[]]$Tips){[pscustomobject]@{LanguageTag=$Tag;InputMethodTips=$Tips}}
function Sources([hashtable]$Override=@{}){
 $base=@{
  LanguageList={@((Lang 'fr-FR' @('040C:0000040C')),(Lang 'en-US' @('0409:00000409')))}
  SystemLocale={'ja-JP'}
  UILanguage={'en-US'}
  UserLocale={'en-GB'}
  TimeZone={'Tokyo Standard Time'}
  InstalledUILanguages={@('en-US','ja-JP')}
  TimeZoneIds={@('Tokyo Standard Time','UTC')}
 }
 foreach($key in $Override.Keys){$base[$key]=$Override[$key]}
 return $base
}
$marker='NUC-INIT-'+('b'*32)
function Answer($Regional){
 [xml]$x=New-InitAnswerXml -UserName 'fixture_user' -Password 'fixture_password' -CleanupCommand 'cleanup.cmd' -Marker $marker -Regional $Regional
 $m=New-Object Xml.XmlNamespaceManager($x.NameTable);$m.AddNamespace('u','urn:schemas-microsoft-com:unattend')
 return @{Xml=$x;Ns=$m}
}
function Text($A,[string]$Path){$node=$A.Xml.SelectSingleNode($Path,$A.Ns);if($null -eq $node){return $null};return $node.InnerText}

try{
 # 1. 全部值可取得：值來自注入來源（刻意與本機不同的組合），不寫死。
 $r=Get-InitOobeRegionalSettings -Sources (Sources)
 Assert ($r.Settings.InputLocale -ceq '0409:00000409;040C:0000040C') '#502：InputLocale 第一個（預設鍵盤）固定為英文美式鍵盤，即使使用者清單第一個不是它；其他鍵盤保留且不重複'
 Assert ($r.Settings.SystemLocale -ceq 'ja-JP' -and $r.Settings.UILanguage -ceq 'en-US' -and $r.Settings.UserLocale -ceq 'en-GB') 'SystemLocale、UILanguage、UserLocale 取自注入的系統值'
 Assert ($r.Settings.TimeZone -ceq 'Tokyo Standard Time') 'TimeZone 取自注入的系統時區 ID'
 Assert (@($r.Skipped).Count -eq 0) '全部可取得時沒有略過項目'
 $a=Answer $r.Settings
 $intl='//u:settings[@pass="oobeSystem"]/u:component[@name="Microsoft-Windows-International-Core"]'
 $component=$a.Xml.SelectSingleNode($intl,$a.Ns)
 Assert ($null -ne $component -and $component.GetAttribute('processorArchitecture') -ceq 'amd64' -and $component.GetAttribute('publicKeyToken') -ceq '31bf3856ad364e35' -and $component.GetAttribute('language') -ceq 'neutral' -and $component.GetAttribute('versionScope') -ceq 'nonSxS') 'oobeSystem 含屬性完整的 International-Core 元件'
 Assert ((Text $a "$intl/u:InputLocale") -ceq '0409:00000409;040C:0000040C' -and (Text $a "$intl/u:SystemLocale") -ceq 'ja-JP' -and (Text $a "$intl/u:UILanguage") -ceq 'en-US' -and (Text $a "$intl/u:UserLocale") -ceq 'en-GB') 'International-Core 寫入四項地區與鍵盤設定'
 Assert ((@($component.ChildNodes|ForEach-Object LocalName) -join ',') -ceq 'InputLocale,SystemLocale,UILanguage,UserLocale') 'International-Core 子元素依文件順序'
 $shell='//u:settings[@pass="oobeSystem"]/u:component[@name="Microsoft-Windows-Shell-Setup"]'
 Assert ((Text $a "$shell/u:TimeZone") -ceq 'Tokyo Standard Time') 'Shell-Setup 寫入 TimeZone'
 Assert ((Text $a "$shell/u:OOBE/u:HideEULAPage") -ceq 'true' -and (Text $a "$shell/u:OOBE/u:HideLocalAccountScreen") -ceq 'true' -and (Text $a "$shell/u:OOBE/u:HideOEMRegistrationScreen") -ceq 'true' -and (Text $a "$shell/u:OOBE/u:ProtectYourPC") -ceq '3') 'OOBE 隱藏授權、本機帳號與 OEM 註冊頁，ProtectYourPC 為 3（關閉快速設定）'
 Assert ((Text $a "$shell/u:OOBE/u:HideOnlineAccountScreens") -ceq 'true' -and (Text $a "$shell/u:OOBE/u:HideWirelessSetupInOOBE") -ceq 'true') '既有離線帳號設定保留'
 Assert ($a.Xml.SelectNodes('//u:SkipMachineOOBE|//u:SkipUserOOBE|//u:AutoLogon',$a.Ns).Count -eq 0) '仍不假裝完成 OOBE 或自動登入'
 Assert (@($a.Xml.SelectNodes('//*',$a.Ns)|Where-Object {$_.NamespaceURI -cne 'urn:schemas-microsoft-com:unattend'}).Count -eq 0) '所有元素都在 unattend 命名空間'
 $order=@($a.Xml.SelectSingleNode('//u:settings',$a.Ns).ChildNodes|ForEach-Object {$_.GetAttribute('name')}) -join ','
 Assert ($order -ceq 'Microsoft-Windows-International-Core,Microsoft-Windows-Shell-Setup') 'International-Core 位於 Shell-Setup 之前'

 # 2. 只有輸入法（IME）設定檔時，改用文件記載的語言標記格式，不臆測鍵盤配置。
 $ime=Get-InitOobeRegionalSettings -Sources (Sources @{LanguageList={@((Lang 'zh-Hant-TW' @('0404:{B115690A-EA02-48D5-A231-E3578D2FDF80}{B2F9C502-1742-11D4-9790-0080C882687E}')),(Lang 'en-US' @('0409:00000409')))}})
 Assert ($ime.Settings.InputLocale -ceq 'en-US;zh-TW') '#502：含 IME 時整串用語言標記，第一個為 en-US（預設輸入設定檔即 0409:00000409 美式鍵盤），中文輸入法保留在後'
 Assert (@($ime.Skipped).Count -eq 0) 'IME 情境不算略過'

 # 3. 無法可靠取得或格式不符時略過該元素並說明，不猜測。
 $bad=Get-InitOobeRegionalSettings -Sources (Sources @{LanguageList={throw 'fixture language failure'};SystemLocale={''};UILanguage={'de-DE'};UserLocale={'bad locale<'};TimeZone={'Mars Standard Time'}})
 foreach($key in @('SystemLocale','UILanguage','UserLocale','TimeZone')){Assert (-not $bad.Settings.Contains($key)) ('無法可靠取得時略過 '+$key)}
 Assert ($bad.Settings.InputLocale -ceq '0409:00000409') '#502：語言清單讀不到時仍只寫入美式鍵盤'
 Assert (@($bad.Skipped).Count -eq 5 -and @($bad.Skipped|Where-Object {$_ -notmatch '[一-鿿]'}).Count -eq 0) '每個略過項目都有中文原因'
 Assert (@($bad.Skipped|Where-Object {$_ -match 'UILanguage' -and $_ -match '安裝'}).Count -eq 1) 'UILanguage 不是已安裝語言時說明原因'
 Assert (@($bad.Skipped|Where-Object {$_ -match 'TimeZone'}).Count -eq 1) 'TimeZone 不是系統時區 ID 時說明原因'
 $b=Answer $bad.Settings
 Assert ((@($b.Xml.SelectSingleNode($intl,$b.Ns).ChildNodes|ForEach-Object LocalName) -join ',') -ceq 'InputLocale' -and (Text $b "$intl/u:InputLocale") -ceq '0409:00000409' -and $null -eq $b.Xml.SelectSingleNode("$shell/u:TimeZone",$b.Ns)) '#502：其他項目全部略過時 International-Core 只寫美式鍵盤，不寫 TimeZone'
 Assert ((Text $b "$shell/u:OOBE/u:HideEULAPage") -ceq 'true' -and (Text $b "$shell/u:OOBE/u:ProtectYourPC") -ceq '3') 'OOBE 頁面設定不依賴系統讀取結果'
 $unknown=Get-InitOobeRegionalSettings -Sources (Sources @{LanguageList={@(Lang 'en-US' @('0409:not-a-layout'))}})
 Assert ($unknown.Settings.InputLocale -ceq '0409:00000409' -and @($unknown.Skipped|Where-Object {$_ -match 'InputLocale'}).Count -eq 1) '#502：無法辨識的輸入法格式只寫入美式鍵盤並說明原因'
 $installedFail=Get-InitOobeRegionalSettings -Sources (Sources @{InstalledUILanguages={throw 'fixture registry failure'}})
 Assert (-not $installedFail.Settings.Contains('UILanguage') -and $installedFail.Settings.SystemLocale -ceq 'ja-JP') '無法確認已安裝語言時只略過 UILanguage'

 # 4. 既有四參數呼叫維持可用且不讀取系統地區值。
 [xml]$plain=New-InitAnswerXml -UserName 'fixture_user' -Password 'fixture_password' -CleanupCommand 'cleanup.cmd' -Marker $marker
 $pn=New-Object Xml.XmlNamespaceManager($plain.NameTable);$pn.AddNamespace('u','urn:schemas-microsoft-com:unattend')
 Assert ($null -eq $plain.SelectSingleNode($intl,$pn) -and $null -eq $plain.SelectSingleNode("$shell/u:TimeZone",$pn) -and $plain.SelectSingleNode("$shell/u:OOBE/u:HideEULAPage",$pn).InnerText -ceq 'true') '未提供地區設定時只寫固定的 OOBE 頁面設定'
 $rejected=$false;try{[void](New-InitAnswerXml -UserName 'u' -Password 'p' -CleanupCommand 'c' -Marker $marker -Regional @{Keyboard='x'})}catch{$rejected=$true}
 Assert $rejected '不接受未知的地區設定鍵'
}catch{
 $script:failures+=('unexpected: '+$_.Exception.Message)
}
if($script:failures.Count){foreach($f in $script:failures){[Console]::Out.WriteLine('FAIL: '+$f)};exit 1}
[Console]::Out.WriteLine('ALL PASS: Init answer regional settings; no system settings read or changed.')
