#Requires -Version 5.1
#Requires -RunAsAdministrator
$ErrorActionPreference='Stop'
. (Join-Path $PSScriptRoot 'ssh_firewall.ps1')
& (Join-Path $PSScriptRoot 'initialize_ssh_client.ps1')
$capability=Get-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
if($capability.State -ne 'Installed'){
 Write-Host '正在安裝 OpenSSH Server；若元件尚未快取，需要連網下載。' -ForegroundColor Cyan
 $result=Add-WindowsCapability -Online -Name OpenSSH.Server~~~~0.0.1.0
 if($result.RestartNeeded){throw 'SSH 元件需要重新開機後才能繼續設定。'}
}
Set-Service sshd -StartupType Automatic
Start-Service sshd
$name='OpenSSH-Server-In-TCP'
if(Get-NetFirewallRule -Name $name -ErrorAction SilentlyContinue){Set-NetFirewallRule -Name $name -Protocol TCP -LocalPort 22 -Enabled True -Direction Inbound -Action Allow -Profile Any -RemoteAddress Any}
else{New-NetFirewallRule -Name $name -DisplayName 'OpenSSH Server (sshd)' -Enabled True -Direction Inbound -Protocol TCP -LocalPort 22 -Action Allow -Profile Any -RemoteAddress Any|Out-Null}
$sshFirewall=Get-SetupSSHFirewallStatus
if(-not $sshFirewall.Passed){throw $sshFirewall.Detail}
if((Get-Service sshd).Status -ne 'Running'){throw 'SSH 服務尚未正常啟動。'}
Write-Host 'SSH 已啟動、設為自動啟動；防火牆允許所有可路由到此電腦的來源連線 TCP 22（不限本機子網路）。' -ForegroundColor Green
Write-Host '注意：目前仍可用帳號密碼登入 SSH，請使用強密碼，並只在可信任或有其他防護的網路使用。' -ForegroundColor Yellow


& (Join-Path $PSScriptRoot 'apply_lan_ping_settings.ps1')
. (Join-Path $PSScriptRoot 'connection_info_library.ps1')
Invoke-SetupSshMdnsAndInfo -Mdns {& (Join-Path $PSScriptRoot 'apply_mdns_settings.ps1')} -Hosts {& (Join-Path $PSScriptRoot 'apply_hosts_sync.ps1')} -Info {Get-SetupSshConnectionInfo} -Write {param($line) Write-Host $line}
