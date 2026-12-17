#requires -Modules PnP.PowerShell
<#
.SYNOPSIS
    Finds OneDrive for Business sites where a specified user is a Site Collection Administrator.

.DESCRIPTION
    Enumerates OneDrive site collections, retrieves the Site Collection Administrator
    list for each OneDrive, and exports matching accounts to CSV.

    Sites that could not be checked are written to a separate error CSV so that
    an inaccessible OneDrive is never incorrectly reported as a confirmed "No".

.NOTES
    Read-only reporting script. It does not add or remove administrators.
    Use a dedicated Entra ID application and certificate-based authentication.
#>

# ---------------------------
# CONFIGURATION
# ---------------------------

$TenantName = "YOUR-TENANT.onmicrosoft.com"
$TenantAdminUrl = "https://YOUR-TENANT-admin.sharepoint.com"
$ClientId = "YOUR-ENTRA-APP-CLIENT-ID"
$CertificatePath = "C:\Certificates\SharePointAutomationCert.pfx"

$TargetUser = "user@contoso.com"

$OutputDirectory = Join-Path $env:USERPROFILE "Downloads"
$ReportPath = Join-Path $OutputDirectory "OneDrive-Site-Collection-Admin-Report.csv"
$ErrorReportPath = Join-Path $OutputDirectory "OneDrive-Admin-Scan-Errors.csv"

# ---------------------------
# HELPER: NORMALIZE IDENTITIES
# ---------------------------

function Get-NormalizedIdentity {
    param(
        [Parameter(ValueFromPipeline = $true)]
        $User
    )

    process {
        if (-not $User) { return }

        $candidates = @()

        if ($User.Email) {
            $candidates += [string]$User.Email
        }

        if ($User.UserPrincipalName) {
            $candidates += [string]$User.UserPrincipalName
        }

        if ($User.LoginName) {
            $login = [string]$User.LoginName

            # SharePoint claims logins can look like:
            # i:0#.f|membership|user@contoso.com
            if ($login -match "\\|") {
                $candidates += ($login -split "\\|")[-1]
            }
            else {
                $candidates += $login
            }
        }

        foreach ($candidate in $candidates) {
            $value = $candidate.Trim()
            if ($value -match "^[^@\\s]+@[^@\\s]+$") {
                $value.ToLowerInvariant()
            }
        }
    }
}

# ---------------------------
# PREPARE
# ---------------------------

if (-not (Test-Path -LiteralPath $CertificatePath)) {
    throw "Certificate file not found: $CertificatePath"
}

if (-not (Test-Path -LiteralPath $OutputDirectory)) {
    New-Item -Path $OutputDirectory -ItemType Directory -Force | Out-Null
}

$TargetUserNormalized = $TargetUser.Trim().ToLowerInvariant()
$CertificatePassword = Read-Host "Enter the PFX certificate password" -AsSecureString

$AdminConnection = $null
$Matches = [System.Collections.Generic.List[object]]::new()
$Errors = [System.Collections.Generic.List[object]]::new()

# ---------------------------
# CONNECT TO TENANT ADMIN
# ---------------------------

Write-Host "Connecting to SharePoint tenant administration..." -ForegroundColor Cyan

