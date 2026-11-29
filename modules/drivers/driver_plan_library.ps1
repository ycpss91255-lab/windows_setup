#Requires -Version 5.1
# Lease registration and cleanup share these pure safety helpers after New returns.
. (Join-Path $PSScriptRoot '../updates/update_stage_library.ps1')
function Test-SetupDriverNotInstalled {
 param([Parameter(Mandatory=$true)]$Device)
 $code=$Device.ProblemCode
 return ($Device.Present -eq $true -and $Device.Status -eq 'Error' -and
  ($code -is [int] -or $code -is [uint32]) -and $code -eq 28 -and
  $Device.DriverSignatureKnown -is [bool] -and -not $Device.DriverSignatureKnown -and
  $Device.PSObject.Properties['DriverMetadataReadError'] -and [string]::IsNullOrEmpty([string]$Device.DriverMetadataReadError) -and
  [string]::IsNullOrEmpty([string]$Device.DriverInfPath) -and [string]::IsNullOrEmpty([string]$Device.DriverInfName) -and
  [string]::IsNullOrEmpty([string]$Device.DriverProvider) -and [string]::IsNullOrEmpty([string]$Device.DriverVersion) -and [string]::IsNullOrEmpty([string]$Device.DriverSigner))
}
function Add-SetupDriverNamingOnlyMarks {
 param([Parameter(Mandatory=$true)][object[]]$Entries,[Parameter(Mandatory=$true)][string]$ProfileId,[string]$DriversRoot=(Join-Path $PSScriptRoot '../../drivers'))
 # 已釘選的歷史驅動包不含 NamingOnly；以 repo 自己的清單標記補上。兩份清單身分對不上時如實失敗，不默默套用。
 if($ProfileId -cnotmatch '^[a-z0-9][a-z0-9_]{0,63}$'){throw '驅動設定檔識別不合法。'}
 $file=Join-Path (Join-Path $DriversRoot $ProfileId) 'manifest.json'
 if(-not (Test-Path -LiteralPath $file -PathType Leaf)){return}
 $repo=Get-Content -LiteralPath $file -Raw -Encoding UTF8|ConvertFrom-Json
 foreach($source in @($repo.Packages|ForEach-Object Drivers|Where-Object {$_.PSObject.Properties['NamingOnly']})){
  if($source.NamingOnly -isnot [bool] -or -not $source.NamingOnly){throw 'repo 驅動清單的 NamingOnly 只能是 true。'}
  foreach($driver in @($Entries|ForEach-Object Drivers|Where-Object {$_.Id -ceq $source.Id})){
   $sameIds=(@($driver.HardwareIds|Sort-Object) -join '|') -ceq (@($source.HardwareIds|Sort-Object) -join '|')
   if($driver.InfPath -cne $source.InfPath -or $driver.InfSHA256 -ine [string]$source.InfSHA256 -or -not $sameIds -or $driver.Provider -cne $source.Provider -or $driver.DriverVersion -cne $source.DriverVersion){throw ('驅動包清單與 repo 清單的宣告式目標不一致：'+$source.Id)}
   $driver|Add-Member -NotePropertyName NamingOnly -NotePropertyValue $true -Force
  }
 }
}
function Get-SetupDriverTargetPlan {
 param([Parameter(Mandatory=$true)]$Target,[object[]]$Devices=@(),[int]$Build,[string]$Architecture,[object[]]$OwnerTargets=@())
 $matches=@($Devices|Where-Object {$ids=@($_.HardwareIds);@($Target.HardwareIds|Where-Object {$_ -in $ids}).Count -gt 0})
 $status='';$reason=''
 if($Build -lt $Target.MinimumBuild -or $Architecture -ne $Target.Architecture){$status='NotApplicable';$reason='作業系統或架構不適用'}
 elseif(-not $matches){
  $possibleErrors=@($Devices|Where-Object {
   if(-not $_.HardwareIdsReadError){return $false}
   $instance=[string]$_.InstanceId
   $software=$_.Class -eq 'SoftwareComponent' -or $instance.StartsWith('SWD\DRIVERENUM\',[StringComparison]::OrdinalIgnoreCase)
   @($Target.HardwareIds|Where-Object {($_ -like 'SWC\*' -and $software) -or $instance.StartsWith(($_+'\'),[StringComparison]::OrdinalIgnoreCase) -or $instance.StartsWith(($_+'&'),[StringComparison]::OrdinalIgnoreCase)}).Count -gt 0
  })
  if($possibleErrors.Count){$status='Unverified';$reason='相符裝置硬體屬性未能讀取'}else{$status='Absent';$reason='未枚舉相符硬體'}
 }
 if($status){return [pscustomobject]@{InstanceId='';InfPath=$Target.InfPath;Status=$status;Reason=$reason;CurrentVersion='';TargetVersion=$Target.DriverVersion;TargetProvider=$Target.Provider;ProviderAliases=@($Target.ProviderAliases)}}
 if($PSBoundParameters.ContainsKey('OwnerTargets') -and $Target.PSObject.Properties['NamingOnly'] -and $Target.NamingOnly -eq $true){
  # 宣告式命名INF不綁定裝置：同一硬體ID的另一個非宣告式目標已驗證為目前或較新版本，才算通過。
  foreach($device in $matches){
   $owned=@($OwnerTargets|Where-Object {$_.InfPath -cne $Target.InfPath -and -not ($_.PSObject.Properties['NamingOnly'] -and $_.NamingOnly -eq $true)}|ForEach-Object {
    $owner=$_;$shared=@($owner.HardwareIds|Where-Object {$_ -in @($Target.HardwareIds) -and $_ -in @($device.HardwareIds)})
    if($shared.Count){@(Get-SetupDriverTargetPlan -Target $owner -Devices @($device) -Build $Build -Architecture $Architecture)|Where-Object {$_.InstanceId -ceq [string]$device.InstanceId -and $_.Status -in @('Current','NewerInstalled')}|ForEach-Object {$owner.InfPath}}
   })
   if($owned.Count){$status='Current';$reason='宣告式命名INF；同硬體ID由已驗證目標綁定：'+[IO.Path]::GetFileName([string]$owned[0])}else{$status='Unverified';$reason='宣告式命名INF；同硬體ID沒有已驗證綁定的其他目標'}
   [pscustomobject]@{InstanceId=[string]$device.InstanceId;InfPath=[string]$Target.InfPath;Status=$status;Reason=$reason;CurrentVersion=[string]$device.DriverVersion;CurrentProvider=[string]$device.DriverProvider;DriverSigned=$device.DriverSigned;TargetVersion=[string]$Target.DriverVersion;TargetProvider=[string]$Target.Provider;ProviderAliases=@($Target.ProviderAliases)}
  }
  return
 }
 foreach($device in $matches){
  $current=$null;$desired=$null
  $comparable=($device.DriverProvider -eq $Target.Provider -or $device.DriverProvider -in @($Target.ProviderAliases))
  if(-not [version]::TryParse([string]$Target.DriverVersion,[ref]$desired)){throw '目標驅動版本無法解析。'}
  if($device.HardwareIdsReadError){$status='Unverified';$reason='目標硬體屬性讀取失敗'}
  elseif($device.DriverMetadataReadError){$status='Unverified';$reason='目標驅動狀態屬性讀取失敗'}
  elseif(Test-SetupDriverNotInstalled -Device $device){$status='UpdateRequired';$reason='原生Code28確認未安裝驅動，使用已核相符目標'}
  elseif($device.PSObject.Properties['DriverSigned'] -and -not $device.DriverSigned){$status='Unverified';$reason='目前已載入驅動未確認簽章'}
  elseif($device.DriverProvider -eq 'Microsoft' -and $Target.Provider -ne 'Microsoft'){$status='UpdateRequired';$reason='原廠目標取代通用驅動'}
  elseif(-not $comparable -or -not [version]::TryParse([string]$device.DriverVersion,[ref]$current)){$status='Unverified';$reason='目前供應商或版本無法安全比較'}
  elseif($current -ge $desired -and $device.Status -ne 'OK'){$status='Unverified';$reason='版本已達目標但裝置狀態異常'}
  elseif($current -gt $desired){$status='NewerInstalled';$reason='保留目前較新版本'}
  elseif($current -eq $desired){$status='Current';$reason='已符合目標版本'}
  else{$status='UpdateRequired';$reason='目前版本低於已核目標'}
  [pscustomobject]@{InstanceId=[string]$device.InstanceId;InfPath=[string]$Target.InfPath;Status=$status;Reason=$reason;CurrentVersion=[string]$device.DriverVersion;CurrentProvider=[string]$device.DriverProvider;DriverSigned=$device.DriverSigned;TargetVersion=[string]$Target.DriverVersion;TargetProvider=[string]$Target.Provider;ProviderAliases=@($Target.ProviderAliases)}
 }
}
function Get-SetupDriverReadback {
 param([Parameter(Mandatory=$true)]$Plan,[object[]]$Devices=@())
 $device=@($Devices|Where-Object InstanceId -eq $Plan.InstanceId)
 $status='Unverified';$version='';$reason='安裝後未讀回唯一正常裝置與目標版本'
 if($device.Count -eq 1){
  $version=[string]$device[0].DriverVersion;$current=$null;$target=$null
  $providerMatches=($device[0].DriverProvider -eq $Plan.TargetProvider -or $device[0].DriverProvider -in @($Plan.ProviderAliases))
  $signed=(-not $device[0].PSObject.Properties['DriverSigned'] -or $device[0].DriverSigned)
  if($device[0].Status -eq 'OK' -and $signed -and $providerMatches -and [version]::TryParse($version,[ref]$current) -and [version]::TryParse([string]$Plan.TargetVersion,[ref]$target)){
   if($current -gt $target){$status='NewerInstalled';$reason='讀回較新版本，沒有降版'}
   elseif($current -eq $target){$status=if($Plan.Status -eq 'UpdateRequired'){'Updated'}else{'Current'};$reason='已讀回正常裝置及目標版本'}
  }
 }
 [pscustomobject]@{InstanceId=$Plan.InstanceId;InfPath=$Plan.InfPath;Status=$status;Reason=$reason;PreviousVersion=$Plan.CurrentVersion;CurrentVersion=$version;TargetVersion=$Plan.TargetVersion;Provider=$Plan.TargetProvider}
}
function Assert-SetupDriverTargetIntegrity {
 param([Parameter(Mandatory=$true)]$Target,[Parameter(Mandatory=$true)][string]$Root)
 $base=[IO.Path]::GetFullPath($Root).TrimEnd('\')+'\'
 foreach($kind in @('Inf','Catalog')){
  $relative=[string]$Target.($kind+'Path');$expected=[string]$Target.($kind+'SHA256')
  if(-not $relative -or [IO.Path]::IsPathRooted($relative) -or $relative -match '(^|[\\/])\.\.([\\/]|$)' -or $expected -notmatch '^[A-Fa-f0-9]{64}$'){throw 'INF/CAT 需要安全相對路徑及有效釘選 hash。'}
  $file=[IO.Path]::GetFullPath((Join-Path $base $relative))
  if(-not $file.StartsWith($base,[StringComparison]::OrdinalIgnoreCase)){throw 'INF/CAT 超出驅動目錄。'}
  $walk=Get-Item -LiteralPath $file -ErrorAction Stop
  while($walk -and $walk.FullName.Length -ge $base.TrimEnd('\').Length){if($walk.Attributes -band [IO.FileAttributes]::ReparsePoint){throw '驅動內容不可透過重新解析點。'};$walk=if($walk -is [IO.FileInfo]){$walk.Directory}else{$walk.Parent}}
  if((Get-FileHash -LiteralPath $file -Algorithm SHA256 -ErrorAction Stop).Hash -ne $expected){throw ($kind+' SHA256 不符。')}
 }
 $catalog=Join-Path $base $Target.CatalogPath
 $signature=Get-AuthenticodeSignature -LiteralPath $catalog -ErrorAction Stop
 if($signature.Status -ne 'Valid' -or $signature.SignerCertificate.Subject -notmatch '(^|,\s*)CN=Microsoft Windows Hardware Compatibility Publisher(,|$)'){throw 'CAT 未通過 Microsoft 硬體相容簽章驗證。'}
 return $true
}
function Get-SetupDriverDeviceInventory {
 param([object[]]$Targets=@())
 $signed=@(Get-CimInstance Win32_PnPSignedDriver -ErrorAction Stop)
 foreach($device in @(Get-PnpDevice -PresentOnly -ErrorAction Stop)){
  if($Targets.Count){
   $candidate=$false;$instance=[string]$device.InstanceId
   foreach($id in @($Targets|ForEach-Object HardwareIds)){
    $baseId=([string]$id -replace '&REV_[0-9A-F]+$','')
    if(($id -like 'SWC\*' -and ($device.Class -eq 'SoftwareComponent' -or $instance.StartsWith('SWD\DRIVERENUM\',[StringComparison]::OrdinalIgnoreCase))) -or $instance.StartsWith(($baseId+'\'),[StringComparison]::OrdinalIgnoreCase) -or $instance.StartsWith(($baseId+'&'),[StringComparison]::OrdinalIgnoreCase)){$candidate=$true;break}
   }
   if(-not $candidate){continue}
  }
  $driver=@($signed|Where-Object DeviceID -eq $device.InstanceId|Select-Object -First 1)
  $ids=@();$readError=''
  foreach($key in @('DEVPKEY_Device_HardwareIds','DEVPKEY_Device_CompatibleIds')){
   try{$ids+=@((Get-PnpDeviceProperty -InstanceId $device.InstanceId -KeyName $key -ErrorAction Stop).Data)}catch{$readError=$_.Exception.Message}
  }
  $problemCode=$null;$driverInfPath=[string]$driver.InfName;$metadataError=''
  $signatureKnown=($null -ne $driver.IsSigned)
  if($device.Status -eq 'Error' -and [string]::IsNullOrEmpty([string]$driver.DriverProviderName) -and [string]::IsNullOrEmpty([string]$driver.DriverVersion)){
   try{$property=Get-PnpDeviceProperty -InstanceId $device.InstanceId -KeyName 'DEVPKEY_Device_ProblemCode' -ErrorAction Stop;if($null -eq $property -or -not $property.PSObject.Properties['Data']){throw '原生屬性未回傳資料物件'};$problemCode=$property.Data}catch{$metadataError+='ProblemCode: '+$_.Exception.Message+'; '}
   try{$property=Get-PnpDeviceProperty -InstanceId $device.InstanceId -KeyName 'DEVPKEY_Device_DriverInfPath' -ErrorAction Stop;if($null -eq $property){throw '原生屬性未回傳資料物件'};if($property.PSObject.Properties['Data']){$driverInfPath=$property.Data}elseif([string]$property.Type -eq 'Empty'){$driverInfPath=''}else{throw '原生屬性未回傳資料物件'}}catch{$metadataError+='DriverInfPath: '+$_.Exception.Message+'; '}
  }
  $ids=@($ids|Where-Object {$_}|Select-Object -Unique)
  [pscustomobject]@{InstanceId=$device.InstanceId;Name=$device.FriendlyName;Class=$device.Class;HardwareIds=$ids;HardwareIdsReadError=$readError;Status=$device.Status;Present=$true;ProblemCode=$problemCode;DriverInfPath=$driverInfPath;DriverInfName=[string]$driver.InfName;DriverMetadataReadError=$metadataError;DriverSignatureKnown=$signatureKnown;DriverSigner=[string]$driver.Signer;DriverProvider=[string]$driver.DriverProviderName;DriverVersion=[string]$driver.DriverVersion;DriverSigned=[bool]$driver.IsSigned}
 }
}
function Get-SetupDriverPnpTool {
 return Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::System)) 'pnputil.exe'
}
function Get-SetupDriverExtensionXmlNodes {
 param([Parameter(Mandatory=$true)][Xml.XmlDocument]$Inventory)
 $root=$Inventory.DocumentElement
 if(-not $root -or $root.NamespaceURI -or $Inventory.DocumentType){throw '原生延伸驅動盤點不是預期XML。'}
 $child=switch -CaseSensitive ($root.Name){'PnpUtil'{'Driver'} 'pnputil'{'driver'} default{throw '原生延伸驅動盤點不是預期XML。'}}
 $drivers=@($root.SelectNodes('*'))
 foreach($driver in $drivers){
  if($driver.Name -cne $child -or $driver.NamespaceURI){throw '原生延伸驅動XML子結構不符。'}
  foreach($field in @('OriginalName','ClassGuid')){if(@($driver.SelectNodes($field)).Count -ne 1){throw '原生延伸驅動XML必要欄位缺少或重複。'}}
  $original=[string]$driver.OriginalName;$class=[guid]::Empty
  if($original -notmatch '^[a-zA-Z0-9_ .()-]+\.inf$' -or $original.StartsWith('..') -or -not [guid]::TryParse([string]$driver.ClassGuid,[ref]$class)){throw '原生延伸驅動XML的INF檔名或ClassGuid無效。'}
  if($class -eq [guid]'{e2f84ce7-8efa-411c-aa69-97454ca4cb57}'){
   foreach($field in @('ProviderName','ExtensionId','DriverVersion')){if(@($driver.SelectNodes($field)).Count -ne 1 -or [string]::IsNullOrWhiteSpace([string]$driver.$field)){throw '原生延伸驅動XML必要欄位缺少或重複。'}}
   $id=[guid]::Empty;$date=[datetime]::MinValue;$version=$null
   $parts=[regex]::Match([string]$driver.DriverVersion,'^(\d{2}/\d{2}/\d{4})\s+(\d+\.\d+\.\d+\.\d+)$')
   if(-not [guid]::TryParse([string]$driver.ExtensionId,[ref]$id) -or -not $parts.Success -or -not [datetime]::TryParseExact($parts.Groups[1].Value,'MM/dd/yyyy',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$date) -or -not [version]::TryParse($parts.Groups[2].Value,[ref]$version)){throw '原生延伸驅動XML版本、日期或ExtensionId無效。'}
   if($driver.GetAttribute('DriverName') -notmatch '^[a-zA-Z0-9_ .()-]+\.inf$' -or @($driver.SelectNodes('Devices')).Count -gt 1){throw '原生延伸驅動XML發布名稱或關聯結構無效。'}
   foreach($device in @($driver.SelectNodes('Devices/*'))){if($device.Name -cne 'Device' -or $device.NamespaceURI -or -not $device.GetAttribute('InstanceId')){throw '原生延伸驅動XML裝置關聯無效。'}}
  }
 }
 return $drivers
}
function Get-SetupDriverExtensionInventory {
 $output=& (Get-SetupDriverPnpTool) /enum-drivers /devices /format xml 2>&1
 if($LASTEXITCODE -ne 0){throw ('原生延伸驅動XML盤點失敗：'+$LASTEXITCODE+'；不能以僅存在DriverStore當作已套用。')}
 $settings=New-Object Xml.XmlReaderSettings;$settings.DtdProcessing=[Xml.DtdProcessing]::Prohibit;$settings.XmlResolver=$null;$settings.MaxCharactersInDocument=52428800
 $reader=[Xml.XmlReader]::Create([IO.StringReader]::new(($output -join "`n")),$settings)
 try{$document=New-Object Xml.XmlDocument;$document.XmlResolver=$null;$document.Load($reader)}finally{$reader.Dispose()}
 $null=Get-SetupDriverExtensionXmlNodes -Inventory $document
 return $document
}
function Get-SetupDriverExtensionReadback {
 param([Parameter(Mandatory=$true)]$Target,[object[]]$Devices=@(),[Parameter(Mandatory=$true)][Xml.XmlDocument]$Inventory,[int]$Build)
 $matches=@($Devices|Where-Object {$ids=@($_.HardwareIds);@($Target.HardwareIds|Where-Object {$_ -in $ids}).Count -gt 0})
 if($Build -lt $Target.MinimumBuild -or $Target.Architecture -ne 'amd64'){return [pscustomobject]@{InfPath=$Target.InfPath;Status='NotApplicable';Association='None';InstanceId='';TargetVersion=$Target.DriverVersion}}
 if(-not $matches){return [pscustomobject]@{InfPath=$Target.InfPath;Status='Absent';Association='None';InstanceId='';TargetVersion=$Target.DriverVersion}}
 $lineage=@((Get-SetupDriverExtensionXmlNodes -Inventory $Inventory)|Where-Object {[string]$_.ClassGuid -ieq '{e2f84ce7-8efa-411c-aa69-97454ca4cb57}' -and [string]$_.ExtensionId -ieq $Target.ExtensionId -and [string]$_.OriginalName -ieq [IO.Path]::GetFileName($Target.InfPath)})
 $candidates=@($lineage|Where-Object {[string]$_.ProviderName -eq $Target.Provider -or [string]$_.ProviderName -in @($Target.ProviderAliases)})
 $targetDate=[datetime]::MinValue
 if(-not [datetime]::TryParseExact([string]$Target.DriverDate,'MM/dd/yyyy',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$targetDate)){throw '延伸驅動目標缺少可信DriverVer日期。'}
 foreach($device in $matches){
  $active=@(foreach($candidate in $candidates){
   $associated=@($candidate.SelectNodes('Devices/Device')|Where-Object {$_.GetAttribute('InstanceId') -ieq $device.InstanceId})
   $match=[regex]::Match([string]$candidate.DriverVersion,'^(\d{2}/\d{2}/\d{4})\s+(\d+\.\d+\.\d+\.\d+)$')
   $date=[datetime]::MinValue;$version=$null
   if($associated.Count -and $match.Success -and [datetime]::TryParseExact($match.Groups[1].Value,'MM/dd/yyyy',[Globalization.CultureInfo]::InvariantCulture,[Globalization.DateTimeStyles]::None,[ref]$date) -and [version]::TryParse($match.Groups[2].Value,[ref]$version)){[pscustomobject]@{Date=$date;Version=$version;PublishedName=$candidate.GetAttribute('DriverName')}}
  })
  $best=@($active|Sort-Object -Property Date,Version -Descending|Select-Object -First 1)
  $status='Unverified';$association='None';$current='';$reason='沒有可信且已關聯的延伸驅動套件';$canInstall=($lineage.Count -eq 0)
  if($device.Status -ne 'OK' -or $device.HardwareIdsReadError -or ($device.PSObject.Properties['DriverSigned'] -and -not $device.DriverSigned)){$reason='所綁裝置異常、識別不可讀或簽章未確認';$canInstall=$false}
  elseif($best.Count){
   $association='Active';$current=$best[0].Version.ToString();$desired=[version]$Target.DriverVersion
   if($best[0].Date -gt $targetDate -or ($best[0].Date -eq $targetDate -and $best[0].Version -gt $desired)){$status='NewerInstalled';$reason='同ExtensionId較新DriverVer已關聯，保留原生排名'}
   elseif($best[0].Date -eq $targetDate -and $best[0].Version -eq $desired){$status='Current';$reason='已核版本精確關聯本輪裝置'}
   else{$status='UpdateRequired';$reason='目前已關聯的延伸DriverVer早於已核目標';$canInstall=$true}
  }elseif($candidates.Count){$status='Staged';$association='Staged';$reason='套件只在DriverStore，未關聯本輪裝置';$canInstall=$true}
  [pscustomobject]@{InfPath=$Target.InfPath;InstanceId=$device.InstanceId;Status=$status;Association=$association;CurrentVersion=$current;TargetVersion=$Target.DriverVersion;ExtensionId=$Target.ExtensionId;CanInstall=$canInstall;Reason=$reason}
 }
}
function Invoke-SetupDriverInfInstall {
 param([Parameter(Mandatory=$true)][string]$InfPath,[Parameter(Mandatory=$true)][string]$LogPath,[switch]$StageOnly)
 $arguments=@('/add-driver',$InfPath);if(-not $StageOnly){$arguments+='/install'}
 $lease=$null
 if($script:SetupDriverExtractionLeases){foreach($key in @($script:SetupDriverExtractionLeases.Keys)){if([IO.Path]::GetFullPath($InfPath).StartsWith($key.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)){$lease=$script:SetupDriverExtractionLeases[$key];$lease.NativeActive=$true;break}}}
 $output=& (Get-SetupDriverPnpTool) @arguments 2>&1
 $code=$LASTEXITCODE
 if($lease){$lease.NativeActive=$false}
 $output|Out-File -LiteralPath $LogPath -Append -Encoding utf8
 [pscustomobject]@{ExitCode=$code}
}
function Invoke-SetupDriverPnpRescan {
 $output=& (Get-SetupDriverPnpTool) /scan-devices 2>&1
 [pscustomobject]@{ExitCode=$LASTEXITCODE;Output=@($output)}
}
function Get-SetupDriverLiveDriverProperty {
 param([Parameter(Mandatory=$true)][string]$InstanceId)
 try{
  $version=(Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName 'DEVPKEY_Device_DriverVersion' -ErrorAction Stop).Data
  $provider=(Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName 'DEVPKEY_Device_DriverProvider' -ErrorAction Stop).Data
  if([string]::IsNullOrWhiteSpace([string]$version) -or [string]::IsNullOrWhiteSpace([string]$provider)){return $null}
  $infPath=$null
  try{$infPath=[string](Get-PnpDeviceProperty -InstanceId $InstanceId -KeyName 'DEVPKEY_Device_DriverInfPath' -ErrorAction Stop).Data}catch{$infPath=$null}
  return [pscustomobject]@{DriverVersion=[string]$version;DriverProvider=[string]$provider;InfPath=$infPath}
 }catch{return $null}
}
function Get-SetupDriverEnumDriversXmlText {
 $output=& (Get-SetupDriverPnpTool) /enum-drivers /devices /format xml 2>&1
 if($LASTEXITCODE -ne 0){throw ('原生驅動盤點失敗：'+$LASTEXITCODE)}
 return ($output -join "`n")
}
function Get-SetupDriverPublishedSigner {
 param([Parameter(Mandatory=$true)][string]$PublishedName)
 try{
  $settings=New-Object Xml.XmlReaderSettings;$settings.DtdProcessing=[Xml.DtdProcessing]::Prohibit;$settings.XmlResolver=$null
  $reader=[Xml.XmlReader]::Create([IO.StringReader]::new([string](Get-SetupDriverEnumDriversXmlText)),$settings)
  try{$document=New-Object Xml.XmlDocument;$document.XmlResolver=$null;$document.Load($reader)}finally{$reader.Dispose()}
  $nodes=@($document.DocumentElement.SelectNodes('*')|Where-Object {$_.GetAttribute('DriverName') -ieq $PublishedName})
  if($nodes.Count -ne 1){return $null}
  $signer=@($nodes[0].SelectNodes('SignerName'))
  if($signer.Count -ne 1){return $null}
  return [string]$signer[0].InnerText
 }catch{return $null}
}
function Get-SetupDriverLiveOverlay {
 # 以 DEVPKEY 即時屬性取代盤點列的版本與供應商；讀不到即時屬性時回傳 $null，由呼叫端沿用原盤點列。
 param([Parameter(Mandatory=$true)]$Device)
 $live=Get-SetupDriverLiveDriverProperty -InstanceId ([string]$Device.InstanceId)
 if(-not $live){return $null}
 $device=$Device.PSObject.Copy();$device.DriverVersion=[string]$live.DriverVersion;$device.DriverProvider=[string]$live.DriverProvider
 $bound=$true
 # CIM 的簽章欄位在新列出現前為空；此時改以 pnputil 的簽署者名稱判定，且只接受既有 CAT 規則的發行者。
 if($device.PSObject.Properties['DriverSignatureKnown'] -and -not $device.DriverSignatureKnown){
  $bound=$false
  if($live.InfPath){
   $signer=Get-SetupDriverPublishedSigner -PublishedName ([string]$live.InfPath)
   $device.DriverSigned=($signer -ieq 'Microsoft Windows Hardware Compatibility Publisher')
   $bound=-not [string]::IsNullOrEmpty([string]$signer)
   # Windows 內建驅動（INF 不是 oemNN.inf）不在 pnputil /enum-drivers 清單內；供應商為 Microsoft 時視為已由系統簽章，
   # 讓計畫走既有的「原廠目標取代通用驅動」安裝路徑，安裝後仍以 pnputil 簽署者嚴格讀回。
   if(-not $bound -and [string]$live.InfPath -notmatch '^oem\d+\.inf$' -and [string]$live.DriverProvider -ceq 'Microsoft'){$device.DriverSigned=$true;$bound=$true}
  }
 }
 Add-Member -InputObject $device -NotePropertyName LiveBound -NotePropertyValue $bound -Force
 return $device
}
function Get-SetupDriverLiveDevices {
 param([Parameter(Mandatory=$true)]$Target,[string[]]$InstanceId=@(),[switch]$UnsignedUnknown)
 @(Get-SetupDriverDeviceInventory -Targets @($Target)|ForEach-Object{
  $device=$_
  $wanted=($device.InstanceId -in $InstanceId) -or ($UnsignedUnknown -and $device.PSObject.Properties['DriverSignatureKnown'] -and -not $device.DriverSignatureKnown)
  if($wanted){$overlay=Get-SetupDriverLiveOverlay -Device $device;if($overlay){$device=$overlay}}
  $device
 })
}
function Get-SetupDriverSettledReadback {
 param([Parameter(Mandatory=$true)]$Target,[Parameter(Mandatory=$true)][object[]]$Plans,[bool]$Poll=$true,[int]$TimeoutSeconds=150,[int]$IntervalSeconds=5)
 $required=@($Plans|Where-Object Status -eq 'UpdateRequired')
 $read={
  $devices=@(Get-SetupDriverLiveDevices -Target $Target -InstanceId @($required|ForEach-Object InstanceId))
  @($required|ForEach-Object{Get-SetupDriverReadback -Plan $_ -Devices $devices})
 }
 $readbacks=@(& $read);$waited=0
 if($Poll -and @($readbacks|Where-Object Status -eq 'Unverified').Count){
  $null=Invoke-SetupDriverPnpRescan
  # 等待額度由同一程序內所有目標共用；NUC 實測 Win32_PnPSignedDriver 新列需 60 秒以上才出現。
  if($null -eq $script:SetupDriverReadbackWaited){$script:SetupDriverReadbackWaited=0}
  while(@($readbacks|Where-Object Status -eq 'Unverified').Count -and $script:SetupDriverReadbackWaited -lt $TimeoutSeconds){Start-Sleep -Seconds $IntervalSeconds;$waited+=$IntervalSeconds;$script:SetupDriverReadbackWaited+=$IntervalSeconds;$readbacks=@(& $read)}
 }
 foreach($readback in $readbacks){if($waited -gt 0 -and $readback.Status -eq 'Unverified'){$readback.Reason=([string]$readback.Reason+'；安裝後已等待 '+$waited+' 秒仍未綁定')}}
 return $readbacks
}
function Get-SetupDriverSettledPlan {
 # 同一套件剛安裝過驅動後，子元件由父驅動帶入而自動綁定：計畫階段先以 DEVPKEY 與 pnputil 簽署者取代尚未出現的 CIM 列，
 # 仍無法確認者才在共用額度內重新掃描並重新計畫；簽署者不符既有規則者不等待、不放寬。
 param([Parameter(Mandatory=$true)]$Target,[int]$Build,[string]$Architecture,[switch]$RequiredPresent,[switch]$Settle,[int]$TimeoutSeconds=150,[int]$IntervalSeconds=5)
 $read={
  $devices=@(Get-SetupDriverLiveDevices -Target $Target -UnsignedUnknown:$Settle)
  [pscustomobject]@{Devices=$devices;Plans=@(Get-SetupDriverTargetPlan -Target $Target -Devices $devices -Build $Build -Architecture $Architecture)}
 }
 $pending={
  param($State)
  @($State.Plans|Where-Object {
   if($_.Status -eq 'Absent'){return [bool]$RequiredPresent}
   if($_.Status -ne 'Unverified' -or -not $_.InstanceId){return $false}
   $id=[string]$_.InstanceId
   $device=@($State.Devices|Where-Object {[string]$_.InstanceId -ceq $id})|Select-Object -First 1
   if(-not $device -or -not $device.PSObject.Properties['DriverSignatureKnown'] -or $device.DriverSignatureKnown){return $false}
   return -not ($device.PSObject.Properties['LiveBound'] -and $device.LiveBound)
  })
 }
 $state=& $read;$waited=0;$exhausted=$false
 if($Settle -and @(& $pending $state).Count){
  $null=Invoke-SetupDriverPnpRescan
  if($null -eq $script:SetupDriverReadbackWaited){$script:SetupDriverReadbackWaited=0}
  if($script:SetupDriverReadbackWaited -ge $TimeoutSeconds){$exhausted=$true}
  while(@(& $pending $state).Count -and $script:SetupDriverReadbackWaited -lt $TimeoutSeconds){Start-Sleep -Seconds $IntervalSeconds;$waited+=$IntervalSeconds;$script:SetupDriverReadbackWaited+=$IntervalSeconds;$state=& $read}
 }
 $stillPending=@(& $pending $state)
 foreach($plan in @($state.Plans)){
  $waiting=($Settle -and ($stillPending|Where-Object {[object]::ReferenceEquals($_,$plan)}))
  if($RequiredPresent -and $plan.Status -eq 'Absent'){$plan.Status='Unverified';$plan.Reason='必需子元件尚未枚舉，需續跑核實'}
  if($waiting){
   if($waited -gt 0){$plan.Reason=([string]$plan.Reason+'；安裝後已等待 '+$waited+' 秒仍未綁定')}
   elseif($exhausted){$plan.Reason=([string]$plan.Reason+'；共用等待額度已用盡，未再等待')}
  }
 }
 return @($state.Plans)
}
function Invoke-SetupDriverTarget {
 param([Parameter(Mandatory=$true)]$Target,[Parameter(Mandatory=$true)][string]$Root,[int]$Build,[string]$Architecture,[string]$LogPath,[switch]$RequiredPresent,[switch]$SettleAfterInstall)
 $null=Assert-SetupDriverTargetIntegrity -Target $Target -Root $Root
 $namingOnly=[bool]($Target.PSObject.Properties['NamingOnly'] -and $Target.NamingOnly -eq $true)
 $plans=@(Get-SetupDriverSettledPlan -Target $Target -Build $Build -Architecture $Architecture -RequiredPresent:($RequiredPresent -and -not $namingOnly) -Settle:($SettleAfterInstall -and -not $namingOnly))
 if($Target.PSObject.Properties['NamingOnly'] -and $Target.NamingOnly -eq $true){
  foreach($plan in $plans){if($plan.Status -notin @('Absent','NotApplicable')){$plan.Status='NotApplicable';$plan.Reason='宣告式命名INF不安裝；由最終核對確認同硬體ID的綁定目標'}}
  return [pscustomobject]@{Results=@($plans);RebootRequired=$false;Failures=@()}
 }
 $failures=@();$reboot=$false;$results=@();$installed=$false
 if(@($plans|Where-Object Status -eq 'UpdateRequired').Count){
  $native=Invoke-SetupDriverInfInstall -InfPath (Join-Path $Root $Target.InfPath) -LogPath $LogPath
  if($native.ExitCode -eq 3010){$reboot=$true}
  elseif($native.ExitCode -notin @(0,259)){$failures+=($Target.InfPath+': '+$native.ExitCode)}
  $installed=($native.ExitCode -in @(0,259,3010))
  $readbacks=@(Get-SetupDriverSettledReadback -Target $Target -Plans $plans -Poll ($native.ExitCode -in @(0,259,3010)))
  $index=0
  foreach($plan in $plans){
   if($plan.Status -eq 'UpdateRequired'){
    $result=$readbacks[$index];$index++
    if($native.ExitCode -notin @(0,259,3010)){$readbackNote='；讀回：'+$result.Status+'（'+$result.Reason+'）';$result.Status='InstallFailed';$result.Reason='原生安裝失敗，退出碼 '+$native.ExitCode+$readbackNote}
    $results+=$result
    if($result.Status -eq 'Unverified'){$failures+=($Target.InfPath+': 安裝後版本尚未核實')}
   }
   else{$results+=$plan}
  }
 }else{$results=$plans}
 foreach($result in $results){if($result.Status -eq 'Unverified' -and -not $failures){$failures+=($Target.InfPath+': '+$result.Reason)}}
 [pscustomobject]@{Results=@($results);RebootRequired=$reboot;Failures=@($failures);Installed=$installed}
}
function Invoke-SetupDriverExtensionTarget {
 param([Parameter(Mandatory=$true)]$Target,[Parameter(Mandatory=$true)][string]$Root,[int]$Build,[string]$LogPath)
 $null=Assert-SetupDriverTargetIntegrity -Target $Target -Root $Root
 $devices=@(Get-SetupDriverDeviceInventory -Targets @($Target))
 $match=@($devices|Where-Object {$ids=@($_.HardwareIds);@($Target.HardwareIds|Where-Object {$_ -in $ids}).Count -gt 0})
 $xml=if($match.Count){Get-SetupDriverExtensionInventory}else{[xml]'<pnputil />'}
 $results=@(Get-SetupDriverExtensionReadback -Target $Target -Devices $devices -Inventory $xml -Build $Build)
 $failures=@();$reboot=$false
 if(@($results|Where-Object CanInstall -eq $true).Count){
  Write-Host ('安裝相符延伸INF：'+$Target.InfPath+'；保留Windows原生排名')
  $native=Invoke-SetupDriverInfInstall -InfPath (Join-Path $Root $Target.InfPath) -LogPath $LogPath
  if($native.ExitCode -eq 3010){$reboot=$true}elseif($native.ExitCode -notin @(0,259)){$failures+=($Target.InfPath+': '+$native.ExitCode)}
  $devices=@(Get-SetupDriverDeviceInventory -Targets @($Target));$xml=Get-SetupDriverExtensionInventory
  $results=@(Get-SetupDriverExtensionReadback -Target $Target -Devices $devices -Inventory $xml -Build $Build)
  foreach($result in $results){if($result.Status -eq 'Current' -and $failures.Count -eq 0){$result.Status='Updated'}}
 }
 foreach($result in $results){if($result.Status -notin @('Current','Updated','NewerInstalled','Absent','NotApplicable')){$failures+=($Target.InfPath+': '+$result.Status+' / '+$result.Reason)}}
 [pscustomobject]@{Results=@($results);Failures=@($failures);RebootRequired=$reboot}
}
function Get-SetupDriverCacheParent {
 return (Join-Path ([Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)) 'windows_setup_driver_cache')
}
function Register-SetupDriverExtractionLease {
 param([Parameter(Mandatory=$true)][string]$Path)
 $full=[IO.Path]::GetFullPath($Path);$parent=[IO.Path]::GetFullPath((Get-SetupDriverCacheParent))
 if([IO.Path]::GetDirectoryName($full) -cne $parent -or [IO.Path]::GetFileName($full) -cnotmatch '^[a-f0-9]{32}$'){throw '解壓租約不是固定快取下的本輪 GUID。'}
 Assert-SetupUpdateProtectedPath -Path $parent -Directory
 Assert-SetupUpdateProtectedPath -Path $full -Directory
 if(-not $script:SetupDriverExtractionLeases){$script:SetupDriverExtractionLeases=@{}}
 if($script:SetupDriverExtractionLeases.ContainsKey($full)){throw '解壓租約重複。'}
 $script:SetupDriverExtractionLeases[$full]=[pscustomobject]@{NativeActive=$false;Token=[guid]::NewGuid().ToString('N')}
}
function Assert-SetupDriverExtractionChildAcl {
 # Children inherit from the protected lease root; they are accepted only when no non-trusted rule exists.
 param([Parameter(Mandatory=$true)]$Acl,[switch]$Directory)
 if($Acl.AreAccessRulesProtected){Assert-SetupUpdateAcl -Acl $Acl -Directory:$Directory;return}
 $trusted=@('S-1-5-18','S-1-5-32-544')
 if($Acl.GetOwner([Security.Principal.SecurityIdentifier]).Value -notin $trusted){throw 'SYSTEM更新路徑擁有者不可信，保留原資料並拒絕接管。'}
 foreach($rule in @($Acl.GetAccessRules($true,$true,[Security.Principal.SecurityIdentifier]))){
  if($rule.AccessControlType -ne 'Allow' -or $rule.IdentityReference.Value -notin $trusted){throw '驅動解壓子項目ACL含非預期存取規則，保留資料。'}
 }
}
function Remove-SetupDriverExtractionRoot {
 param([Parameter(Mandatory=$true)][string]$Path)
 $full=[IO.Path]::GetFullPath($Path);$parent=[IO.Path]::GetFullPath((Get-SetupDriverCacheParent))
 if([IO.Path]::GetDirectoryName($full) -cne $parent -or [IO.Path]::GetFileName($full) -cnotmatch '^[a-f0-9]{32}$'){return $false}
 if(-not $script:SetupDriverExtractionLeases -or -not $script:SetupDriverExtractionLeases.ContainsKey($full) -or $script:SetupDriverExtractionLeases[$full].NativeActive){return $false}
 Assert-SetupUpdateAncestors -CommonDataRoot ([IO.Path]::GetDirectoryName($parent))
 Assert-SetupUpdateProtectedPath -Path $parent -Directory
 Assert-SetupUpdateProtectedPath -Path $full -Directory
 $directories=[Collections.Generic.Stack[string]]::new();$directories.Push($full)
 while($directories.Count){
  foreach($item in @(Get-ChildItem -LiteralPath $directories.Pop() -Force -ErrorAction Stop)){
   if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw '解壓清理拒絕重新解析點；保留資料。'}
   Assert-SetupDriverExtractionChildAcl -Acl (Get-Acl -LiteralPath $item.FullName -ErrorAction Stop) -Directory:$item.PSIsContainer
   if($item.PSIsContainer){$directories.Push($item.FullName)}
  }
 }
 Remove-Item -LiteralPath $full -Recurse -Force -ErrorAction Stop
 $script:SetupDriverExtractionLeases.Remove($full)
 return $true
}
function New-SetupDriverExtractionRoot {
 $common=[Environment]::GetFolderPath([Environment+SpecialFolder]::CommonApplicationData)
 Assert-SetupUpdateAncestors -CommonDataRoot $common
 $parent=Get-SetupDriverCacheParent
 New-SetupUpdateProtectedDirectory -Path $parent
 $stage=Join-Path $parent ([guid]::NewGuid().ToString('N'))
 New-SetupUpdateProtectedDirectory -Path $stage
 Register-SetupDriverExtractionLease -Path $stage
 return $stage
}
function Assert-SetupDriverPayloadFiles {
 param([Parameter(Mandatory=$true)]$Entry,[Parameter(Mandatory=$true)][string]$Root)
 $base=[IO.Path]::GetFullPath($Root).TrimEnd('\')+'\'
 $files=@($Entry.Files)
 if(-not $files.Count -or @($files.Path|Select-Object -Unique).Count -ne $files.Count){throw '版本2必須提供不重複的完整 payload hash 清單。'}
 foreach($item in @(Get-ChildItem -LiteralPath $Root -Recurse -Force -ErrorAction Stop)){if($item.Attributes -band [IO.FileAttributes]::ReparsePoint){throw 'payload 不可包含重新解析點。'}}
 $actual=@(Get-ChildItem -LiteralPath $Root -File -Recurse -Force -ErrorAction Stop)
 if($actual.Count -ne $files.Count){throw '展開 payload 數量與釘選清單不符。'}
 foreach($file in $files){
  if(-not $file.Path -or [IO.Path]::IsPathRooted($file.Path) -or $file.Path -match '(^|[\\/])\.\.([\\/]|$)' -or $file.SHA256 -notmatch '^[a-fA-F0-9]{64}$'){throw 'payload 路徑或 SHA256 不合法。'}
  $path=[IO.Path]::GetFullPath((Join-Path $base $file.Path))
  if(-not $path.StartsWith($base,[StringComparison]::OrdinalIgnoreCase) -or (Get-FileHash -LiteralPath $path -Algorithm SHA256 -ErrorAction Stop).Hash -ne $file.SHA256){throw ('payload SHA256 不符：'+$file.Path)}
 }
}
function Test-SetupDriverScopeAbsent {
 param($Entry,[object[]]$Devices,[int]$Build)
 if(-not $Entry.ScopeTarget){return $false}
 $scope=@($Entry.Drivers|Where-Object Id -CEQ $Entry.ScopeTarget)
 if($scope.Count -ne 1){throw '驅動包 ScopeTarget 不是唯一已宣告目標。'}
 $plans=@(Get-SetupDriverTargetPlan -Target $scope[0] -Devices $Devices -Build $Build -Architecture amd64)
 return (@($plans|Where-Object Status -notin @('Absent','NotApplicable')).Count -eq 0)
}
function New-SetupDriverScopeSkippedResult {
 param($Target)
 Write-Host ($Target.InfPath+'：NotApplicable；限定的父硬體未枚舉或OS不適用')
 [pscustomobject]@{InfPath=$Target.InfPath;InstanceId='';Status='NotApplicable';Reason='限定的父硬體未枚舉或OS不適用，未處理此包';CurrentVersion='';TargetVersion=$Target.DriverVersion}
}
function Invoke-SetupOfficialDriverPackage {
 param([Parameter(Mandatory=$true)]$Entry,[Parameter(Mandatory=$true)][string]$Archive,[int]$Build,[string]$LogPath)
 if((Get-FileHash -LiteralPath $Archive -Algorithm SHA256 -ErrorAction Stop).Hash -ne $Entry.SHA256){throw '官方驅動封存檔 SHA256 不符。'}
 if($Entry.ScopeTarget -and (Test-SetupDriverScopeAbsent -Entry $Entry -Devices @(Get-SetupDriverDeviceInventory -Targets @($Entry.Drivers)) -Build $Build)){
  return [pscustomobject]@{PackageId=$Entry.Id;Results=@($Entry.Drivers|ForEach-Object {New-SetupDriverScopeSkippedResult -Target $_});Failures=@();RebootRequired=$false;ExtractionRoot=''}
 }
 $stage=New-SetupDriverExtractionRoot
 try{
 Expand-DriverArchive -Archive $Archive -Destination $stage
 Assert-SetupDriverPayloadFiles -Entry $Entry -Root $stage
 $results=@();$failures=@();$reboot=$false;$packageInstalled=$false
 foreach($target in @($Entry.Drivers)+@($Entry.Extensions)) {if($target){$null=Assert-SetupDriverTargetIntegrity -Target $target -Root $stage}}
 foreach($target in @($Entry.Drivers|Where-Object {-not $_.ParentTarget})){
  $children=@($Entry.Drivers|Where-Object {$_.ParentTarget -and $_.ParentTarget -ceq $target.Id})
  $parentAvailable=$false
  if($children.Count){$parentPlan=@(Get-SetupDriverTargetPlan -Target $target -Devices @(Get-SetupDriverDeviceInventory -Targets @($target)) -Build $Build -Architecture amd64);$parentAvailable=@($parentPlan|Where-Object Status -in @('UpdateRequired','Current','NewerInstalled')).Count -gt 0}
  $dependencyFailed=$false
  if($parentAvailable){foreach($child in $children){
   if($Build -lt $child.MinimumBuild -or $child.Architecture -ne 'amd64'){$failures+=($child.InfPath+': 必需元件不適用目前OS');$dependencyFailed=$true;continue}
   $native=Invoke-SetupDriverInfInstall -InfPath (Join-Path $stage $child.InfPath) -LogPath $LogPath -StageOnly
   if($native.ExitCode -eq 3010){$reboot=$true}elseif($native.ExitCode -notin @(0,259)){$failures+=($child.InfPath+': 子元件預先加入失敗 '+$native.ExitCode);$dependencyFailed=$true}
  }}
  if($dependencyFailed){$results+=[pscustomobject]@{InfPath=$target.InfPath;Status='Unverified';Reason='必需元件預先加入失敗，未更新父裝置';TargetVersion=$target.DriverVersion};continue}
  $outcome=Invoke-SetupDriverTarget -Target $target -Root $stage -Build $Build -Architecture 'amd64' -LogPath $LogPath -SettleAfterInstall:$packageInstalled
  $results+=@($outcome.Results);$failures+=@($outcome.Failures);$reboot=$reboot -or $outcome.RebootRequired;$packageInstalled=$packageInstalled -or [bool]$outcome.Installed
  if($children.Count -and $parentAvailable){$scan=Invoke-SetupDriverPnpRescan;if($scan.ExitCode -ne 0){$failures+=('子元件重新枚舉失敗：'+$scan.ExitCode)}}
  foreach($child in $children){
   if($parentAvailable){$childOutcome=Invoke-SetupDriverTarget -Target $child -Root $stage -Build $Build -Architecture amd64 -LogPath $LogPath -RequiredPresent -SettleAfterInstall:$packageInstalled;$results+=@($childOutcome.Results);$failures+=@($childOutcome.Failures);$reboot=$reboot -or $childOutcome.RebootRequired;$packageInstalled=$packageInstalled -or [bool]$childOutcome.Installed}
   else{$results+=@(Get-SetupDriverTargetPlan -Target $child -Devices @() -Build $Build -Architecture amd64)}
  }
 }
 foreach($extension in @($Entry.Extensions|Where-Object {$_})){
  try{$outcome=Invoke-SetupDriverExtensionTarget -Target $extension -Root $stage -Build $Build -LogPath $LogPath;$results+=@($outcome.Results);$failures+=@($outcome.Failures);$reboot=$reboot -or $outcome.RebootRequired}
  catch{$results+=[pscustomobject]@{InfPath=$extension.InfPath;Status='Unverified';Association='Unknown';Reason=$_.Exception.Message};$failures+=($extension.InfPath+': '+$_.Exception.Message)}
 }
 [pscustomobject]@{PackageId=$Entry.Id;Results=@($results);Failures=@($failures);RebootRequired=$reboot;ExtractionRoot=$stage}
 }finally{try{$null=Remove-SetupDriverExtractionRoot -Path $stage}catch{Write-Warning ('驅動暫存未清理：'+$_.Exception.Message)}}
}
