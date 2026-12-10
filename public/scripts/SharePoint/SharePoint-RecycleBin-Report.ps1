#requires -Version 7.2
<#
.SYNOPSIS
    Reports first-stage and second-stage SharePoint Online Recycle Bin counts and sizes.
.DESCRIPTION
    Uses PnP.PowerShell app-only certificate authentication with a PFX file.
    Enumerates SharePoint site collections and exports per-site Recycle Bin metrics to CSV.
    OneDrive personal sites are excluded by default. The report is read-only.
.SECURITY
    This public sample contains placeholders only. Never publish your real PFX password,
    PFX file, private key, or production app credentials in a public repository.
#>

[CmdletBinding()]
param()

$ErrorActionPreference = "Stop"

# ---------------------------------------------------------------------------
# CONFIGURATION - update these values before running
# ---------------------------------------------------------------------------
$TenantName = "contoso.onmicrosoft.com" # Tenant domain or tenant GUID
$TenantAdminUrl = "https://contoso-admin.sharepoint.com"
$ClientId = "00000000-0000-0000-0000-000000000000"
$CertificatePath = "C:\Certificates\SharePointAutomation.pfx"

# Replace this placeholder locally with the PFX password.
# Do not commit your actual password or PFX file to a public repository.
$CertificatePasswordText = "REPLACE-WITH-YOUR-PFX-PASSWORD"
$CertificatePassword = ConvertTo-SecureString -String $CertificatePasswordText -AsPlainText -Force

$OutputFolder = Join-Path $env:USERPROFILE "Desktop"
$OutputFile = Join-Path $OutputFolder ("SPO-RecycleBin-Report_{0}.csv" -f (Get-Date -Format "yyyyMMdd_HHmmss"))

# ---------------------------------------------------------------------------
# VALIDATION
# ---------------------------------------------------------------------------
if (-not (Get-Module -ListAvailable -Name PnP.PowerShell)) {
    throw "PnP.PowerShell is not installed. Install it in PowerShell 7 with: Install-Module PnP.PowerShell -Scope CurrentUser"
}

Import-Module PnP.PowerShell -ErrorAction Stop

if ($TenantName -like "contoso*" -or
    $TenantAdminUrl -like "*contoso*" -or
    $ClientId -eq "00000000-0000-0000-0000-000000000000" -or
    $CertificatePasswordText -eq "REPLACE-WITH-YOUR-PFX-PASSWORD") {
    throw "Update TenantName, TenantAdminUrl, ClientId, CertificatePath, and CertificatePasswordText in the configuration section."
}

if (-not (Test-Path -LiteralPath $CertificatePath -PathType Leaf)) {
    throw "PFX certificate file not found: $CertificatePath"
}

