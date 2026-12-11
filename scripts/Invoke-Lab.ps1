#Requires -Version 5.1
#Requires -RunAsAdministrator
#Requires -Modules ActiveDirectory, GroupPolicy

<#
.SYNOPSIS
    Lab 35: GPO WMI filter troubleshooting. Breaks, resets, and verifies the WMI filter on the server GPO.

.EXAMPLE
    C:\Lab\Invoke-Lab.ps1 -Action Break -Scenario 1
    C:\Lab\Invoke-Lab.ps1 -Action Verify
    C:\Lab\Invoke-Lab.ps1 -Action Reset
#>

param(
    [Parameter(Mandatory)]
    [ValidateSet('Reset', 'Break', 'Verify')]
    [string]$Action,

    [ValidateRange(1, 3)]
    [int]$Scenario
)

$ErrorActionPreference = 'Stop'
$expectedDomain = 'corp.example.test'
$computer = Get-CimInstance -ClassName Win32_ComputerSystem
if ($computer.Name -ne 'DC01' -or $computer.Domain -ne $expectedDomain -or $computer.DomainRole -ne 5) {
    throw 'Run this script on DC01, the lab domain controller.'
}
if ($Action -eq 'Break' -and -not $Scenario) {
    throw 'Choose a scenario: -Scenario 1 through 3.'
}

$domain = Get-ADDomain -Identity $expectedDomain
$domainDn = $domain.DistinguishedName
$root = "OU=Corp,$domainDn"
$servers = "OU=Servers,$root"
$somContainer = "CN=SOM,CN=WMIPolicy,CN=System,$domainDn"
$stateFile = 'C:\Lab\state.json'

$serverGpo = 'Corp Server Baseline'
$filterName = 'Member servers only'
$systemKey = 'HKLM\Software\Microsoft\Windows\CurrentVersion\Policies\System'
$healthyQuery = 'SELECT * FROM Win32_OperatingSystem WHERE ProductType = "3"'

$expected = @{
    Caption = 'Corp Server Notice'
    Text    = 'Authorized administrators only. Every session on this server is logged.'
}

$tickets = @{
    1 = @'
TICKET 1 - New server doesn't get the server baseline
From: Server team
APP01 is our first Windows Server 2022 build. Every older server gets Corp Server Baseline
and shows the "Corp Server Notice" banner at logon. APP01 doesn't. It's in the Servers OU,
and the GPO is linked and enabled. The GPO must keep applying to member servers only.
'@
    2 = @'
TICKET 2 - Server baseline stopped applying everywhere
From: Security team
Someone "cleaned up" the WMI filters last week. Since then no server, including APP01,
gets Corp Server Baseline. The filter must still keep the GPO off domain controllers
and workstations.
'@
    3 = @'
TICKET 3 - Filter edit broke the server baseline
From: Server team
An admin retyped the WMI filter on Corp Server Baseline by hand. Since then APP01 skips the
GPO. The filter's description says what it's supposed to do. Make it do that again.
'@
}

function Write-Pass([string]$Message) { Write-Host "PASS  $Message" -ForegroundColor Green }
function Write-Fail([string]$Message) { Write-Host "FAIL  $Message" -ForegroundColor Red }
function Write-Hint([string]$Message) { Write-Host "      $Message" -ForegroundColor Yellow }

function Get-App01 {
    Get-ADComputer -LDAPFilter '(sAMAccountName=APP01$)'
}

function Initialize-OrganizationalUnit([string]$Name, [string]$Path) {
    $dn = "OU=$Name,$Path"
    if (-not (Get-ADOrganizationalUnit -LDAPFilter "(distinguishedName=$dn)" -SearchBase $Path -SearchScope OneLevel)) {
        New-ADOrganizationalUnit -Name $Name -Path $Path -ProtectedFromAccidentalDeletion $true
    }
}

function Get-WmiDate {
    (Get-Date).ToUniversalTime().ToString('yyyyMMddHHmmss.ffffff-000')
}

