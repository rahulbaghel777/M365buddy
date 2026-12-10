#requires -Version 7.2
<#
.SYNOPSIS
Reports first-stage and second-stage Recycle Bin item counts and sizes for SharePoint Online site collections.
.DESCRIPTION
Uses PnP.PowerShell certificate authentication. OneDrive personal sites are excluded by Get-PnPTenantSite's default behavior. Private/shared Teams channel sites are included when returned by tenant enumeration.
IMPORTANT: The connected identity must be a Site Collection Administrator on every site queried. SharePoint Administrator or Global Administrator alone is not sufficient for Get-PnPRecycleBinItem.
This is a read-only report. It does not restore or permanently delete content.
#>
[CmdletBinding()]
param()
$ErrorActionPreference="Stop"

# Update these values before running.
$TenantName="contoso.onmicrosoft.com" # or tenant GUID
$TenantAdminUrl="https://contoso-admin.sharepoint.com"
$ClientId="00000000-0000-0000-0000-000000000000"
$CertificatePath="C:\Certificates\SharePointAutomation.pfx"
$OutputFolder=Join-Path $env:USERPROFILE "Desktop"
$OutputFile=Join-Path $OutputFolder ("SPO-RecycleBin-Report_{0}.csv" -f (Get-Date -Format "yyyyMMdd_HHmmss"))

if(-not (Get-Module -ListAvailable -Name PnP.PowerShell)){throw "PnP.PowerShell is not installed. Install it in PowerShell 7 with: Install-Module PnP.PowerShell -Scope CurrentUser"}
Import-Module PnP.PowerShell -ErrorAction Stop
if(-not (Test-Path -LiteralPath $CertificatePath -PathType Leaf)){throw "Certificate file not found: $CertificatePath"}
if($TenantName -like "contoso*" -or $TenantAdminUrl -like "*contoso*" -or $ClientId -eq "00000000-0000-0000-0000-000000000000"){throw "Update TenantName, TenantAdminUrl, ClientId, and CertificatePath before running."}
$CertificatePassword=Read-Host "Enter the PFX certificate password" -AsSecureString

Write-Host "Connecting to SharePoint tenant administration..." -ForegroundColor Cyan
$AdminConnection=Connect-PnPOnline -Url $TenantAdminUrl -ClientId $ClientId -Tenant $TenantName -CertificatePath $CertificatePath -CertificatePassword $CertificatePassword -ReturnConnection
Write-Host "Retrieving SharePoint site collections..." -ForegroundColor Cyan
$Sites=@(Get-PnPTenantSite -Detailed -Connection $AdminConnection)
if($Sites.Count -eq 0){Write-Warning "No SharePoint site collections were returned.";return}
Write-Host ("Found {0} SharePoint site collections." -f $Sites.Count) -ForegroundColor Cyan

$Report=[System.Collections.Generic.List[object]]::new()
$Counter=0
foreach($Site in $Sites){
    $Counter++
    $SiteUrl=[string]$Site.Url
    $SiteName=[string]$Site.Title
    Write-Progress -Activity "Reading SharePoint Recycle Bins" -Status ("{0}/{1} - {2}" -f $Counter,$Sites.Count,$SiteUrl) -PercentComplete (($Counter/$Sites.Count)*100)
    try{
        $SiteConnection=Connect-PnPOnline -Url $SiteUrl -ClientId $ClientId -Tenant $TenantName -CertificatePath $CertificatePath -CertificatePassword $CertificatePassword -ReturnConnection
        $FirstStageItems=@(Get-PnPRecycleBinItem -FirstStage -Connection $SiteConnection)
        $SecondStageItems=@(Get-PnPRecycleBinItem -SecondStage -Connection $SiteConnection)
        $FirstStageBytes=[double](($FirstStageItems | Measure-Object -Property Size -Sum).Sum)
        $SecondStageBytes=[double](($SecondStageItems | Measure-Object -Property Size -Sum).Sum)
        if([double]::IsNaN($FirstStageBytes)){$FirstStageBytes=0}
        if([double]::IsNaN($SecondStageBytes)){$SecondStageBytes=0}
        $TotalBytes=$FirstStageBytes+$SecondStageBytes
        $Report.Add([PSCustomObject]@{
            SiteName=$SiteName
            SiteUrl=$SiteUrl
            SiteTemplate=$Site.Template
            SiteCreated=$Site.TimeCreated
            FirstStageItemCount=$FirstStageItems.Count
            FirstStageSizeGB=[math]::Round($FirstStageBytes/1GB,4)
            SecondStageItemCount=$SecondStageItems.Count
            SecondStageSizeGB=[math]::Round($SecondStageBytes/1GB,4)
            TotalRecycleBinItemCount=$FirstStageItems.Count+$SecondStageItems.Count
            TotalRecycleBinSizeGB=[math]::Round($TotalBytes/1GB,4)
            Status="Success"
            Error=$null
        })
    }catch{
        $Report.Add([PSCustomObject]@{
            SiteName=$SiteName
            SiteUrl=$SiteUrl
            SiteTemplate=$Site.Template
            SiteCreated=$Site.TimeCreated
            FirstStageItemCount=$null
            FirstStageSizeGB=$null
            SecondStageItemCount=$null
            SecondStageSizeGB=$null
            TotalRecycleBinItemCount=$null
            TotalRecycleBinSizeGB=$null
            Status="Failed"
            Error=$_.Exception.Message
        })
        Write-Warning ("Failed: {0} | {1}" -f $SiteUrl,$_.Exception.Message)
    }
}
Write-Progress -Activity "Reading SharePoint Recycle Bins" -Completed
if(-not (Test-Path -LiteralPath $OutputFolder -PathType Container)){New-Item -Path $OutputFolder -ItemType Directory -Force | Out-Null}
$Report | Sort-Object Status,SiteName | Export-Csv -Path $OutputFile -NoTypeInformation -Encoding UTF8
$SuccessCount=@($Report | Where-Object Status -eq "Success").Count
$FailedCount=@($Report | Where-Object Status -eq "Failed").Count
$TotalRecycleBinGB=[math]::Round((($Report | Where-Object Status -eq "Success" | Measure-Object -Property TotalRecycleBinSizeGB -Sum).Sum),4)
Write-Host ""
Write-Host "Report completed." -ForegroundColor Green
Write-Host ("Sites processed : {0}" -f $Report.Count)
Write-Host ("Successful      : {0}" -f $SuccessCount)
Write-Host ("Failed          : {0}" -f $FailedCount)
Write-Host ("Tenant total GB : {0}" -f $TotalRecycleBinGB)
Write-Host ("CSV output      : {0}" -f $OutputFile) -ForegroundColor Green
$Report | Sort-Object TotalRecycleBinSizeGB -Descending | Select-Object SiteName,FirstStageSizeGB,SecondStageSizeGB,TotalRecycleBinSizeGB,Status | Format-Table -AutoSize
