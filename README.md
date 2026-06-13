# VMWare-auto-restore-Template for Kub
Example of a command:
    .\Restore-VMSnapshot.ps1 -vCenter "vcenter.lab.local" `
        -VMName "k8s-node-01" -SnapshotName "Clean-OracleLinux" -PowerOn
