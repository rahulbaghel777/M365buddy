#requires -Version 7.0
# Tenant-wide SharePoint site collection user removal.
# Start with $ExecuteRemoval = $false. Review the CSV before enabling changes.

$TenantId = "YOUR-TENANT-ID"
$ClientId = "YOUR-APPLICATION-CLIENT-ID"
$CertificatePath = "C:\SPO\Certificates\IQOR-AppCertificate.pfx"
$AdminUrl = "https://iqor-admin.sharepoint.com"
$InputCsv = "C:\SPO\UserRemoval\UsersToRemove.csv"
$OutputFolder = "C:\SPO\UserRemoval\Output"
$ExecuteRemoval = $false
$ProtectedUsers = @("your-admin-account@iqor.com")

$ErrorActionPreference = "Stop"
if (!(Test-Path -LiteralPath $CertificatePath -PathType Leaf)) { throw "PFX not found: $CertificatePath" }
if (!(Test-Path -LiteralPath $InputCsv -PathType Leaf)) { throw "Input CSV not found: $InputCsv" }
if (!(Test-Path -LiteralPath $OutputFolder -PathType Container)) { New-Item -Path $OutputFolder -ItemType Directory -Force | Out-Null }

$Imported = @(Import-Csv -LiteralPath $InputCsv)
if ($Imported.Count -eq 0 -or !($Imported[0].PSObject.Properties.Name -contains "UserPrincipalName")) {
    throw "CSV must contain a UserPrincipalName column and at least one row."
}
$Users = @($Imported | Where-Object { ![string]::IsNullOrWhiteSpace($_.UserPrincipalName) } | ForEach-Object { $_.UserPrincipalName.Trim().ToLowerInvariant() } | Sort-Object -Unique)
$ProtectedUsers = @($ProtectedUsers | ForEach-Object { $_.Trim().ToLowerInvariant() })
$Users = @($Users | Where-Object { $_ -notin $ProtectedUsers })
if ($Users.Count -eq 0) { throw "No eligible users remain after protected-user exclusions." }

$Module = Get-Module Microsoft.Online.SharePoint.PowerShell -ListAvailable | Sort-Object Version -Descending | Select-Object -First 1
if (!$Module) { throw "Microsoft.Online.SharePoint.PowerShell is not installed." }
Import-Module Microsoft.Online.SharePoint.PowerShell -ErrorAction Stop

function Normalize-Login([string]$Value) {
    if ([string]::IsNullOrWhiteSpace($Value)) { return "" }
    $Value = $Value.Trim().ToLowerInvariant()
    if ($Value.Contains("|")) { $Value = $Value.Split("|")[-1] }
    return $Value
}
function Match-SPOUser($SPOUser,[string]$UPN) {
    $Target = Normalize-Login $UPN
    return ($Target -eq (Normalize-Login ([string]$SPOUser.LoginName)) -or $Target -eq (Normalize-Login ([string]$SPOUser.Email)))
}

