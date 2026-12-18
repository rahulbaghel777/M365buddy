#requires -Modules PnP.PowerShell
# READ-ONLY: OneDrive Site Collection Administrator audit.
$TenantName="YOUR-TENANT.onmicrosoft.com"
$TenantAdminUrl="https://YOUR-TENANT-admin.sharepoint.com"
$ClientId="YOUR-ENTRA-APP-CLIENT-ID"
$CertificatePath="C:\Certificates\SharePointAutomationCert.pfx"
$TargetUser="user@contoso.com"
$OutDir=Join-Path $env:USERPROFILE "Downloads\OneDrive-SCA-Audit"
$Retries=3
New-Item -Path $OutDir -ItemType Directory -Force | Out-Null
if (!(Test-Path $CertificatePath)) { throw "Certificate not found: $CertificatePath" }
Import-Module PnP.PowerShell -ErrorAction Stop
$Target=$TargetUser.Trim().ToLowerInvariant()
$Password=Read-Host "Enter PFX password" -AsSecureString
function Test-Target($u,$target) {
  foreach($v in @($u.Email,$u.UserPrincipalName,$u.LoginName)) {
    if([string]::IsNullOrWhiteSpace([string]$v)){continue}
    $v=([string]$v).Trim().ToLowerInvariant()
    if($v -eq $target){return $true}
    if($v.Contains("|") -and (($v -split '\|')[-1] -eq $target)){return $true}
  }
  return $false
}
$all=[System.Collections.Generic.List[object]]::new()
$matches=[System.Collections.Generic.List[object]]::new()
$errors=[System.Collections.Generic.List[object]]::new()
$admin=$null
try {
  $admin=Connect-PnPOnline -Url $TenantAdminUrl -ClientId $ClientId -Tenant $TenantName -CertificatePath $CertificatePath -CertificatePassword $Password -ReturnConnection -ErrorAction Stop
  $sites=@(Get-PnPTenantSite -IncludeOneDriveSites -Filter "Url -like '-my.sharepoint.com/personal/'" -Connection $admin -ErrorAction Stop)
  if(!$sites.Count){throw "No OneDrive sites returned. Check tenant access and filter."}
  $i=0
  foreach($site in $sites) {
    $i++; $conn=$null; $ok=$false; $err=$null
    Write-Progress -Activity "Auditing OneDrive SCA" -Status "$i of $($sites.Count): $($site.Url)" -PercentComplete (($i/$sites.Count)*100)
    for($try=1;$try -le $Retries;$try++) {
      try {
        $conn=Connect-PnPOnline -Url $site.Url -ClientId $ClientId -Tenant $TenantName -CertificatePath $CertificatePath -CertificatePassword $Password -ReturnConnection -ErrorAction Stop
        $admins=@(Get-PnPSiteCollectionAdmin -Connection $conn -ErrorAction Stop)
        $found=@($admins | Where-Object { Test-Target $_ $Target })
        if($found.Count) {
          foreach($a in $found) {
            $row=[pscustomobject]@{OneDriveOwner=$site.Owner;OneDriveUrl=$site.Url;TargetUser=$TargetUser;AdminName=$a.Title;AdminEmail=$a.Email;LoginName=$a.LoginName;IsSiteAdmin=$true;Result="MATCH - SCA FOUND";CheckedOn=Get-Date}
            $matches.Add($row);$all.Add($row)
          }
        } else {
          $all.Add([pscustomobject]@{OneDriveOwner=$site.Owner;OneDriveUrl=$site.Url;TargetUser=$TargetUser;AdminName="";AdminEmail="";LoginName="";IsSiteAdmin=$false;Result="NO SCA MATCH";CheckedOn=Get-Date})
        }
        $ok=$true;break
      } catch {
        $err=$_.Exception.Message
        if($try -lt $Retries){Start-Sleep -Seconds (5*$try)}
      } finally {
        if($conn){Disconnect-PnPOnline -Connection $conn -ErrorAction SilentlyContinue;$conn=$null}
      }
    }
    if(!$ok) {
      $row=[pscustomobject]@{OneDriveOwner=$site.Owner;OneDriveUrl=$site.Url;TargetUser=$TargetUser;Error=$err;Result="UNVERIFIED - ERROR";CheckedOn=Get-Date}
      $errors.Add($row);$all.Add($row);Write-Warning "$($site.Url): $err"
    }
    if(($i%100)-eq 0){$all|Export-Csv (Join-Path $OutDir "OneDrive-SCA-Checkpoint.csv") -NoTypeInformation -Encoding UTF8}
  }
} finally { if($admin){Disconnect-PnPOnline -Connection $admin -ErrorAction SilentlyContinue} }
$all|Export-Csv (Join-Path $OutDir "OneDrive-SCA-Full-Audit.csv") -NoTypeInformation -Encoding UTF8
$matches|Export-Csv (Join-Path $OutDir "OneDrive-SCA-Matches.csv") -NoTypeInformation -Encoding UTF8
$errors|Export-Csv (Join-Path $OutDir "OneDrive-SCA-Errors.csv") -NoTypeInformation -Encoding UTF8
Write-Host "Scanned: $($sites.Count) | Matches: $($matches.Count) | Errors: $($errors.Count)" -ForegroundColor Cyan
Write-Host "Reports saved to $OutDir. No permissions were changed." -ForegroundColor Green
