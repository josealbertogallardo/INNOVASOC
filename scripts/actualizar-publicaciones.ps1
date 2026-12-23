<#
  Actualiza assets/js/publicaciones.js con las publicaciones nuevas (libros, artículos y capítulos)
  de los perfiles institucionales de los miembros del grupo.

  - Solo AÑADE publicaciones que no estén ya en la web (compara títulos normalizados y, para
    artículos y capítulos, año + fuente + página inicial, para no duplicar traducciones).
  - Para no saturar los portales, primero descarga solo los listados y después la ficha de cada
    publicación nueva, con una pausa entre peticiones.

  Uso (desde la carpeta del proyecto):
    powershell -ExecutionPolicy Bypass -File scripts\actualizar-publicaciones.ps1 -DryRun   # solo muestra lo nuevo
    powershell -ExecutionPolicy Bypass -File scripts\actualizar-publicaciones.ps1           # aplica los cambios
  Después, regenerar llms-full.txt con scripts\build-llms-full.ps1.
#>
param([switch]$DryRun, [int]$PausaMs = 1200)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
Add-Type -AssemblyName System.Web
$Root = Split-Path $PSScriptRoot -Parent
$JsFile = Join-Path $Root 'assets\js\publicaciones.js'
$utf8 = New-Object Text.UTF8Encoding $false

# Perfiles: portal de producción científica (UCA / UPO) o Prisma (US)
$Perfiles = @(
  @{ nombre = 'Jose Alberto Gallardo López';  tipo = 'portal'; base = 'https://produccioncientifica.uca.es'; id = 275549 }
  @{ nombre = 'Fernando López Noguero';       tipo = 'portal'; base = 'https://investiga.upo.es';           id = 158743 }
  @{ nombre = 'Juan Agustín Morón Marchena';  tipo = 'portal'; base = 'https://investiga.upo.es';           id = 160548 }
  @{ nombre = 'Irene García Lázaro';          tipo = 'prisma'; id = 7021 }
)

# ---------------- utilidades ----------------
function Get-Html($url, $headers = @{}) {
  for ($i = 1; $i -le 3; $i++) {
    try {
      $r = Invoke-WebRequest -UseBasicParsing -Uri $url -Headers $headers -TimeoutSec 60
      return [Text.Encoding]::UTF8.GetString($r.RawContentStream.ToArray())
    } catch { if ($i -eq 3) { throw "No se pudo descargar $url : $($_.Exception.Message)" }; Start-Sleep -Seconds (5 * $i) }
  }
}
function Clean($s) { if ($null -eq $s) { return '' }; return ([System.Web.HttpUtility]::HtmlDecode(($s -replace '<[^>]+>', ' '))) -replace '\s+', ' ' -replace '^\s+|\s+$', '' }
function Norm($s) { $n = $s.ToLower().Normalize([Text.NormalizationForm]::FormD) -replace '\p{Mn}', '' -replace '[^a-z0-9]', ''; return $n.Substring(0, [Math]::Min(60, $n.Length)) }
function JsStr($s) { return '"' + ($s -replace '\\', '\\' -replace '"', '\"') + '"' }