function Get-WmiFilterObject {
    Get-ADObject -SearchBase $somContainer -LDAPFilter "(&(objectClass=msWMI-Som)(msWMI-Name=$filterName))" `
        -Properties 'msWMI-ID', 'msWMI-Parm1', 'msWMI-Parm2'
}

# A WMI filter is an msWMI-Som object. msWMI-Parm2 holds its queries as
# "1;3;<namespace length>;<query length>;WQL;<namespace>;<query>;".
function Set-WmiFilterQuery([string]$Query, [string]$Namespace = 'root\CIMv2') {
    $parm2 = "1;3;$($Namespace.Length);$($Query.Length);WQL;$Namespace;$Query;"
    $filter = Get-WmiFilterObject
    if (-not $filter) {
        $id = "{$([guid]::NewGuid().ToString().ToUpper())}"
        $now = Get-WmiDate
        New-ADObject -Name $id -Type 'msWMI-Som' -Path $somContainer -OtherAttributes @{
            'msWMI-Name'             = $filterName
            'msWMI-Parm1'            = 'Matches member servers (ProductType 3). Excludes workstations and domain controllers.'
            'msWMI-Parm2'            = $parm2
            'msWMI-Author'           = "Administrator@$expectedDomain"
            'msWMI-ID'               = $id
            'instanceType'           = 4
            'showInAdvancedViewOnly' = 'TRUE'
            'msWMI-CreationDate'     = $now
            'msWMI-ChangeDate'       = $now
        }
        $filter = Get-WmiFilterObject
    } else {
        Set-ADObject -Identity $filter -Replace @{ 'msWMI-Parm2' = $parm2; 'msWMI-ChangeDate' = (Get-WmiDate) }
    }
    $filter
}

function Get-GpoContainer {
    $gpo = Get-GPO -Name $serverGpo
    Get-ADObject -Identity "CN={$($gpo.Id)},CN=Policies,CN=System,$domainDn" -Properties gPCWQLFilter
}

function Get-FilterQuery {
    $container = Get-GpoContainer
    if (-not $container.gPCWQLFilter) { return $null }
    $filterId = ($container.gPCWQLFilter -split ';')[1]
    $filter = Get-ADObject -SearchBase $somContainer -LDAPFilter "(msWMI-ID=$filterId)" -Properties 'msWMI-Parm2'
    if (-not $filter) { return $null }
    $fields = $filter.'msWMI-Parm2' -split ';'
    [pscustomobject]@{ Namespace = $fields[5]; Query = $fields[6] }
}

function Update-App01Policy {
    try {
        Invoke-Command -ComputerName APP01 -ScriptBlock {
            gpupdate.exe /target:computer /force /wait:120 | Out-Null
        }
        Write-Output 'APP01 refreshed its computer policy.'
    } catch {
        Write-Warning "APP01 didn't refresh its policy now ($($_.Exception.Message)). Run gpupdate /force on APP01."
    }
}

function Reset-Lab([switch]$SkipRefresh) {
    Initialize-OrganizationalUnit 'Corp' $domainDn
    Initialize-OrganizationalUnit 'Servers' $root
    Initialize-OrganizationalUnit 'Workstations' $root

    $gpo = Get-GPO -All | Where-Object DisplayName -eq $serverGpo
    if (-not $gpo) { $gpo = New-GPO -Name $serverGpo -Comment 'Applies to member servers in the Servers OU.' }
    $gpo.GpoStatus = 'AllSettingsEnabled'
    Set-GPRegistryValue -Name $serverGpo -Key $systemKey -ValueName 'legalnoticecaption' -Type String -Value $expected.Caption | Out-Null
    Set-GPRegistryValue -Name $serverGpo -Key $systemKey -ValueName 'legalnoticetext' -Type String -Value $expected.Text | Out-Null

    if (-not ((Get-GPInheritance -Target $servers).GpoLinks | Where-Object DisplayName -eq $serverGpo)) {
        New-GPLink -Name $serverGpo -Target $servers | Out-Null
    }
    Set-GPLink -Name $serverGpo -Target $servers -LinkEnabled Yes -Enforced No | Out-Null
    Set-GPPermission -Name $serverGpo -TargetName 'Authenticated Users' -TargetType Group `
        -PermissionLevel GpoApply -Replace | Out-Null

    $filter = Set-WmiFilterQuery $healthyQuery
    Set-ADObject -Identity (Get-GpoContainer) -Replace @{ gPCWQLFilter = "[$expectedDomain;$($filter.'msWMI-ID');0]" }

    $app01 = Get-App01
    if (-not $app01) { throw 'APP01 has no computer account. Check the join-domain Run Command.' }
    if ($app01.DistinguishedName -ne "CN=APP01,$servers") {
        Move-ADObject -Identity $app01.DistinguishedName -TargetPath $servers
    }

    Set-Content -Path $stateFile -Value (@{ Scenario = 0 } | ConvertTo-Json)
    if (-not $SkipRefresh) { Update-App01Policy }
    Write-Output 'Reset complete. The WMI filter is back to the healthy state.'
}

