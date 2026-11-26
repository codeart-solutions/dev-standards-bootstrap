# Bootstrap autocontido do @codeart-solutions/dev-standards.
# Uso (após publicação do repo público; URL pinada por tag — ver BOOTSTRAP_PUBLIC_BASE):
#   irm https://raw.githubusercontent.com/codeart-solutions/dev-standards-bootstrap/v2.6.1/install.ps1 | iex
# Com argumentos:
#   & ([scriptblock]::Create((irm https://raw.githubusercontent.com/codeart-solutions/dev-standards-bootstrap/v2.6.1/install.ps1))) -WithEcc
#   & ([scriptblock]::Create((irm .../install.ps1))) -Version 2.6.1
#
# O token nunca vai para o argv. Validação via Invoke-WebRequest com header em objeto Hashtable.
# O wrapper & { param(...) } @args permite irm|iex e & (ScriptBlock) -WithEcc.

& {
[CmdletBinding()]
param(
  [switch]$WithEcc,
  [string]$Version,
  [Parameter(ValueFromRemainingArguments = $true)]
  [string[]]$RemainingArgs
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$PackageName = '@codeart-solutions/dev-standards'
# Troque $KitVersion junto com package.json / BOOTSTRAP_PUBLIC_BASE.
$KitVersion = '2.6.1'
$PackageMetaUrl = 'https://npm.pkg.github.com/@codeart-solutions%2fdev-standards'
$PackagesRegistry = 'https://npm.pkg.github.com'
$ScopeRegistryKey = '@codeart-solutions:registry'
$AuthTokenKey = '//npm.pkg.github.com/:_authToken'
$PatCreateUrl = 'https://github.com/settings/tokens/new?scopes=read:packages&description=codeart-dev-standards'

function Get-NpmrcPath {
  if ($env:npm_config_userconfig -and $env:npm_config_userconfig.Trim().Length -gt 0) {
    return $env:npm_config_userconfig
  }
  return (Join-Path $HOME '.npmrc')
}

function Get-RegistryStatusMessage {
  param([int]$Status)
  switch ($Status) {
    401 {
      return @(
        '401: token inválido ou sem a permissão read:packages.',
        "Crie um PAT classic só com read:packages em $PatCreateUrl e autorize o SSO da organização se ela pedir."
      ) -join [Environment]::NewLine
    }
    403 {
      return @(
        '403: SSO da organização não autorizado para este token, ou sem acesso ao pacote.',
        "Autorize o SSO do token na organização codeart-solutions e confira Read no pacote. PAT: $PatCreateUrl"
      ) -join [Environment]::NewLine
    }
    404 {
      return @(
        '404: sem acesso ao pacote ou escopo/registry errado.',
        "Confira se o token tem Read em $PackageName no GitHub Packages. PAT: $PatCreateUrl"
      ) -join [Environment]::NewLine
    }
    default {
      return "Falha ao validar o token no GitHub Packages (HTTP $Status). PAT: $PatCreateUrl"
    }
  }
}

function Normalize-PackageToken {
  param([AllowNull()][string]$Token)
  if ([string]::IsNullOrEmpty($Token)) { return '' }
  # Strip control + separator Unicode (ZWSP/NBSP/CRLF). Trim() alone leaves ZWSP → false 401.
  return [regex]::Replace($Token, '[\p{C}\p{Z}]', '')
}

function Test-PackageTokenFormat {
  param([AllowNull()][string]$Token)
  if ([string]::IsNullOrEmpty($Token)) { return $false }
  # Sem filtro de prefixo — classic, OAuth, installation e hex antigo (≥30).
  return [bool]($Token -match '^[A-Za-z0-9_]{30,}$')
}

function Read-NpmrcValue {
  param(
    [string]$Path,
    [string]$Key
  )
  if (-not (Test-Path -LiteralPath $Path)) { return $null }
  foreach ($line in Get-Content -LiteralPath $Path -ErrorAction SilentlyContinue) {
    $trimmed = $line.Trim()
    if (-not $trimmed -or $trimmed.StartsWith('#')) { continue }
    $prefix = "$Key="
    if ($trimmed.StartsWith($prefix)) {
      return (Normalize-PackageToken -Token $trimmed.Substring($prefix.Length))
    }
  }
  return $null
}

function Merge-UserNpmrc {
  param(
    [AllowNull()]
    [string]$Current,
    [Parameter(Mandatory = $true)]
    [string]$Token
  )
  $clean = Normalize-PackageToken -Token $Token
  $newline = if ($null -ne $Current -and $Current.Contains("`r`n")) { "`r`n" } else { "`n" }
  $kept = [System.Collections.Generic.List[string]]::new()
  if ($null -ne $Current -and $Current.Length -gt 0) {
    foreach ($line in ($Current -split "`r?`n", [System.StringSplitOptions]::None)) {
      $trimmed = $line.Trim()
      if (-not $trimmed) { continue }
      if ($trimmed.StartsWith("$ScopeRegistryKey=")) { continue }
      if ($trimmed.StartsWith("$AuthTokenKey=")) { continue }
      [void]$kept.Add($trimmed)
    }
  }
  [void]$kept.Add("$ScopeRegistryKey=$PackagesRegistry")
  [void]$kept.Add("$AuthTokenKey=$clean")
  return (($kept -join $newline) + $newline)
}

function Test-RegistryToken {
  param([Parameter(Mandatory = $true)][string]$Token)
  $clean = Normalize-PackageToken -Token $Token
  $headers = $null
  # Aspas/lixo que sobra após normalize → rejeita antes do IWR (FormatException vazava Bearer).
  if (-not (Test-PackageTokenFormat -Token $clean)) {
    $clean = $null
    throw 'Token em formato inválido (esperado [A-Za-z0-9_] com pelo menos 30 caracteres, sem aspas).'
  }
  # Bearer — mesmo scheme que npm usa para //registry/:_authToken (não Basic).
  # Accept alinhado ao npm; MaximumRedirection 0 evita strip do Authorization no redirect.
  $headers = @{
    Authorization = "Bearer $clean"
    Accept = 'application/vnd.npm.install-v1+json; q=1.0, application/json; q=0.8, */*'
  }
  try {
    $response = Invoke-WebRequest -Uri $PackageMetaUrl -Headers $headers -Method Get -UseBasicParsing -MaximumRedirection 0
    return [int]$response.StatusCode
  } catch {
    # StrictMode-safe: Response pode não existir (header inválido / rede).
    # Nunca relançar a exceção original — Message pode conter "Bearer <token>".
    $respProp = $_.Exception.PSObject.Properties['Response']
    if ($null -eq $respProp -or $null -eq $respProp.Value) {
      throw "Falha ao validar o token no GitHub Packages (sem resposta HTTP). PAT: $PatCreateUrl"
    }
    $resp = $respProp.Value
    try { return [int]$resp.StatusCode } catch { return [int]$resp.StatusCode.value__ }
  } finally {
    $clean = $null
    if ($null -ne $headers) { $headers.Clear() }
  }
}

function Read-GitHubToken {
  Write-Host -NoNewline 'Token do GitHub Packages (não será exibido): '
  $secure = Read-Host -AsSecureString
  # NetworkCredential: confiável em PS 5.1 e 7 (evita PtrToStringAuto / BSTR truncado).
  try {
    $plain = [System.Net.NetworkCredential]::new('', $secure).Password
  } finally {
    $secure.Dispose()
  }
  if ($null -eq $plain) { return '' }
  return (Normalize-PackageToken -Token $plain)
}

function Assert-NodeAvailable {
  $node = Get-Command node -ErrorAction SilentlyContinue
  $npx = Get-Command npx -ErrorAction SilentlyContinue
  if (-not $node) {
    throw 'Node.js 22+ é necessário. Instale em https://nodejs.org/ e rode de novo.'
  }
  if (-not $npx) {
    throw 'npx não encontrado. Reinstale o Node.js 22+ (inclui npm/npx) e rode de novo.'
  }
  $major = & node -p "process.versions.node.split('.')[0]"
  if ([int]$major -lt 22) {
    $ver = & node -v
    throw "Node.js 22+ é necessário (encontrado $ver). Atualize e rode de novo."
  }
}

function Save-UserNpmrc {
  param(
    [Parameter(Mandatory = $true)][string]$Path,
    [Parameter(Mandatory = $true)][string]$Token
  )
  $dir = Split-Path -Parent $Path
  if ($dir -and -not (Test-Path -LiteralPath $dir)) {
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
  }
  $current = $null
  if (Test-Path -LiteralPath $Path) {
    $current = Get-Content -LiteralPath $Path -Raw -ErrorAction SilentlyContinue
  }
  $merged = Merge-UserNpmrc -Current $current -Token $Token
  # Escrita atômica: tmp no mesmo diretório, depois move/replace.
  $utf8 = New-Object System.Text.UTF8Encoding $false
  $tmp = "$Path.tmp.$PID"
  try {
    [System.IO.File]::WriteAllText($tmp, $merged, $utf8)
    Move-Item -LiteralPath $tmp -Destination $Path -Force
  } finally {
    if (Test-Path -LiteralPath $tmp) {
      Remove-Item -LiteralPath $tmp -Force -ErrorAction SilentlyContinue
    }
  }
}

function Ensure-ScopeRegistry {
  param([Parameter(Mandatory = $true)][string]$Path)
  $existing = Read-NpmrcValue -Path $Path -Key $AuthTokenKey
  if (-not $existing) { return }
  try {
    Save-UserNpmrc -Path $Path -Token $existing
  } finally {
    $existing = $null
  }
}

function Build-InstallArgumentList {
  $list = [System.Collections.Generic.List[string]]::new()
  [void]$list.Add('install')
  if ($WithEcc) { [void]$list.Add('--with-ecc') }
  if ($Version) {
    [void]$list.Add('--version')
    [void]$list.Add($Version)
  }
  if ($RemainingArgs) {
    foreach ($a in $RemainingArgs) { [void]$list.Add($a) }
  }
  return , $list.ToArray()
}

function Test-ExistingAuthValid {
  param([string]$Path)
  $existing = Read-NpmrcValue -Path $Path -Key $AuthTokenKey
  if (-not $existing) { return $false }
  $registry = Read-NpmrcValue -Path $Path -Key $ScopeRegistryKey
  if ($registry -and $registry -ne $PackagesRegistry) { return $false }
  # Formato inválido / falha de rede → sem auth válida (segue para o prompt), igual ao sh.
  try {
    $code = Test-RegistryToken -Token $existing
    return ($code -eq 200 -or $code -eq 201 -or $code -eq 204)
  } catch {
    return $false
  } finally {
    $existing = $null
  }
}

function Invoke-KitInstall {
  $npxArgs = Build-InstallArgumentList
  Write-Host "Instalando ${PackageName}@${KitVersion}…"
  # Credencial vem do ~/.npmrc; nada de token no argv. Pin @KitVersion; CLI não pede de novo.
  & npx -y "${PackageName}@${KitVersion}" @npxArgs
  if ($LASTEXITCODE -ne 0) {
    throw "npx terminou com código $LASTEXITCODE."
  }
}

Assert-NodeAvailable
$npmrc = Get-NpmrcPath

if (Test-ExistingAuthValid -Path $npmrc) {
  Write-Host "Auth válida já presente em $npmrc; pulando o pedido de token."
  Ensure-ScopeRegistry -Path $npmrc
  Invoke-KitInstall
} else {
  $token = Read-GitHubToken
  if (-not $token) {
    throw 'Token vazio. Nada foi instalado.'
  }

  try {
    $status = Test-RegistryToken -Token $token
    if ($status -ne 200 -and $status -ne 201 -and $status -ne 204) {
      # throw (não exit): irm|iex continua no mesmo processo; exit mataria o host.
      throw (Get-RegistryStatusMessage -Status $status)
    }
    Save-UserNpmrc -Path $npmrc -Token $token
    Write-Host "Registry @codeart-solutions configurado em $npmrc."
  } finally {
    $token = $null
  }

  Invoke-KitInstall
}
} @args