$particles = 'de','del','la','las','los','y','da','do','dos','van','von'
function Ini($g) { (($g -split '\s+' | Where-Object { $_ }) | ForEach-Object { ($_ -split '-' | Where-Object { $_ } | ForEach-Object { $_.Substring(0,1).ToUpper() + '.' }) -join ' ' }) -join ' ' }
function Fmt-Author($s) {
  $s = ($s -replace '\s+', ' ').Trim().TrimEnd(';')
  if ($s -match ',') {
    $sur, $giv = $s -split ',', 2; $sur = $sur.Trim(); $giv = $giv.Trim()
    if (-not $giv) { return $sur }
    if (($giv -replace '[\s.-]', '') -cmatch '^[A-ZÁÉÍÓÚÑ]+$' -and $giv -match '\.') { return "$sur, " + ((($giv -replace '[\s.-]+', ' ').Trim() -split ' ' | ForEach-Object { "$_." }) -join ' ') }
    return "$sur, $(Ini $giv)"
  }
  $t = $s -split ' '
  if ($t.Count -eq 1) { return $s }
  $k = if ($t.Count -ge 3) { $t.Count - 2 } else { $t.Count - 1 }
  while ($k -gt 1 -and $particles -contains $t[$k - 1].ToLower()) { $k-- }
  return ($t[$k..($t.Count - 1)] -join ' ') + ', ' + (Ini ($t[0..($k - 1)] -join ' '))
}
$authorFixes = [ordered]@{
  'Agustín Morón-Marchena?, J\.' = 'Morón-Marchena, J. A.'
  '^- Marchena, J\. A\. M\.' = 'Morón Marchena, J. A.'
  'de los Ángeles Romero-Gómez, M\.' = 'Romero-Gómez, M. Á.'
  'Rosa Acosta, B\. D\. L\.' = 'de la Rosa Acosta, B.'
  'Joseph Zamora-Díaz, W\.' = 'Zamora-Díaz, W. J.'
  'Sáncez-Lissen' = 'Sánchez-Lissen'
  'Torres-Barbazal' = 'Torres-Barzabal'
  '^Alberto Gallardo[- ]López, J.$' = 'Gallardo-López, J. A.'
  '([A-ZÁÉÍÓÚÑ])\.-([A-ZÁÉÍÓÚÑ])\.' = '$1. $2.'
}
function Fix-Author($a) { foreach ($k in $authorFixes.Keys) { $a = $a -creplace $k, $authorFixes[$k] }; return $a }
$titleFixes = [ordered]@{
  '\s*::\s*' = ': '; '\.:\s*' = ': '; ' : ' = ': '
  'Supereior' = 'Superior'; 'espaqcios' = 'espacios'; 'delprograma' = 'del programa'
  'elámbito' = 'el ámbito'; 'relaciónal' = 'relación al'
  'Ciencias de la Educació$' = 'Ciencias de la Educación'
  '^El estres de los docentes' = 'El estrés de los docentes'
  'para la poblaciones rurales\.?: nuevas alternativas para la poblaciones rurales\.?' = 'para las poblaciones rurales'
  '^Modelo pedagogico-sociales' = 'Modelos pedagógico-sociales'
  '^Ed\. para el consumo\. transversal' = 'Educación para el consumo: transversal'
  '^¿Que son' = '¿Qué son'
  'en Andalucia$' = 'en Andalucía'
  'Kübber Ross' = 'Kübler-Ross'
  '^Capítulo II\. ' = ''
  'Prensa y Educacion' = 'Prensa y Educación'
}
function Fix-Title($t) {
  $t = ($t -replace '\s+', ' ').Trim()
  foreach ($k in $titleFixes.Keys) { $t = $t -replace $k, $titleFixes[$k] }
  $t = $t -replace '[\s.]+$', ''
  if ($t -match '^(.{20,}?):\s*\1$') { $t = $Matches[1] }
  if ($t.Length -gt 0) { $t = $t.Substring(0,1).ToUpper() + $t.Substring(1) }
  return $t
}
function Fix-Publisher($p) {
  $p = ($p -replace '\s+', ' ').Trim() -replace '\s*\[etc\.\]', '' -replace ',\s*(D\.L\.\s*)?\d{4}$', '' -replace '^\[?[A-ZÁÉÍÓÚ][\wáéíóúñ ,]*\]?\s*:\s*', ''
  $p = $p -replace '^Narcea Ediciones$', 'Narcea' -replace '^Editorial Graó$', 'Graó' -replace '^UNED - Universidad Nacional de Educación a Distancia$', 'UNED'
  return $p
}
$small = 'de','del','la','las','el','los','y','e','en','a','para','por','con','of','and','the','in','for','on'
function TitleCase($s) {
  if ($s -cmatch '[a-záéíóúñ]') { return $s }
  $i = 0
  return ((($s.ToLower() -split ' ') | ForEach-Object { $w = $_; if ($i++ -gt 0 -and $small -contains $w) { $w } elseif ($w.Length) { $w.Substring(0,1).ToUpper() + $w.Substring(1) } }) -join ' ') -replace '\bEducacion\b', 'Educación'
}
function Fmt-Source($p) {
  $l = ($p.loc -replace '\s+', ' ').Trim()
  if ($p.fields) {
    $f = $p.fields; $pages = if ($f['Páginas']) { $f['Páginas'] -replace '\s*-\s*', '-' } else { $null }
    if ($p.tipo -eq 'articulos') {
      $r = TitleCase (($f['Revista'] -replace '\s*\([\d\-X /]+\)\s*$', '').Trim())
      if ($f['Volumen']) { $r += ", $($f['Volumen'])"; if ($f['Número']) { $r += "($($f['Número']))" } } elseif ($f['Número']) { $r += ", $($f['Número'])" }
      if ($pages) { $r += ", $pages" }; return $r
    }
    if ($p.tipo -eq 'capitulos') { return "En $($f['Libro'])" + $(if ($pages) { " (pp. $pages)" } else { '' }) }
    return $l
  }
  if ($p.tipo -eq 'articulos' -and $l -match '^(.*?)(?:, Vol\. ([^,]+))?(?:, (?:Núm|Vol)\. ([^,]+))?(?:, pp\. (.+))?$') {
    $r = $Matches[1]
    if ($Matches[2]) { $r += ", $($Matches[2])" + $(if ($Matches[3]) { "($($Matches[3]))" } else { '' }) } elseif ($Matches[3]) { $r += ", $($Matches[3])" }
    if ($Matches[4]) { $r += ", $($Matches[4])" }; return $r
  }
  if ($p.tipo -eq 'capitulos') {
    if ($l -match '^(.*) \(([^()]*)\)(?:, pp\. (.+))?$') { return "En $($Matches[1] -replace '\.\s*$', '')" + $(if ($Matches[3]) { " (pp. $($Matches[3]))" } else { '' }) + ". $(Fix-Publisher $Matches[2])" }
    return "En $l"
  }
  return Fix-Publisher $l
}
function Key2($y, $src) {
  $pg = [regex]::Match($src, '(\d+)-\d+\s*\)?\.?[^,]*$').Groups[1].Value
  if (-not $pg) { return $null }
  return "$y|$(Norm ($src.Substring(0, [Math]::Min(12, $src.Length))))|$pg"
}