if ([string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
    throw "The USERPROFILE environment variable is unavailable. Set OutputFolder to a valid local path."
}

# ---------------------------------------------------------------------------
# CONNECT AND ENUMERATE SITE COLLECTIONS
# ---------------------------------------------------------------------------
Write-Host "Connecting to SharePoint tenant administration..." -ForegroundColor Cyan

$AdminConnection = Connect-PnPOnline `
    -Url $TenantAdminUrl `
    -ClientId $ClientId `
    -Tenant $TenantName `
    -CertificatePath $CertificatePath `
    -CertificatePassword $CertificatePassword `
    -ReturnConnection

Write-Host "Retrieving SharePoint site collections..." -ForegroundColor Cyan
$Sites = @(Get-PnPTenantSite -Detailed -Connection $AdminConnection)

if ($Sites.Count -eq 0) {
    Write-Warning "No SharePoint site collections were returned. Check tenant administration access and the app permissions."
    return
}

Write-Host ("Found {0} SharePoint site collections." -f $Sites.Count) -ForegroundColor Cyan

# ---------------------------------------------------------------------------
# COLLECT FIRST-STAGE AND SECOND-STAGE RECYCLE BIN METRICS
# ---------------------------------------------------------------------------
$Report = [System.Collections.Generic.List[object]]::new()
$Counter = 0

foreach ($Site in $Sites) {
    $Counter++
    $SiteUrl = [string]$Site.Url
    $SiteName = [string]$Site.Title
    $SiteConnection = $null

    Write-Progress `
        -Activity "Reading SharePoint Recycle Bins" `
        -Status ("{0}/{1} - {2}" -f $Counter, $Sites.Count, $SiteUrl) `
        -PercentComplete (($Counter / $Sites.Count) * 100)

    try {
        $SiteConnection = Connect-PnPOnline `
            -Url $SiteUrl `
            -ClientId $ClientId `
            -Tenant $TenantName `
            -CertificatePath $CertificatePath `
            -CertificatePassword $CertificatePassword `
            -ReturnConnection

        # Without -RowLimit, the cmdlet returns all items in the selected stage.
        $FirstStageItems = @(Get-PnPRecycleBinItem -FirstStage -Connection $SiteConnection)
        $SecondStageItems = @(Get-PnPRecycleBinItem -SecondStage -Connection $SiteConnection)

        $FirstStageBytes = [double](($FirstStageItems | Measure-Object -Property Size -Sum).Sum)
        $SecondStageBytes = [double](($SecondStageItems | Measure-Object -Property Size -Sum).Sum)

        if ([double]::IsNaN($FirstStageBytes)) { $FirstStageBytes = 0 }
        if ([double]::IsNaN($SecondStageBytes)) { $SecondStageBytes = 0 }

        $TotalBytes = $FirstStageBytes + $SecondStageBytes

        $Report.Add([PSCustomObject]@{
            SiteName                    = $SiteName
            SiteUrl                     = $SiteUrl
            SiteTemplate                = $Site.Template
            SiteCreated                 = $Site.TimeCreated
            FirstStageItemCount         = $FirstStageItems.Count
            FirstStageSizeGB            = [math]::Round($FirstStageBytes / 1GB, 4)
            SecondStageItemCount        = $SecondStageItems.Count
            SecondStageSizeGB           = [math]::Round($SecondStageBytes / 1GB, 4)
            TotalRecycleBinItemCount    = $FirstStageItems.Count + $SecondStageItems.Count
            TotalRecycleBinSizeGB       = [math]::Round($TotalBytes / 1GB, 4)
            Status                      = "Success"
            Error                       = $null
        })
    }
    catch {
        $Report.Add([PSCustomObject]@{
            SiteName                    = $SiteName
            SiteUrl                     = $SiteUrl
            SiteTemplate                = $Site.Template
            SiteCreated                 = $Site.TimeCreated
            FirstStageItemCount         = $null
            FirstStageSizeGB            = $null
            SecondStageItemCount        = $null
            SecondStageSizeGB           = $null
            TotalRecycleBinItemCount    = $null
            TotalRecycleBinSizeGB       = $null
            Status                      = "Failed"
            Error                       = $_.Exception.Message
        })

        Write-Warning ("Failed: {0} | {1}" -f $SiteUrl, $_.Exception.Message)
    }
    finally {
        if ($null -ne $SiteConnection) {
            Disconnect-PnPOnline -Connection $SiteConnection -ErrorAction SilentlyContinue
        }
    }
}

Write-Progress -Activity "Reading SharePoint Recycle Bins" -Completed

# ---------------------------------------------------------------------------
# EXPORT AND SUMMARY
# ---------------------------------------------------------------------------
if (-not (Test-Path -LiteralPath $OutputFolder -PathType Container)) {
    New-Item -Path $OutputFolder -ItemType Directory -Force | Out-Null
}

$Report |
    Sort-Object Status, SiteName |
    Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8

$SuccessCount = @($Report | Where-Object Status -eq "Success").Count
$FailedCount = @($Report | Where-Object Status -eq "Failed").Count
$SuccessfulRows = @($Report | Where-Object Status -eq "Success")
$TotalRecycleBinGB = [math]::Round((($SuccessfulRows | Measure-Object -Property TotalRecycleBinSizeGB -Sum).Sum), 4)

if ([double]::IsNaN($TotalRecycleBinGB)) {
    $TotalRecycleBinGB = 0
}

Write-Host ""
Write-Host "Report completed." -ForegroundColor Green
Write-Host ("Sites processed : {0}" -f $Report.Count)
Write-Host ("Successful      : {0}" -f $SuccessCount)
Write-Host ("Failed          : {0}" -f $FailedCount)
Write-Host ("Tenant total GB : {0}" -f $TotalRecycleBinGB)
Write-Host ("CSV output      : {0}" -f $OutputFile) -ForegroundColor Green

$Report |
    Sort-Object TotalRecycleBinSizeGB -Descending |
    Select-Object SiteName, FirstStageSizeGB, SecondStageSizeGB, TotalRecycleBinSizeGB, Status |
    Format-Table -AutoSize

Write-Host ""
Write-Host "Review failed rows before using tenant-wide totals. Failed sites are not counted as zero." -ForegroundColor Yellow
