<#
.SYNOPSIS
    Inventário de máquina Windows com relatório HTML e alertas de saúde.

.DESCRIPTION
    Coleta informações de hardware, sistema operacional, discos e programas
    instalados, verifica a saúde da máquina (disco, memória, atualizações,
    antivírus, tempo ligado) e gera um relatório HTML.

.PARAMETER OutputPath
    Pasta onde o relatório será salvo. Padrão: .\relatorios

.PARAMETER Abrir
    Abre o relatório no navegador ao terminar.

.PARAMETER Demo
    Gera o relatório com dados fictícios (útil para prints e demonstrações),
    sem expor informações reais da máquina.

.EXAMPLE
    .\Inventario.ps1 -Abrir
#>
[CmdletBinding()]
param(
    [string]$OutputPath,
    [switch]$Abrir,
    [switch]$Demo
)

$ErrorActionPreference = 'Stop'

# Pasta padrão: .\relatorios ao lado do script
if (-not $OutputPath) {
    $pastaScript = Split-Path -Parent $MyInvocation.MyCommand.Path
    $OutputPath = Join-Path $pastaScript 'relatorios'
}

# ---------------------------------------------------------------------------
# Limites usados nos alertas (ajuste aqui)
# ---------------------------------------------------------------------------
$Limites = @{
    DiscoAviso       = 80   # % de uso do disco para aviso
    DiscoCritico     = 90   # % de uso do disco para crítico
    MemoriaAviso     = 85   # % de uso da RAM para aviso
    DiasSemUpdate    = 45   # dias sem atualização do Windows
    DiasLigado       = 14   # dias sem reiniciar
}

# ---------------------------------------------------------------------------
# Funções de coleta
# ---------------------------------------------------------------------------

function Get-InfoSistema {
    $cs  = Get-CimInstance Win32_ComputerSystem
    $os  = Get-CimInstance Win32_OperatingSystem
    $bios = Get-CimInstance Win32_BIOS

    [pscustomobject]@{
        Computador     = $cs.Name
        Usuario        = $cs.UserName
        Fabricante     = $cs.Manufacturer
        Modelo         = $cs.Model
        NumeroSerie    = $bios.SerialNumber
        Sistema        = $os.Caption
        Versao         = "$($os.Version) (build $($os.BuildNumber))"
        Arquitetura    = $os.OSArchitecture
        Instalado      = $os.InstallDate
        UltimoBoot     = $os.LastBootUpTime
        DiasLigado     = [math]::Round(((Get-Date) - $os.LastBootUpTime).TotalDays, 1)
        MemoriaTotalGB = [math]::Round($os.TotalVisibleMemorySize / 1MB, 1)
        MemoriaLivreGB = [math]::Round($os.FreePhysicalMemory / 1MB, 1)
    }
}

function Get-InfoCpu {
    Get-CimInstance Win32_Processor | ForEach-Object {
        [pscustomobject]@{
            Nome     = $_.Name.Trim()
            Nucleos  = $_.NumberOfCores
            Threads  = $_.NumberOfLogicalProcessors
            UsoAtual = $_.LoadPercentage
        }
    }
}

function Get-InfoGpu {
    Get-CimInstance Win32_VideoController | ForEach-Object {
        [pscustomobject]@{
            Nome   = $_.Name
            Driver = $_.DriverVersion
        }
    }
}

function Get-InfoDiscos {
    # DriveType 3 = disco local
    Get-CimInstance Win32_LogicalDisk -Filter 'DriveType=3' | ForEach-Object {
        $total = [math]::Round($_.Size / 1GB, 1)
        $livre = [math]::Round($_.FreeSpace / 1GB, 1)
        $uso   = if ($_.Size) { [math]::Round((1 - $_.FreeSpace / $_.Size) * 100) } else { 0 }
        [pscustomobject]@{
            Unidade = $_.DeviceID
            Nome    = $_.VolumeName
            TotalGB = $total
            LivreGB = $livre
            UsoPct  = $uso
        }
    }
}