# ---------------- listados ----------------
function Get-PortalList($base, $id) {
  $types = [ordered]@{ BOOK = 'libros'; ARTICLE = 'articulos'; BOOK_CHAPTER = 'capitulos' }; $all = @()
  foreach ($t in $types.Keys) {
    $html = Get-Html "$base/investigadores/$id/publicaciones?size=500&agrTipoPublicacion=$t" @{ 'HX-Request' = 'true' }
    $year = 0
    foreach ($m in [regex]::Matches($html, '(?s)>\s*(\d{4})\s*<|<li class="investigador-docs__item c-doc">(.*?)</li>')) {
      if ($m.Groups[1].Success) { $year = [int]$m.Groups[1].Value; continue }
      $li = $m.Groups[2].Value
      $all += [pscustomobject]@{ tipo = $types[$t]; y = $year; t = (Clean ([regex]::Match($li, '(?s)c-doc__titulo[^>]*>(.*?)</span>').Groups[1].Value)); loc = (Clean ([regex]::Match($li, '(?s)c-doc__localizacion[^>]*>(.*?)</p>').Groups[1].Value)); href = $base + [regex]::Match($li, 'href="([^"]+)"').Groups[1].Value; fields = $null }
    }
    Start-Sleep -Milliseconds $PausaMs
  }
  return $all
}
function Get-PrismaList($id) {
  $html = Get-Html "https://prisma.us.es/investigador/$id"
  $map = @{ 'Artículo' = 'articulos'; 'Capítulo' = 'capitulos'; 'Libro' = 'libros' }; $all = @()
  foreach ($r in [regex]::Matches($html, "(?s)<tr\s+class='rowHide'[^>]*>\s*<td>(.*?)</td>\s*<td>(\d{4})</td>\s*<td>\s*<a href='([^']+)'[^>]*>(.*?)</a>\s*</td>\s*<td>(.*?)</td>")) {
    $tipo = Clean $r.Groups[1].Value
    if ($map.ContainsKey($tipo)) { $all += [pscustomobject]@{ tipo = $map[$tipo]; y = [int]$r.Groups[2].Value; t = (Clean $r.Groups[4].Value); loc = (Clean $r.Groups[5].Value); href = $r.Groups[3].Value; fields = $null } }
  }
  return $all
}
# ---------------- fichas ----------------
function Add-PortalDetail($p) {
  $d = Get-Html $p.href
  $sch = [regex]::Match($d, 'href="(http://scholar\.google\.com/scholar_lookup\?[^"]+)"').Groups[1].Value
  $p | Add-Member -Force authors @($(if ($sch) { [System.Web.HttpUtility]::ParseQueryString(([System.Web.HttpUtility]::HtmlDecode($sch) -split '\?', 2)[1]).GetValues('author') }))
  $doi = [regex]::Match($d, 'href="(https://doi\.org/[^"]+)"').Groups[1].Value; $hdl = [regex]::Match($d, 'href="(https://hdl\.handle\.net/[^"]+)"').Groups[1].Value
  $p | Add-Member -Force u $(if ($doi) { $doi } elseif ($hdl) { $hdl } else { $null })
}
function Add-PrismaDetail($p) {
  $d = Get-Html $p.href
  $c = $d -replace '(?s)<script.*?</script>', '' -replace '(?s)<style.*?</style>', ''
  $lines = @((($c -replace '<[^>]+>', "`n") -split "`n") | ForEach-Object { Clean $_ } | Where-Object { $_ -and $_ -ne '&nbsp;' })
  $start = [Array]::IndexOf($lines, 'Acceder con UVUS') + 1; $tiposIdx = [Array]::IndexOf($lines, 'Tipos:')
  $seg = $lines[$start..($tiposIdx - 1)]
  $p | Add-Member -Force authors @((@($seg | Select-Object -Skip 1 | Where-Object { $_.Length -lt 70 -or $_ -match ';' }) -join ';') -split ';' | ForEach-Object { $_.Trim() } | Where-Object { $_ -match '\w' })
  $f = @{}; for ($i = $tiposIdx; $i -lt [Math]::Min($lines.Count - 1, $tiposIdx + 40); $i++) { if ($lines[$i] -match '^(.+):$') { $f[$Matches[1]] = $lines[$i + 1] } }
  $p.fields = $f
  $doi = [regex]::Match($d, "href=['""](https://doi\.org/[^'""]+)['""]").Groups[1].Value; $hdl = [regex]::Match($d, "href=['""](https://idus\.us\.es/handle/[^'""]+)['""]").Groups[1].Value
  $p | Add-Member -Force u $(if ($doi) { $doi } elseif ($hdl) { $hdl } else { $null })
}