$AdminConnection = Connect-PnPOnline `
    -Url $TenantAdminUrl `
    -ClientId $ClientId `
    -Tenant $TenantName `
    -CertificatePath $CertificatePath `
    -CertificatePassword $CertificatePassword `
    -ReturnConnection `
    -ErrorAction Stop

# ---------------------------
# GET ONEDRIVE SITE COLLECTIONS
# ---------------------------

Write-Host "Retrieving OneDrive site collections..." -ForegroundColor Cyan

$OneDriveSites = @(
    Get-PnPTenantSite `
        -IncludeOneDriveSites `
        -Filter "Url -like '-my.sharepoint.com/personal/'" `
        -Connection $AdminConnection `
        -ErrorAction Stop
)

$total = $OneDriveSites.Count
Write-Host "OneDrive sites found: $total" -ForegroundColor Green

# ---------------------------
# CHECK SITE COLLECTION ADMINS
# ---------------------------

$index = 0

foreach ($Drive in $OneDriveSites) {
    $index++
    $SiteConnection = $null

    Write-Progress `
        -Activity "Checking OneDrive Site Collection Administrators" `
        -Status "$index of $total : $($Drive.Url)" `
        -PercentComplete (($index / [math]::Max($total, 1)) * 100)

    try {
        $SiteConnection = Connect-PnPOnline `
            -Url $Drive.Url `
            -ClientId $ClientId `
            -Tenant $TenantName `
            -CertificatePath $CertificatePath `
            -CertificatePassword $CertificatePassword `
            -ReturnConnection `
            -ErrorAction Stop

        # This cmdlet returns the actual Site Collection Administrator list.
        $SiteAdmins = @(
            Get-PnPSiteCollectionAdmin `
                -Connection $SiteConnection `
                -ErrorAction Stop
        )

        foreach ($Admin in $SiteAdmins) {
            $AdminIdentities = @(Get-NormalizedIdentity -User $Admin)

            if ($AdminIdentities -contains $TargetUserNormalized) {
                $Matches.Add([PSCustomObject]@{
                    OneDriveOwner = $Drive.Owner
                    OneDriveUrl   = $Drive.Url
                    TargetUser    = $TargetUser
                    AdminName     = $Admin.Title
                    AdminEmail    = $Admin.Email
                    LoginName     = $Admin.LoginName
                    IsSiteAdmin   = $true
                })

                break
            }
        }
    }
    catch {
        $Errors.Add([PSCustomObject]@{
            OneDriveOwner = $Drive.Owner
            OneDriveUrl   = $Drive.Url
            Error         = $_.Exception.Message
            CheckedOn     = Get-Date -Format "yyyy-MM-dd HH:mm:ss"
        })
    }
    finally {
        if ($SiteConnection) {
            Disconnect-PnPOnline -Connection $SiteConnection -ErrorAction SilentlyContinue
        }
    }
}

Write-Progress -Activity "Checking OneDrive Site Collection Administrators" -Completed

# ---------------------------
# EXPORT RESULTS
# ---------------------------

if ($Matches.Count -gt 0) {
    $Matches |
        Sort-Object OneDriveOwner, OneDriveUrl -Unique |
        Export-Csv -Path $ReportPath -NoTypeInformation -Encoding UTF8
}
else {
    "OneDriveOwner,OneDriveUrl,TargetUser,AdminName,AdminEmail,LoginName,IsSiteAdmin" |
        Set-Content -Path $ReportPath -Encoding UTF8
}

if ($Errors.Count -gt 0) {
    $Errors |
        Export-Csv -Path $ErrorReportPath -NoTypeInformation -Encoding UTF8
}
elseif (Test-Path -LiteralPath $ErrorReportPath) {
    Remove-Item -LiteralPath $ErrorReportPath -Force
}

Disconnect-PnPOnline -Connection $AdminConnection -ErrorAction SilentlyContinue

# ---------------------------
# SUMMARY
# ---------------------------

Write-Host ""
Write-Host "OneDrive administrator scan completed." -ForegroundColor Green
Write-Host "OneDrive sites checked : $total"
Write-Host "Matching admin entries : $($Matches.Count)"
Write-Host "Sites with scan errors : $($Errors.Count)"
Write-Host "Access report          : $ReportPath"

if ($Errors.Count -gt 0) {
    Write-Warning "Some OneDrive sites could not be checked. Review: $ErrorReportPath"
}
else {
    Write-Host "No site-level scan errors were recorded." -ForegroundColor Green
}

Write-Host ""
Write-Host "The access report lists only confirmed Site Collection Administrator matches." -ForegroundColor Cyan
