& {
    $ErrorActionPreference = 'Stop'
    $step = '预检查'

    function Normalize-Mac {
        param([string]$Address)
        return ($Address -replace '[:-]', '').ToUpperInvariant()
    }

    function Wait-Adapter {
        param([guid]$Id, [string]$ExpectedMac = '')
        for ($i = 0; $i -lt 20; $i++) {
            $result = Get-NetAdapter -IncludeHidden | Where-Object { [guid]$_.InterfaceGuid -eq $Id } | Select-Object -First 1
            if ($result -and (-not $ExpectedMac -or (Normalize-Mac $result.MacAddress) -eq (Normalize-Mac $ExpectedMac))) {
                return $result
            }
            Start-Sleep -Milliseconds 500
        }
        if ($result) { return $result }
        throw '网卡重启后未能重新找到它，请检查驱动和设备状态。'
    }

    function Clear-IPv4Configuration {
        param([int]$Index)
        foreach ($store in 'PersistentStore', 'ActiveStore') {
            $routes = @(Get-NetRoute -PolicyStore $store | Where-Object {
                $_.InterfaceIndex -eq $Index -and $_.AddressFamily -eq 'IPv4' -and
                $_.DestinationPrefix -eq '0.0.0.0/0' -and $_.Protocol -in 'NetMgmt', 'Dhcp'
            })
            foreach ($route in $routes) {
                Remove-NetRoute -InterfaceIndex $Index -AddressFamily IPv4 -DestinationPrefix $route.DestinationPrefix -NextHop $route.NextHop -PolicyStore $store -Confirm:$false
            }
            $addresses = @(Get-NetIPAddress -PolicyStore $store | Where-Object {
                $_.InterfaceIndex -eq $Index -and $_.AddressFamily -eq 'IPv4' -and $_.PrefixOrigin -in 'Manual', 'Dhcp'
            })
            foreach ($address in $addresses) {
                Remove-NetIPAddress -InterfaceIndex $Index -AddressFamily IPv4 -IPAddress $address.IPAddress -PolicyStore $store -Confirm:$false
            }
        }
    }

    try {
        if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { throw '此脚本仅支持 Windows。' }
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = [Security.Principal.WindowsPrincipal]::new($identity)
        if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
            throw '请使用管理员权限运行 PowerShell。'
        }
        Import-Module NetAdapter, NetTCPIP, Microsoft.PowerShell.Utility

        $step = '选择网卡'
        $adapter = Get-NetAdapter | Out-GridView -Title '选择要配置的网络适配器' -OutputMode Single
        if (-not $adapter) {
            Write-Host '[!] 没有选择网络适配器，已退出。'
            return
        }
        $id = $adapter.InterfaceGuid

        $step = '恢复 MAC'
        $permanent = Normalize-Mac $adapter.PermanentAddress
        $description = [System.Management.Automation.WildcardPattern]::Escape($adapter.InterfaceDescription)
        $properties = @(Get-NetAdapterAdvancedProperty -InterfaceDescription $description -AllProperties | Where-Object {
            $_.Name -eq $adapter.Name -and $_.RegistryKeyword -eq 'NetworkAddress'
        })
        if ($properties.Count -gt 1) { throw '找到多个 NetworkAddress 属性，已停止操作。' }
        if ($properties.Count -eq 1) {
            if ([string]::IsNullOrWhiteSpace($properties[0].DisplayName)) {
                Remove-NetAdapterAdvancedProperty -InputObject $properties[0] -Confirm:$false
            }
            else {
                Reset-NetAdapterAdvancedProperty -InputObject $properties[0] -Confirm:$false
            }
        }
        else { Write-Warning '驱动未提供 NetworkAddress 属性，没有修改 MAC。' }
        $adapter = Wait-Adapter -Id $id -ExpectedMac $permanent
        if ($permanent -and (Normalize-Mac $adapter.MacAddress) -ne $permanent) {
            Write-Warning '当前 MAC 与永久 MAC 不同，请检查驱动或无线网卡的随机地址设置。'
        }

        $index = $adapter.ifIndex
        $step = '恢复自动 IPv4'
        Set-NetIPInterface -InterfaceIndex $index -AddressFamily IPv4 -Dhcp Disabled
        Clear-IPv4Configuration -Index $index
        Set-DnsClientServerAddress -InterfaceIndex $index -ResetServerAddresses
        Set-NetIPInterface -InterfaceIndex $index -AddressFamily IPv4 -Dhcp Enabled
        Write-Host '[+] 已启用 DHCP 和自动 DNS，Windows 将自动请求地址。'

    }
    catch {
        Write-Host "[!] $step 阶段失败：$($_.Exception.Message)" -ForegroundColor Red
        Write-Warning '已完成的修改不会自动回滚，请检查所选网卡的配置。'
    }
}
