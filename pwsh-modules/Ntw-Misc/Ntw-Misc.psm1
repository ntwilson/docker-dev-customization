$script:MssqlCredentialCache = @{}

function Get-KeyVaultSecret {
  param (
    [string][Parameter(Mandatory=$True)]$VaultName,
    [string][Parameter(Mandatory=$True)]$Name
  )

  $value = az keyvault secret show --vault-name $VaultName --name $Name --query value --output tsv
  # NATIVE COMMANDS DON'T THROW ON FAILURE, SO CHECK THE EXIT CODE OR AN EMPTY SECRET GETS CACHED
  if ($LASTEXITCODE -ne 0) {
    throw "Failed to read secret '$Name' from key vault '$VaultName'"
  }
  return $value
}

function Get-MssqlArguments {
  param (
    [string]$Server,
    [string]$Database
  )

  if ($Server -match "mssql03") {
    if (-not $script:MssqlCredentialCache.ContainsKey("mssql03")) {
      $script:MssqlCredentialCache["mssql03"] = @{
        Server = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL03-SERVER
        User   = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL03-USER
      }
    }
    $creds = $script:MssqlCredentialCache["mssql03"]
    $pass = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL03-PASSWORD
    return @{ ServerInstance = $creds.Server; Username = $creds.User; Password = $pass; Database = $Database; TrustServerCertificate = $true }
  } elseif ($Server -match "mssql04") {
    if (-not $script:MssqlCredentialCache.ContainsKey("mssql04")) {
      $script:MssqlCredentialCache["mssql04"] = @{
        Server = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL04-SERVER
        User   = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL04-USER
      }
    }
    $creds = $script:MssqlCredentialCache["mssql04"]
    $pass = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL04-PASSWORD
    return @{ ServerInstance = $creds.Server; Username = $creds.User; Password = $pass; Database = $Database; TrustServerCertificate = $true }
  } elseif ($Server -match "azure" -or [string]::IsNullOrEmpty($Server)) {
    if (-not $script:MssqlCredentialCache.ContainsKey("azure")) {
      $script:MssqlCredentialCache["azure"] = @{
        Server = Get-KeyVaultSecret -VaultName MeaCore -Name DB-SERVER
      }
    }
    $resolvedServer = $script:MssqlCredentialCache["azure"].Server
    return @{ ConnectionString = "Server=$resolvedServer; Authentication=Active Directory Default; Database=$Database;" }
  } else {
    return @{ ConnectionString = "Server=$Server; Authentication=Active Directory Default; Database=$Database;" }
  }
}

function Mssql-Cli {
  param (
    [string][Parameter(Mandatory=$True)]$Database,
    [String]$Server=$env:DB_SERVER_ADDRESS,
    [string]$Query,
    [string]$InputScript,
    $Variable
  )

  $arguments = Get-MssqlArguments -Server $Server -Database $Database

  if ($Query) {
    $arguments.Add("Query", $Query)
  } elseif ($InputScript) {
    $arguments.Add("InputFile", $InputScript)
  } else {
    Write-Error "Must have either a Query or an InputScript provided"
  }

  if ($Variable) {
    $arguments.Add("Variable", $Variable)
  }

  $arguments.Add("Verbose", $true)

  try {
    Invoke-SqlCmd @arguments
  } catch {
    Write-Error "Error executing ``Invoke-SqlCmd $arguments``"
    Write-Error $_
  }
}

function Mssql-CliTables {
  param (
    [string][Parameter(Mandatory=$True)]$Database,
    [String]$Server=$env:DB_SERVER_ADDRESS
  )

  $arguments = Get-MssqlArguments -Server $Server -Database $Database
  $arguments.Add("Query", "exec sp_tables")
  $arguments.Add("Verbose", $true)

  try {
    Invoke-SqlCmd @arguments | Where-Object { $_.table_owner -match 'dbo' } | ForEach-Object table_name
  } catch {
    Write-Error "Error executing ``Invoke-SqlCmd $arguments``"
    Write-Error $_
  }
}

function Mssql-CliIndexes {
  param (
    [string][Parameter(Mandatory=$True)]$Database,
    [String]$Server=$env:DB_SERVER_ADDRESS,
    [string]$TableName
  )

  $arguments = Get-MssqlArguments -Server $Server -Database $Database
  $arguments.Add("Query", "exec sp_statistics $TableName")
  $arguments.Add("Verbose", $true)

  try {
    Invoke-SqlCmd @arguments | Select-Object -Property index_name,type,column_name,seq_in_index | Format-Table
  } catch {
    Write-Error "Error executing ``Invoke-SqlCmd $arguments``"
    Write-Error $_
  }
}

function Mssql-CliFKs {
  param (
    [string][Parameter(Mandatory=$True)]$Database,
    [String]$Server=$env:DB_SERVER_ADDRESS,
    [string]$OnTable,
    [string]$ToTable
  )

  $arguments = Get-MssqlArguments -Server $Server -Database $Database
  $arguments.Add("Verbose", $true)

  try {
    if ($OnTable) {
      $arguments.Add("Query", "exec sp_fkeys @fktable_name=$OnTable")
      Invoke-SqlCmd @arguments | Select-Object -Property fk_name,fkcolumn_name,pktable_name,pkcolumn_name,key_seq | Format-Table
    } else {
      $arguments.Add("Query", "exec sp_fkeys @pktable_name=$ToTable")
      Invoke-SqlCmd @arguments | Select-Object -Property fk_name,pkcolumn_name,fktable_name,fkcolumn_name,key_seq | Format-Table
    }
  } catch {
    Write-Error "Error executing ``Invoke-SqlCmd $arguments``"
    Write-Error $_
  }
}

function Fps-For {
  param ([String][Parameter(Mandatory=$True)] $UtilSearchTerm)
  $results = sqlcmd -S $env:DB_SERVER_ADDRESS -d Hub -G -i "$PSScriptRoot/fcst-points.sql" -W -s ',' -v util=$UtilSearchTerm

  $parsed = @($results | Select-Object -First 1) + @($results | Select-Object -Skip 2)
  $parsed | ConvertFrom-Csv | Format-Table
}

function Sqlcmd-WithAuth {
  param ([String]$Server=$env:DB_SERVER_ADDRESS, [parameter(ValueFromRemainingArguments = $true)][string[]]$Passthrough)

  if ($Server -match "mssql03") {
    if (-not $script:MssqlCredentialCache.ContainsKey("mssql03")) {
      $script:MssqlCredentialCache["mssql03"] = @{
        Server = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL03-SERVER
        User   = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL03-USER
      }
    }
    $creds = $script:MssqlCredentialCache["mssql03"]
    $pass = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL03-PASSWORD
    $arguments = @("-S", $creds.Server, "-U", $creds.User, "-P", $pass) + $Passthrough
  } elseif ($Server -match "mssql04") {
    if (-not $script:MssqlCredentialCache.ContainsKey("mssql04")) {
      $script:MssqlCredentialCache["mssql04"] = @{
        Server = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL04-SERVER
        User   = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL04-USER
      }
    }
    $creds = $script:MssqlCredentialCache["mssql04"]
    $pass = Get-KeyVaultSecret -VaultName MeaOnPrem -Name MSSQL04-PASSWORD
    $arguments = @("-S", $creds.Server, "-U", $creds.User, "-P", $pass) + $Passthrough
  } else {
    $arguments = $Passthrough
  }

  sqlcmd $arguments
}

function beep {
  [Console]::Beep()
}