$Connected = $false
$Stamp = Get-Date -Format "yyyyMMdd_HHmmss"
try {
    $PfxPassword = Read-Host "Enter PFX certificate password" -AsSecureString
    Connect-SPOService -Url $AdminUrl -ClientId $ClientId -TenantId $TenantId -CertificatePath $CertificatePath -CertificatePassword $PfxPassword -ErrorAction Stop
    $Connected = $true

    $Sites = @(Get-SPOSite -Limit All -IncludePersonalSite $false | Where-Object { $_.Url -notmatch "-my\.sharepoint\.com/personal/" -and $_.Url -notmatch "/personal/" })
    if ($Sites.Count -eq 0) { throw "No SharePoint site collections returned. Check tenant access." }

    $Inventory = Join-Path $OutputFolder "SharePointSiteInventory_$Stamp.csv"
    $Sites | Select-Object Title,Url,Template,Status | Export-Csv -LiteralPath $Inventory -NoTypeInformation -Encoding UTF8

    $Results = [System.Collections.Generic.List[object]]::new()
    $Total = $Sites.Count * $Users.Count
    $Done = 0

    foreach ($Site in $Sites) {
        Write-Host "Processing $($Site.Url)" -ForegroundColor Cyan
        try { $SiteUsers = @(Get-SPOUser -Site $Site.Url -ErrorAction Stop) }
        catch {
            foreach ($UPN in $Users) {
                $Results.Add([pscustomobject]@{Timestamp=Get-Date;SiteName=$Site.Title;SiteUrl=$Site.Url;UserPrincipalName=$UPN;WasSiteAdmin=$null;Mode=$(if($ExecuteRemoval){"Execution"}else{"Audit"});Status="Site inventory failed";Details=$_.Exception.Message})
            }
            continue
        }

        $Verify = [System.Collections.Generic.List[object]]::new()
        foreach ($UPN in $Users) {
            $Done++
            Write-Progress -Activity "SharePoint user processing" -Status "$UPN | $($Site.Url)" -PercentComplete ([math]::Round($Done/$Total*100,1))
            $Found = $SiteUsers | Where-Object { Match-SPOUser $_ $UPN } | Select-Object -First 1

            if (!$Found) {
                $Results.Add([pscustomobject]@{Timestamp=Get-Date;SiteName=$Site.Title;SiteUrl=$Site.Url;UserPrincipalName=$UPN;WasSiteAdmin=$false;Mode=$(if($ExecuteRemoval){"Execution"}else{"Audit"});Status="Not found";Details="User not returned by Get-SPOUser."})
                continue
            }

            $IsSCA = [bool]$Found.IsSiteAdmin
            if (!$ExecuteRemoval) {
                $Results.Add([pscustomobject]@{Timestamp=Get-Date;SiteName=$Site.Title;SiteUrl=$Site.Url;UserPrincipalName=$UPN;WasSiteAdmin=$IsSCA;Mode="Audit";Status="Found - removal pending";Details=$(if($IsSCA){"User is a site collection administrator."}else{"User found in site collection."})})
                continue
            }

            $Row = [pscustomobject]@{Timestamp=Get-Date;SiteName=$Site.Title;SiteUrl=$Site.Url;UserPrincipalName=$UPN;WasSiteAdmin=$IsSCA;Mode="Execution";Status="Failed";Details=""}
            try {
                if ($IsSCA) { Set-SPOUser -Site $Site.Url -LoginName $Found.LoginName -IsSiteCollectionAdmin $false -ErrorAction Stop }
                # Deliberately omit -Group: operate at site collection scope.
                Remove-SPOUser -Site $Site.Url -LoginName $Found.LoginName -ErrorAction Stop
                $Row.Status = "Removal command completed"
                $Row.Details = "Remove-SPOUser completed; verification pending."
                $Verify.Add($Row)
            }
            catch { $Row.Details = $_.Exception.Message }
            $Results.Add($Row)
        }

        if ($ExecuteRemoval -and $Verify.Count -gt 0) {
            try {
                $After = @(Get-SPOUser -Site $Site.Url -ErrorAction Stop)
                foreach ($Row in $Verify) {
                    $StillThere = $After | Where-Object { Match-SPOUser $_ $Row.UserPrincipalName } | Select-Object -First 1
                    if ($StillThere) { $Row.Status="Verification failed"; $Row.Details += " User still appears in site-user inventory." }
                    else { $Row.Status="Removed and verified"; $Row.Details += " User no longer appears in site-user inventory." }
                }
            }
            catch {
                foreach ($Row in $Verify) { $Row.Status="Verification unavailable"; $Row.Details += " Verification error: $($_.Exception.Message)" }
            }
        }

        $Results | Export-Csv -LiteralPath (Join-Path $OutputFolder "UserRemoval_Checkpoint.csv") -NoTypeInformation -Encoding UTF8
    }

    Write-Progress -Activity "SharePoint user processing" -Completed
    $ResultFile = Join-Path $OutputFolder "UserRemovalResults_$Stamp.csv"
    $Results | Export-Csv -LiteralPath $ResultFile -NoTypeInformation -Encoding UTF8
    Write-Host "Completed. Sites: $($Sites.Count); users: $($Users.Count); combinations: $Total" -ForegroundColor Green
    Write-Host "Inventory: $Inventory"
    Write-Host "Results: $ResultFile"
    $Results | Group-Object Status | Select-Object Name,Count | Format-Table -AutoSize
}
finally {
    if ($Connected) { Disconnect-SPOService; Write-Host "Disconnected from SharePoint Online." -ForegroundColor Cyan }
}
