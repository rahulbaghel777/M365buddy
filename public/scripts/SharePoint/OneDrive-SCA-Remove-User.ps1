#requires -Modules PnP.PowerShell
# Removes ONLY the configured target user from SCA on OneDrives listed in reviewed match CSV.
$TenantName="YOUR-TENANT.onmicrosoft.com"
$ClientId="YOUR-ENTRA-APP-CLIENT-ID"
$CertificatePath="C:\Certificates\SharePointAutomationCert.pfx"
$TargetUser="user@contoso.com"
$InputFile=Join-Path $env:USERPROFILE "Downloads\OneDrive-SCA-Audit\OneDrive-SCA-Matches.csv"
$OutDir=Join-Path $env:USERPROFILE "Downloads\OneDrive-SCA-Removal"
$Retries=3
$ExecuteRemoval=$true # Set $false for dry run.
New-Item -Path $OutDir -ItemType Directory -Force | Out-Null
if(!(Test-Path $CertificatePath)){throw "Certificate not found: $CertificatePath"}
if(!(Test-Path $InputFile)){throw "Audit matches CSV not found: $InputFile"}
Import-Module PnP.PowerShell -ErrorAction Stop
$Target=$TargetUser.Trim().ToLowerInvariant()
$rows=@(Import-Csv $InputFile)
$sites=@($rows|Where-Object {$_.Result -eq "MATCH - SCA FOUND" -and $_.TargetUser -ieq $TargetUser -and $_.OneDriveUrl -like "https://*-my.sharepoint.com/personal/*"}|Select-Object -ExpandProperty OneDriveUrl -Unique)
if(!$sites.Count){throw "No confirmed matches for $TargetUser in the input CSV."}
Write-Host "Target: $TargetUser | OneDrives: $($sites.Count)" -ForegroundColor Yellow
if($ExecuteRemoval){
  $confirm=Read-Host "Type REMOVE $TargetUser to proceed"
  if($confirm -cne "REMOVE $TargetUser"){throw "Confirmation failed. No changes made."}
}else{Write-Host "DRY RUN: no changes will be made." -ForegroundColor Cyan}
$Password=Read-Host "Enter PFX password" -AsSecureString
function Test-Target($u,$target){
  foreach($v in @($u.Email,$u.UserPrincipalName,$u.LoginName)){
    if([string]::IsNullOrWhiteSpace([string]$v)){continue}
    $v=([string]$v).Trim().ToLowerInvariant()
    if($v -eq $target){return $true}
    if($v.Contains("|") -and (($v -split '\|')[-1] -eq $target)){return $true}
  }
  return $false
}
$results=[System.Collections.Generic.List[object]]::new()
$i=0
foreach($url in $sites){
  $i++;$status="Failed";$detail="";$conn=$null;$attempts=0
  Write-Progress -Activity "Removing target OneDrive SCA assignment" -Status "$i of $($sites.Count): $url" -PercentComplete (($i/$sites.Count)*100)
  for($try=1;$try -le $Retries;$try++){
    $attempts=$try
    try{
      $conn=Connect-PnPOnline -Url $url -ClientId $ClientId -Tenant $TenantName -CertificatePath $CertificatePath -CertificatePassword $Password -ReturnConnection -ErrorAction Stop
      $before=@(Get-PnPSiteCollectionAdmin -Connection $conn -ErrorAction Stop)
      $targetAdmins=@($before|Where-Object {Test-Target $_ $Target})
      if(!$targetAdmins.Count){$status="Already Not SCA";$detail="Target user not present in current SCA list.";break}
      if(!$ExecuteRemoval){$status="Dry Run - Removal Required";$detail="Target user confirmed; no change made.";break}
      # PnP removes only the identities explicitly supplied in -Owners.
      Remove-PnPSiteCollectionAdmin -Owners @($TargetUser) -Connection $conn -ErrorAction Stop
      $after=@(Get-PnPSiteCollectionAdmin -Connection $conn -ErrorAction Stop)
      $remaining=@($after|Where-Object {Test-Target $_ $Target})
      if(!$remaining.Count){$status="Successfully Removed - Verified";$detail="Target user no longer appears in SCA list."}
      else{$status="Removal Not Verified";$detail="Target user still appears after removal command."}
      break
    }catch{
      $detail=$_.Exception.Message
      if($try -lt $Retries){Start-Sleep -Seconds (5*$try)}else{$status="Failed"}
    }finally{
      if($conn){Disconnect-PnPOnline -Connection $conn -ErrorAction SilentlyContinue;$conn=$null}
    }
  }
  $results.Add([pscustomobject]@{OneDriveUrl=$url;TargetUser=$TargetUser;Status=$status;Attempts=$attempts;Details=$detail;CheckedOn=Get-Date})
  $results|Export-Csv (Join-Path $OutDir "OneDrive-SCA-Removal-Results.csv") -NoTypeInformation -Encoding UTF8
  if($status -eq "Successfully Removed - Verified"){Write-Host "REMOVED AND VERIFIED: $url" -ForegroundColor Green}
  elseif($status -eq "Already Not SCA"){Write-Host "ALREADY NOT SCA: $url" -ForegroundColor DarkGray}
  else{Write-Warning "$status : $url : $detail"}
}
Write-Progress -Activity "Removing target OneDrive SCA assignment" -Completed
Write-Host "Processed: $($results.Count) | Removed and verified: $(@($results|Where-Object Status -eq 'Successfully Removed - Verified').Count) | Errors: $(@($results|Where-Object Status -eq 'Failed').Count)" -ForegroundColor Cyan
Write-Host "Results: $(Join-Path $OutDir 'OneDrive-SCA-Removal-Results.csv')" -ForegroundColor Green
