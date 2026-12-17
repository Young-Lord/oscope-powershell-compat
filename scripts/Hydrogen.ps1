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

        $mac = '02-00-5E-10-00-01'
        $ip = '192.0.2.10'
        $prefix = 24
        $gateway = '192.0.2.1'

        $step = '设置 MAC'
        if ((Normalize-Mac $adapter.MacAddress) -ne (Normalize-Mac $mac)) {
            try { Set-NetAdapter -InputObject $adapter -MacAddress $mac -Confirm:$false }
            catch { Write-Warning "驱动未完成 MAC 设置：$($_.Exception.Message)" }
        }
        $adapter = Wait-Adapter -Id $id -ExpectedMac $mac
        if ((Normalize-Mac $adapter.MacAddress) -ne (Normalize-Mac $mac)) {
            $answer = Read-Host "[!] 当前 MAC 为 $($adapter.MacAddress)，目标为 $mac。仍继续设置 IPv4 吗？ (y/N)"
            if ($answer.Trim() -ne 'y') {
                Write-Host '[!] 操作中断。'
                return
            }
        }
        else { Write-Host '[+] MAC 地址已确认。' }

        $index = $adapter.ifIndex
        $step = '设置 IPv4'
        Set-NetIPInterface -InterfaceIndex $index -AddressFamily IPv4 -Dhcp Disabled
        Clear-IPv4Configuration -Index $index
        $address = @{
            InterfaceIndex = $index
            AddressFamily = 'IPv4'
            IPAddress = $ip
            PrefixLength = $prefix
        }
        New-NetIPAddress @address | Out-Null
        $route = @{
            InterfaceIndex = $index
            AddressFamily = 'IPv4'
            DestinationPrefix = '0.0.0.0/0'
            NextHop = $gateway
            RouteMetric = 1
        }
        New-NetRoute @route | Out-Null
        $step = '设置 DNS'
        Set-DnsClientServerAddress -InterfaceIndex $index -ServerAddresses @('202.120.2.101', '202.112.26.40')
        Write-Host "[+] IPv4 配置已写入：$ip/$prefix，网关 $gateway。"

    }
    catch {
        Write-Host "[!] $step 阶段失败：$($_.Exception.Message)" -ForegroundColor Red
        Write-Warning '已完成的修改不会自动回滚，请检查所选网卡的配置。'
    }
}