function Invoke-Break([int]$Number) {
    Reset-Lab -SkipRefresh | Out-Null

    switch ($Number) {
        1 { Set-WmiFilterQuery 'SELECT * FROM Win32_OperatingSystem WHERE Version LIKE "10.0.17763%" AND ProductType = "3"' | Out-Null }
        2 { Set-WmiFilterQuery 'SELECT * FROM Win32_OperatingSystem WHERE ProductType = "1"' | Out-Null }
        3 { Set-WmiFilterQuery 'SELECT * FROM Win32_OperatingSytem WHERE ProductType = "3"' | Out-Null }
    }

    Set-Content -Path $stateFile -Value (@{ Scenario = $Number } | ConvertTo-Json)
    Update-App01Policy
    Write-Output ''
    Write-Output $tickets[$Number]
    Write-Output ''
    Write-Output 'Investigate from APP01 and DC01. When you think it''s fixed, run:'
    Write-Output '  C:\Lab\Invoke-Lab.ps1 -Action Verify'
}

function Test-Lab {
    $scenario = 0
    if (Test-Path $stateFile) { $scenario = (Get-Content $stateFile -Raw | ConvertFrom-Json).Scenario }
    if ($scenario) { Write-Output "Checking scenario $scenario." }
    $failed = 0

    $link = (Get-GPInheritance -Target $servers).GpoLinks | Where-Object DisplayName -eq $serverGpo
    if ((Get-App01).DistinguishedName -eq "CN=APP01,$servers" -and $link -and $link.Enabled) {
        Write-Pass "APP01 is in Servers, and $serverGpo is linked there."
    } else {
        Write-Fail "APP01 must stay in Servers with $serverGpo linked and enabled. The fix belongs in the WMI filter."
        $failed++
    }

    $filter = Get-FilterQuery
    if (-not $filter) {
        Write-Fail "$serverGpo has no WMI filter. It must keep one, so the GPO stays off workstations and DCs."
        Write-Hint 'In GPMC, select the GPO and check WMI Filtering on its Scope tab.'
        throw "Verification stopped. Attach a working WMI filter, then rerun Verify."
    }
    Write-Output "Current filter: [$($filter.Namespace)] $($filter.Query)"

    try {
        $dcMatches = @(Get-CimInstance -Namespace $filter.Namespace -Query $filter.Query).Count
    } catch {
        $dcMatches = -1
    }
    if ($dcMatches -eq 0) {
        Write-Pass "The filter doesn't match DC01, so domain controllers stay out of scope."
    } elseif ($dcMatches -lt 0) {
        Write-Fail "The filter's query fails to run. A query that errors counts as false, so the GPO never applies."
        Write-Hint 'Run the query yourself: Get-CimInstance -Query ''<the query>''. Read the error carefully.'
        $failed++
    } else {
        Write-Fail 'The filter matches DC01. It must match member servers only.'
        Write-Hint 'Win32_OperatingSystem.ProductType is 1 for workstations, 2 for DCs, 3 for member servers.'
        $failed++
    }

    if ($filter.Query -match 'ProductType\s*(=|<>|!=)' -and $filter.Query -notmatch 'ProductType\s*=\s*"?1"?') {
        Write-Pass 'The filter still checks ProductType, so workstations stay out of scope.'
    } else {
        Write-Fail 'The filter must still restrict ProductType to member servers.'
        $failed++
    }

    try {
        $state = Invoke-Command -ComputerName APP01 -ArgumentList $filter.Namespace, $filter.Query -ScriptBlock {
            param($Namespace, $Query)
            $matched = try { @(Get-CimInstance -Namespace $Namespace -Query $Query).Count } catch { -1 }
            gpupdate.exe /target:computer /force /wait:120 | Out-Null
            $system = Get-ItemProperty 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Policies\System'
            [pscustomobject]@{ Matched = $matched; Caption = $system.legalnoticecaption; Text = $system.legalnoticetext }
        }
    } catch {
        Write-Fail "DC01 couldn't reach APP01: $($_.Exception.Message)"
        throw 'Verification stopped. Make sure APP01 is running, then rerun Verify.'
    }

    if ($state.Matched -gt 0) {
        Write-Pass 'The filter matches APP01.'
    } else {
        Write-Fail 'The filter doesn''t match APP01.'
        Write-Hint 'On APP01, run the query with Get-CimInstance -Query and compare it with Get-CimInstance Win32_OperatingSystem.'
        $failed++
    }

    if ($state.Caption -eq $expected.Caption -and $state.Text -eq $expected.Text) {
        Write-Pass 'APP01 applies Corp Server Baseline and shows the server banner.'
    } else {
        Write-Fail "APP01's banner is ""$($state.Caption)"". Corp Server Baseline isn't applying."
        Write-Hint 'On APP01, gpresult /r /scope computer lists filtered-out GPOs and the reason.'
        $failed++
    }

    if ($failed -gt 0) { throw "$failed check(s) failed. Keep investigating, then rerun Verify." }
    Write-Pass 'All checks passed. The server baseline reaches member servers and nothing else.'
}

switch ($Action) {
    'Reset'  { Reset-Lab }
    'Break'  { Invoke-Break $Scenario }
    'Verify' { Test-Lab }
}