# ---------------- publicaciones existentes ----------------
$js = [IO.File]::ReadAllText($JsFile, [Text.Encoding]::UTF8)
$seen = @{}; $seen2 = @{}
foreach ($m in [regex]::Matches($js, '\{ y: (\d+), a: "(?:[^"\\]|\\.)*", t: "((?:[^"\\]|\\.)*)", f: "((?:[^"\\]|\\.)*)"')) {
  $seen[(Norm (Fix-Title $m.Groups[2].Value))] = 1
  $k2 = Key2 $m.Groups[1].Value $m.Groups[3].Value; if ($k2) { $seen2[$k2] = 1 }
}
"Publicaciones actuales en la web: $($seen.Count)"

# ---------------- proceso ----------------
$nuevas = @{ libros = @(); articulos = @(); capitulos = @() }; $informe = @()
foreach ($pf in $Perfiles) {
  $lista = if ($pf.tipo -eq 'portal') { Get-PortalList $pf.base $pf.id } else { Get-PrismaList $pf.id }
  $cand = @($lista | Where-Object { -not $seen.ContainsKey((Norm (Fix-Title $_.t))) })
  "{0}: {1} publicaciones en su perfil, {2} candidatas nuevas" -f $pf.nombre, $lista.Count, $cand.Count
  foreach ($p in $cand) {
    Start-Sleep -Milliseconds $PausaMs
    if ($pf.tipo -eq 'portal') { Add-PortalDetail $p } else { Add-PrismaDetail $p }
    $t = Fix-Title $p.t; $src = (Fmt-Source $p) -replace ' : ', ': ' -replace ' \[recurso electrónico\]', ''
    $n = Norm $t; $k2 = if ($p.tipo -ne 'libros') { Key2 $p.y $src } else { $null }
    if ($seen.ContainsKey($n) -or ($k2 -and $seen2.ContainsKey($k2))) { continue }
    $seen[$n] = 1; if ($k2) { $seen2[$k2] = 1 }
    $auth = @($p.authors | ForEach-Object { Fix-Author (Fmt-Author $_) })
    $a = if ($auth.Count -gt 8) { ($auth[0..2] -join '; ') + ' et al.' } else { $auth -join '; ' }
    $nuevas[$p.tipo] += , ("    { y: $($p.y), a: $(JsStr $a), t: $(JsStr $t), f: $(JsStr $src)" + $(if ($p.u) { ", u: $(JsStr $p.u)" } else { '' }) + ' }')
    $informe += "  [$($p.tipo)] $($p.y) · $t"
  }
}
"`nNuevas: libros=$($nuevas.libros.Count) · artículos=$($nuevas.articulos.Count) · capítulos=$($nuevas.capitulos.Count)"
$informe

$out = $js
foreach ($tipo in 'libros', 'articulos', 'capitulos') {
  if (-not $nuevas[$tipo].Count) { continue }
  $lines = $nuevas[$tipo] -join ",`n"
  $out = [regex]::Replace($out, "(?s)(  $tipo\: \[.*?)(\r?\n  \])", { param($m) $m.Groups[1].Value + ",`n" + $lines + $m.Groups[2].Value })
}
if ($DryRun) { "`n(Prueba: no se ha modificado publicaciones.js)" }
elseif ($out -ne $js) { [IO.File]::WriteAllText($JsFile, $out, $utf8); "`nActualizado $JsFile" }
else { "`nNo hay publicaciones nuevas." }
