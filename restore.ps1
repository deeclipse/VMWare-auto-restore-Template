#Requires -Modules VMware.PowerCLI
[CmdletBinding(SupportsShouldProcess)]
param (
    [Parameter(Mandatory)]
    [string]$vCenter,

    [Parameter(Mandatory)]
    [string]$VMName,

    [Parameter(Mandatory)]
    [string]$SnapshotName,

    [switch]$PowerOn,

    [PSCredential]$Credential
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

# Helper: Write coloured log lines
function Write-Log {
    param([string]$Message, [string]$Level = 'INFO')
    $colours = @{ INFO = 'Cyan'; SUCCESS = 'Green'; WARN = 'Yellow'; ERROR = 'Red' }
    $ts = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    Write-Host "[$ts] [$Level] $Message" -ForegroundColor $colours[$Level]
}

# 1. Check PowerCLI is available
Write-Log "Checking VMware.PowerCLI module..."
if (-not (Get-Module -ListAvailable -Name 'VMware.PowerCLI')) {
    Write-Log "VMware.PowerCLI not found. Installing from PSGallery..." 'WARN'
    Install-Module -Name VMware.PowerCLI -Scope CurrentUser -Force -AllowClobber
}
Import-Module VMware.PowerCLI -ErrorAction Stop

# Suppress certificate warnings
Set-PowerCLIConfiguration -InvalidCertificateAction Ignore `
    -ParticipateInCEIP $false -Confirm:$false | Out-Null

# 2. Connect to vCenter
Write-Log "Connecting to vCenter: $vCenter"
$connectParams = @{ Server = $vCenter; Force = $true }
if ($Credential) {
    $connectParams['Credential'] = $Credential
}
try {
    Connect-VIServer @connectParams | Out-Null
    Write-Log "Connected to $vCenter" 'SUCCESS'
} catch {
    Write-Log "Failed to connect to vCenter: $_" 'ERROR'
    exit 1
}

try {
    # 3. Locate the VM
    Write-Log "VM: $VMName"
    $vm = Get-VM -Name $VMName -ErrorAction SilentlyContinue
    if (-not $vm) {
        Write-Log "VM '$VMName' not found in vCenter." 'ERROR'
        exit 1
    }
    Write-Log "Found $($vm.Name)  |  Power: $($vm.PowerState)  |  Guest: $($vm.Guest.OSFullName)" 'SUCCESS'
    # 4. Locate the snapshot
    Write-Log "Looking for snapshot: $SnapshotName"
    $snapshot = Get-Snapshot -VM $vm -Name $SnapshotName -ErrorAction SilentlyContinue
    if (-not $snapshot) {
        Write-Log "Snapshot '$SnapshotName' not found on VM '$VMName'." 'ERROR'
        Write-Log "Available snapshots:" 'WARN'
        Get-Snapshot -VM $vm | Select-Object Name, Created, Description | Format-Table | Out-String | Write-Host
        exit 1
    }
    Write-Log "Found snapshot: $($snapshot.Name)  |  Created: $($snapshot.Created)" 'SUCCESS'
    # 5. Power off VM if running
    if ($vm.PowerState -eq 'PoweredOn') {
        Write-Log "VM is powered on — shutting down gracefully..."
        if ($PSCmdlet.ShouldProcess($VMName, "Shutdown VM")) {
            # Try VMware Tools graceful shutdown first (30 s timeout)
            Stop-VMGuest -VM $vm -Confirm:$false -ErrorAction SilentlyContinue | Out-Null
            $waited = 0
            while ((Get-VM -Name $VMName).PowerState -eq 'PoweredOn' -and $waited -lt 30) {
                Start-Sleep -Seconds 5
                $waited += 5
                Write-Log "  Waiting for guest shutdown... ($waited s)"
            }
            # Force power off if still on
            if ((Get-VM -Name $VMName).PowerState -eq 'PoweredOn') {
                Write-Log "Guest did not shut down in time — forcing power off." 'WARN'
                Stop-VM -VM $vm -Confirm:$false | Out-Null
            }
            Write-Log "VM powered off." 'SUCCESS'
        }
    } else {
        Write-Log "VM is already powered off."
    }
    # 6. Restore snapshot
    Write-Log "Restoring snapshot '$SnapshotName' on '$VMName'..."
    if ($PSCmdlet.ShouldProcess($VMName, "Restore snapshot '$SnapshotName'")) {
        Set-VM -VM $vm -Snapshot $snapshot -Confirm:$false | Out-Null
        Write-Log "Snapshot restored successfully." 'SUCCESS'
    }
    # 7. Optionally power on
    if ($PowerOn) {
        Write-Log "Powering on VM..."
        if ($PSCmdlet.ShouldProcess($VMName, "Power On")) {
            Start-VM -VM $vm | Out-Null
            # Wait for VMware Tools heartbeat
            $waited = 0
            do {
                Start-Sleep -Seconds 5
                $waited += 5
                $vmRefresh = Get-VM -Name $VMName
                Write-Log "  Waiting for guest OS... ($waited s)"
            } while ($vmRefresh.Guest.State -ne 'Running' -and $waited -lt 120)

            if ((Get-VM -Name $VMName).Guest.State -eq 'Running') {
                Write-Log "VM is up and guest OS is running." 'SUCCESS'
            } else {
                Write-Log "VM powered on but guest OS heartbeat not detected within 120 s." 'WARN'
            }
        }
    }

    Write-Log  "Restore complete" 'SUCCESS'

} finally {
    # 8. Disconnect
    Write-Log "Disconnecting from vCenter"
    Disconnect-VIServer -Server $vCenter -Confirm:$false -ErrorAction SilentlyContinue
}