function Get-ProgramasInstalados {
    # Programas ficam registrados nestas chaves (64 bits, 32 bits e do usuário)
    $chaves = @(
        'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    Get-ItemProperty $chaves -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -and -not $_.SystemComponent } |
        Select-Object @{n='Nome';e={$_.DisplayName}},
                      @{n='Versao';e={$_.DisplayVersion}},
                      @{n='Fabricante';e={$_.Publisher}} |
        Sort-Object Nome -Unique
}

function Get-UltimaAtualizacao {
    $hotfix = Get-HotFix -ErrorAction SilentlyContinue |
        Where-Object InstalledOn |
        Sort-Object InstalledOn -Descending |
        Select-Object -First 1
    if ($hotfix) { $hotfix.InstalledOn } else { $null }
}

function Get-Antivirus {
    # SecurityCenter2 só existe em versões desktop do Windows
    try {
        Get-CimInstance -Namespace root/SecurityCenter2 -ClassName AntiVirusProduct | ForEach-Object {
            # productState é um número; em hexadecimal, o 2º byte indica ligado
            # e o 3º indica se as definições estão atualizadas
            $hex = '{0:x6}' -f $_.productState
            [pscustomobject]@{
                Nome        = $_.displayName
                Ativo       = $hex.Substring(2, 2) -in '10', '11'
                Atualizado  = $hex.Substring(4, 2) -eq '00'
            }
        }
    } catch {
        @()
    }
}

# ---------------------------------------------------------------------------
# Verificação de saúde: devolve uma lista de alertas
# ---------------------------------------------------------------------------

function New-Alerta([string]$Nivel, [string]$Mensagem) {
    [pscustomobject]@{ Nivel = $Nivel; Mensagem = $Mensagem }
}

function Test-Saude {
    param($Sistema, $Discos, $UltimaAtualizacao, $Antivirus)

    $alertas = @()

    foreach ($d in $Discos) {
        if ($d.UsoPct -ge $Limites.DiscoCritico) {
            $alertas += New-Alerta 'critico' "Disco $($d.Unidade) com $($d.UsoPct)% de uso (apenas $($d.LivreGB) GB livres)."
        } elseif ($d.UsoPct -ge $Limites.DiscoAviso) {
            $alertas += New-Alerta 'aviso' "Disco $($d.Unidade) com $($d.UsoPct)% de uso."
        }
    }

    $usoRam = [math]::Round((1 - $Sistema.MemoriaLivreGB / $Sistema.MemoriaTotalGB) * 100)
    if ($usoRam -ge $Limites.MemoriaAviso) {
        $alertas += New-Alerta 'aviso' "Memória RAM em $usoRam% de uso no momento da coleta."
    }

    if (-not $UltimaAtualizacao) {
        $alertas += New-Alerta 'aviso' 'Não foi possível identificar a última atualização do Windows.'
    } else {
        $dias = [math]::Floor(((Get-Date) - $UltimaAtualizacao).TotalDays)
        if ($dias -gt $Limites.DiasSemUpdate) {
            $alertas += New-Alerta 'critico' "Windows sem atualização há $dias dias (última em $($UltimaAtualizacao.ToString('dd/MM/yyyy')))."
        }
    }

    if (-not $Antivirus) {
        $alertas += New-Alerta 'critico' 'Nenhum antivírus detectado.'
    } elseif (-not ($Antivirus | Where-Object Ativo)) {
        $alertas += New-Alerta 'critico' 'Antivírus instalado, mas desativado.'
    } elseif (-not ($Antivirus | Where-Object { $_.Ativo -and $_.Atualizado })) {
        $alertas += New-Alerta 'aviso' 'Definições do antivírus desatualizadas.'
    }

    if ($Sistema.DiasLigado -gt $Limites.DiasLigado) {
        $alertas += New-Alerta 'aviso' "Máquina ligada há $($Sistema.DiasLigado) dias sem reiniciar."
    }

    $alertas
}

# ---------------------------------------------------------------------------
# Relatório HTML
# ---------------------------------------------------------------------------

function ConvertTo-Html-Seguro([string]$texto) {
    # Evita que nomes com < > & quebrem o HTML
    [System.Net.WebUtility]::HtmlEncode($texto)
}

function New-RelatorioHtml {
    param($Sistema, $Cpu, $Gpu, $Discos, $Programas, $UltimaAtualizacao, $Antivirus, $Alertas)

    $e = { param($t) ConvertTo-Html-Seguro $t }
    $data = Get-Date -Format 'dd/MM/yyyy HH:mm'

    # Resumo de saúde no topo
    $criticos = @($Alertas | Where-Object Nivel -eq 'critico').Count
    $avisos   = @($Alertas | Where-Object Nivel -eq 'aviso').Count
    if ($criticos) { $statusClasse = 'critico'; $statusTexto = "$criticos problema(s) crítico(s)" }
    elseif ($avisos) { $statusClasse = 'aviso'; $statusTexto = "$avisos aviso(s)" }
    else { $statusClasse = 'ok'; $statusTexto = 'Tudo certo' }

    $htmlAlertas = if ($Alertas) {
        ($Alertas | ForEach-Object { "<li class='$($_.Nivel)'>$(& $e $_.Mensagem)</li>" }) -join "`n"
    } else { "<li class='ok'>Nenhum problema encontrado.</li>" }

    $htmlDiscos = ($Discos | ForEach-Object {
        $cls = if ($_.UsoPct -ge $Limites.DiscoCritico) { 'critico' } elseif ($_.UsoPct -ge $Limites.DiscoAviso) { 'aviso' } else { 'ok' }
        @"
<div class='disco'>
  <div class='disco-top'><strong>$($_.Unidade)</strong> $(& $e $_.Nome)<span>$($_.LivreGB) GB livres de $($_.TotalGB) GB</span></div>
  <div class='barra'><div class='$cls' style='width:$($_.UsoPct)%'></div></div>
</div>
"@
    }) -join "`n"

    $usoRam = [math]::Round((1 - $Sistema.MemoriaLivreGB / $Sistema.MemoriaTotalGB) * 100)
    $cpuTxt = ($Cpu | ForEach-Object { "$(& $e $_.Nome) &middot; $($_.Nucleos) núcleos / $($_.Threads) threads" }) -join '<br>'
    $gpuTxt = ($Gpu | ForEach-Object { & $e $_.Nome }) -join '<br>'
    $avTxt  = if ($Antivirus) {
        ($Antivirus | ForEach-Object {
            $st = if ($_.Ativo) { 'ativo' } else { 'desativado' }
            "$(& $e $_.Nome) ($st)"
        }) -join '<br>'
    } else { 'não detectado' }
    $updTxt = if ($UltimaAtualizacao) { $UltimaAtualizacao.ToString('dd/MM/yyyy') } else { 'desconhecida' }

    $linhasProgramas = ($Programas | ForEach-Object {
        "<tr><td>$(& $e $_.Nome)</td><td>$(& $e $_.Versao)</td><td>$(& $e $_.Fabricante)</td></tr>"
    }) -join "`n"

    @"
<!DOCTYPE html>
<html lang="pt-BR">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>Inventário - $(& $e $Sistema.Computador)</title>
<style>
  :root { --bg:#0d1117; --card:#161b22; --borda:#30363d; --texto:#c9d1d9; --fraco:#8b949e;
          --ok:#3fb950; --aviso:#d29922; --critico:#f85149; --link:#58a6ff;
          --mono: Consolas, "Cascadia Code", monospace; }
  * { box-sizing:border-box; margin:0; padding:0; }
  body { background:var(--bg); color:var(--texto); font-family:"Segoe UI", system-ui, sans-serif; line-height:1.5; padding:24px 16px; }
  main { max-width:1000px; margin:0 auto; }
  header { display:flex; justify-content:space-between; align-items:flex-end; flex-wrap:wrap; gap:12px; margin-bottom:24px; }
  h1 { font-family:var(--mono); font-size:1.6rem; color:#fff; }
  h1 span { color:var(--ok); }
  .meta { color:var(--fraco); font-family:var(--mono); font-size:.85rem; }
  h2 { font-family:var(--mono); font-size:1rem; color:var(--fraco); margin:28px 0 12px; }
  h2::before { content:"# "; color:var(--ok); }
  .status { padding:16px 20px; border-radius:8px; border:1px solid; font-weight:600; font-size:1.1rem; }
  .status.ok { color:var(--ok); border-color:var(--ok); background:rgba(63,185,80,.08); }
  .status.aviso { color:var(--aviso); border-color:var(--aviso); background:rgba(210,153,34,.08); }
  .status.critico { color:var(--critico); border-color:var(--critico); background:rgba(248,81,73,.08); }
  ul.alertas { list-style:none; margin-top:12px; display:grid; gap:8px; }
  ul.alertas li { background:var(--card); border:1px solid var(--borda); border-left:4px solid; border-radius:6px; padding:10px 14px; }
  ul.alertas li.critico { border-left-color:var(--critico); }
  ul.alertas li.aviso { border-left-color:var(--aviso); }
  ul.alertas li.ok { border-left-color:var(--ok); }
  .grid { display:grid; grid-template-columns:repeat(auto-fit, minmax(280px,1fr)); gap:12px; }
  .card { background:var(--card); border:1px solid var(--borda); border-radius:8px; padding:16px; }
  .card dt { color:var(--fraco); font-size:.8rem; font-family:var(--mono); }
  .card dd { margin-bottom:10px; overflow-wrap:anywhere; }
  .disco { background:var(--card); border:1px solid var(--borda); border-radius:8px; padding:14px 16px; margin-bottom:10px; }
  .disco-top { display:flex; gap:8px; align-items:baseline; flex-wrap:wrap; margin-bottom:8px; }
  .disco-top span { margin-left:auto; color:var(--fraco); font-size:.85rem; }
  .barra { height:10px; background:#21262d; border-radius:5px; overflow:hidden; }
  .barra div { height:100%; border-radius:5px; }
  .barra .ok { background:var(--ok); } .barra .aviso { background:var(--aviso); } .barra .critico { background:var(--critico); }
  input { width:100%; padding:10px 12px; margin-bottom:10px; background:var(--card); color:var(--texto); border:1px solid var(--borda); border-radius:6px; font-size:.95rem; }
  .tabela { overflow-x:auto; border:1px solid var(--borda); border-radius:8px; max-height:480px; }
  table { width:100%; border-collapse:collapse; font-size:.9rem; }
  th { position:sticky; top:0; background:#21262d; text-align:left; padding:8px 12px; font-family:var(--mono); font-size:.8rem; color:var(--fraco); }
  td { padding:6px 12px; border-top:1px solid var(--borda); }
  footer { margin-top:32px; color:var(--fraco); font-size:.8rem; font-family:var(--mono); text-align:center; }
</style>
</head>
<body>
<main>
  <header>
    <h1><span>&gt;</span> $(& $e $Sistema.Computador)</h1>
    <div class="meta">coletado em $data</div>
  </header>

  <div class="status $statusClasse">$statusTexto</div>
  <ul class="alertas">
$htmlAlertas
  </ul>

  <h2>sistema</h2>
  <div class="grid">
    <dl class="card">
      <dt>sistema operacional</dt><dd>$(& $e $Sistema.Sistema) ($(& $e $Sistema.Arquitetura))</dd>
      <dt>versão</dt><dd>$(& $e $Sistema.Versao)</dd>
      <dt>última atualização</dt><dd>$updTxt</dd>
      <dt>antivírus</dt><dd>$avTxt</dd>
    </dl>
    <dl class="card">
      <dt>fabricante / modelo</dt><dd>$(& $e $Sistema.Fabricante) $(& $e $Sistema.Modelo)</dd>
      <dt>número de série</dt><dd>$(& $e $Sistema.NumeroSerie)</dd>
      <dt>usuário logado</dt><dd>$(& $e $Sistema.Usuario)</dd>
      <dt>ligado há</dt><dd>$($Sistema.DiasLigado) dias</dd>
    </dl>
    <dl class="card">
      <dt>processador</dt><dd>$cpuTxt</dd>
      <dt>memória RAM</dt><dd>$($Sistema.MemoriaTotalGB) GB ($usoRam% em uso)</dd>
      <dt>placa de vídeo</dt><dd>$gpuTxt</dd>
    </dl>
  </div>

  <h2>discos</h2>
$htmlDiscos

  <h2>programas instalados ($(@($Programas).Count))</h2>
  <input id="busca" type="search" placeholder="Filtrar programas...">
  <div class="tabela">
    <table>
      <thead><tr><th>nome</th><th>versão</th><th>fabricante</th></tr></thead>
      <tbody id="programas">
$linhasProgramas
      </tbody>
    </table>
  </div>

  <footer>gerado por Inventario.ps1</footer>
</main>
<script>
  document.getElementById('busca').addEventListener('input', function () {
    var termo = this.value.toLowerCase();
    document.querySelectorAll('#programas tr').forEach(function (tr) {
      tr.style.display = tr.textContent.toLowerCase().indexOf(termo) >= 0 ? '' : 'none';
    });
  });
</script>
</body>
</html>
"@
}

# ---------------------------------------------------------------------------
# Execução principal
# ---------------------------------------------------------------------------

if ($Demo) {
    Write-Host 'Modo demonstração: usando dados fictícios.' -ForegroundColor Cyan
    $hoje = Get-Date
    $sistema = [pscustomobject]@{
        Computador = 'FIN-PC-014'; Usuario = 'EMPRESA\joao.silva'
        Fabricante = 'Dell Inc.'; Modelo = 'OptiPlex 3080'; NumeroSerie = 'ABC1D23'
        Sistema = 'Microsoft Windows 10 Pro'; Versao = '10.0.19045 (build 19045)'; Arquitetura = '64 bits'
        Instalado = $hoje.AddYears(-3); UltimoBoot = $hoje.AddDays(-21); DiasLigado = 21
        MemoriaTotalGB = 8; MemoriaLivreGB = 0.9
    }
    $cpu = [pscustomobject]@{ Nome = 'Intel(R) Core(TM) i5-10500 CPU @ 3.10GHz'; Nucleos = 6; Threads = 12; UsoAtual = 35 }
    $gpu = [pscustomobject]@{ Nome = 'Intel(R) UHD Graphics 630'; Driver = '27.20.100.9168' }
    $discos = @(
        [pscustomobject]@{ Unidade = 'C:'; Nome = 'Sistema'; TotalGB = 237.9; LivreGB = 14.2; UsoPct = 94 }
        [pscustomobject]@{ Unidade = 'D:'; Nome = 'Dados'; TotalGB = 931.5; LivreGB = 512.8; UsoPct = 45 }
    )
    $programas = @(
        @('7-Zip 23.01 (x64)', '23.01', 'Igor Pavlov'),
        @('Adobe Acrobat Reader', '24.001.20604', 'Adobe'),
        @('AnyDesk', '8.0.9', 'AnyDesk Software GmbH'),
        @('Google Chrome', '120.0.6099.130', 'Google LLC'),
        @('Microsoft 365 - pt-br', '16.0.17126', 'Microsoft Corporation'),
        @('Microsoft Teams', '1.6.00.33567', 'Microsoft Corporation'),
        @('Mozilla Firefox (x64 pt-BR)', '121.0', 'Mozilla'),
        @('Notepad++ (64-bit x64)', '8.6', 'Notepad++ Team'),
        @('Power BI Desktop (x64)', '2.124.1052.0', 'Microsoft Corporation'),
        @('VLC media player', '3.0.20', 'VideoLAN')
    ) | ForEach-Object { [pscustomobject]@{ Nome = $_[0]; Versao = $_[1]; Fabricante = $_[2] } }
    $update    = $hoje.AddDays(-67)
    $antivirus = [pscustomobject]@{ Nome = 'Windows Defender'; Ativo = $true; Atualizado = $false }
} else {
    Write-Host 'Coletando informações da máquina...' -ForegroundColor Cyan
    $sistema   = Get-InfoSistema
    $cpu       = Get-InfoCpu
    $gpu       = Get-InfoGpu
    $discos    = Get-InfoDiscos
    $programas = Get-ProgramasInstalados
    $update    = Get-UltimaAtualizacao
    $antivirus = Get-Antivirus
}

$alertas   = Test-Saude -Sistema $sistema -Discos $discos -UltimaAtualizacao $update -Antivirus $antivirus

$html = New-RelatorioHtml -Sistema $sistema -Cpu $cpu -Gpu $gpu -Discos $discos -Programas $programas `
                          -UltimaAtualizacao $update -Antivirus $antivirus -Alertas $alertas

if (-not (Test-Path $OutputPath)) { New-Item -ItemType Directory -Path $OutputPath | Out-Null }
$arquivo = Join-Path $OutputPath ("inventario-{0}-{1}.html" -f $sistema.Computador, (Get-Date -Format 'yyyyMMdd-HHmm'))
[System.IO.File]::WriteAllText($arquivo, $html, [System.Text.UTF8Encoding]::new($false))

# Resumo no terminal
foreach ($a in $alertas) {
    $cor = if ($a.Nivel -eq 'critico') { 'Red' } else { 'Yellow' }
    Write-Host "[$($a.Nivel.ToUpper())] $($a.Mensagem)" -ForegroundColor $cor
}
if (-not $alertas) { Write-Host 'Nenhum problema encontrado.' -ForegroundColor Green }
Write-Host "Relatório salvo em: $arquivo" -ForegroundColor Green

if ($Abrir) { Start-Process $arquivo }
