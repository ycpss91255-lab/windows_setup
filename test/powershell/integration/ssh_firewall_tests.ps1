#Requires -Version 5.1
$ErrorActionPreference='Stop'
$root=[IO.Path]::GetFullPath((Join-Path $PSScriptRoot '../../..'))
function Assert([bool]$Condition,[string]$Message){Write-Host ('@@ASSERT@@'+(@{Name=$Message;Passed=$Condition}|ConvertTo-Json -Compress));if(-not $Condition){throw $Message}}
$helper=Join-Path $root 'modules/ssh/ssh_firewall.ps1';if(Test-Path $helper){. $helper}
function Get-NetFirewallRule {param($Name);if(-not $script:missing){$script:rule}}
function Get-NetFirewallAddressFilter {param([Parameter(ValueFromPipeline=$true)]$InputObject);process{[pscustomobject]@{RemoteAddress=$script:addresses}}}
function Get-NetFirewallPortFilter {param([Parameter(ValueFromPipeline=$true)]$InputObject);process{[pscustomobject]@{Protocol=$script:protocol;LocalPort=$script:ports}}}
function Add-Check {param($Name,$Passed,$Detail);$script:verified=[bool]$Passed;$script:verifiedDetail=[string]$Detail}
$source=[IO.File]::ReadAllText((Join-Path $root 'core/verification_library.ps1'))
$begin=$source.IndexOf('$scope=@(Get-NetFirewallRule')
if($begin -lt 0){$begin=$source.IndexOf('$sshFirewall=Get-SetupSSHFirewallStatus')}
$end=$source.IndexOf("foreach(`$setting",$begin)
$verify=$source.Substring($begin,$end-$begin)
foreach($kind in @('disabled','outbound','blocked','udp','wrong_port','extra_port','legacy_local_subnet','specific_cidr','mixed_scope','limited_profile','missing','valid','numeric_tcp')){
 $script:rule=[pscustomobject]@{Enabled='True';Direction='Inbound';Action='Allow';Profile='Any'};$script:addresses=@('Any');$script:protocol='TCP';$script:ports=@('22');$script:missing=$false
 switch($kind){
  disabled{$script:rule.Enabled='False'}
  outbound{$script:rule.Direction='Outbound'}
  blocked{$script:rule.Action='Block'}
  udp{$script:protocol='UDP'}
  wrong_port{$script:ports=@('2222')}
  extra_port{$script:ports=@('22','80')}
  legacy_local_subnet{$script:addresses=@('LocalSubnet')}
  specific_cidr{$script:addresses=@('192.0.2.0/24')}
  mixed_scope{$script:addresses=@('LocalSubnet','Any')}
  limited_profile{$script:rule.Profile='Private'}
  missing{$script:missing=$true}
  numeric_tcp{$script:protocol='6'}
 }
 $script:verified=$null
 . ([scriptblock]::Create($verify))
 Assert ($script:verified -eq ($kind -in @('valid','numeric_tcp'))) ('actual VerifyOnly SSH firewall contract: '+$kind)
 if($kind -eq 'legacy_local_subnet'){Assert ($script:verifiedDetail -match 'LocalSubnet' -and $script:verifiedDetail -match '尚未符合' -and $script:verifiedDetail -match 'Any') 'VerifyOnly explicitly reports legacy LocalSubnet scope as not meeting the Any contract'}
}
# Execute the actual installer firewall branch with fake network commands.
$installer=[IO.File]::ReadAllText((Join-Path $root 'modules/ssh/apply_ssh_settings.ps1'))
$begin=$installer.IndexOf("`$name='OpenSSH-Server-In-TCP'");$end=$installer.IndexOf('if((Get-Service',$begin)
$configure=$installer.Substring($begin,$end-$begin)
function Set-NetFirewallRule {param($Name,$Enabled,$Direction,$Action,$Profile,$RemoteAddress,$Protocol,$LocalPort);$script:operation='Set';$script:updated=$PSBoundParameters;$script:rule=[pscustomobject]@{Enabled=$Enabled;Direction=$Direction;Action=$Action;Profile=$Profile};$script:addresses=@($RemoteAddress);$script:protocol=$Protocol;$script:ports=@($LocalPort)}
function New-NetFirewallRule {param($Name,$DisplayName,$Enabled,$Direction,$Action,$Profile,$RemoteAddress,$Protocol,$LocalPort);$script:operation='New';$script:updated=$PSBoundParameters;$script:missing=$false;$script:rule=[pscustomobject]@{Enabled=$Enabled;Direction=$Direction;Action=$Action;Profile=$Profile};$script:addresses=@($RemoteAddress);$script:protocol=$Protocol;$script:ports=@($LocalPort)}
function Test-ConvergedSshRule {
 $u=$script:updated
 $u.Name -ceq 'OpenSSH-Server-In-TCP' -and $u.Protocol -eq 'TCP' -and $u.LocalPort -eq '22' -and $u.Enabled -eq 'True' -and $u.Direction -eq 'Inbound' -and $u.Action -eq 'Allow' -and $u.Profile -eq 'Any' -and $u.RemoteAddress -ceq 'Any' -and @($script:addresses).Count -eq 1 -and $script:addresses[0] -ceq 'Any' -and (Get-SetupSSHFirewallStatus).Passed
}
foreach($case in @('new','existing_local_subnet','existing_any','existing_wrong')){
 $script:missing=$false;$script:rule=[pscustomobject]@{Enabled='True';Direction='Inbound';Action='Allow';Profile='Any'};$script:protocol='TCP';$script:ports=@('22');$script:addresses=@('LocalSubnet');$script:updated=$null;$script:operation=$null
 switch($case){
  new{$script:missing=$true}
  existing_any{$script:addresses=@('Any')}
  existing_wrong{$script:rule=[pscustomobject]@{Enabled='False';Direction='Outbound';Action='Block';Profile='Private'};$script:protocol='UDP';$script:ports=@('80')}
 }
 . ([scriptblock]::Create($configure))
 Assert ($script:operation -ceq $(if($case -eq 'new'){'New'}else{'Set'})) ('installer creates missing rule or updates existing rule in place: '+$case)
 Assert (Test-ConvergedSshRule) ('installer converges rule to TCP/22 inbound allow Profile Any RemoteAddress Any: '+$case)
 $script:updated=$null;$script:operation=$null
 . ([scriptblock]::Create($configure))
 Assert ($script:operation -ceq 'Set' -and (Test-ConvergedSshRule)) ('installer rerun stays on RemoteAddress Any (idempotent): '+$case)
}
Assert (-not $installer.Contains('僅允許本機子網路')) 'installer success message no longer claims local-subnet-only SSH access'