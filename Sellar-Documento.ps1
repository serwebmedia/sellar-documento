#requires -Version 5.1
# SPDX-License-Identifier: Apache-2.0
# Copyright 2026 Diego Manuel Rodríguez Aranaz
<#
    Sellar-Documento.ps1  |  v5.0  |  sellado de artefactos en un libro de tokens (CSV)

    Que hace
      Cada sellado anade al libro una fila con el SHA-256 del artefacto y un
      Hash_Token calculado sobre los datos de la fila y el Hash_Token de la fila
      anterior (encadenamiento al GENERAR). El modo -Verificar recalcula el
      SHA-256 de cada artefacto activo y lo compara con el registrado.

    Lo que NO hace
      - -Verificar NO recalcula los Hash_Token ni comprueba los enlaces
        Token_Anterior: no detecta por si solo cualquier manipulacion del libro.
      - No es una firma digital: no autentica a quien sella.

    Garantias de diseno
      - Supersesion automatica: al resellar un artefacto, todo sello anterior
        sobre la misma ruta pasa a SUPERSEDIDO y se registra una ENMIENDA.
      - Los artefactos CONGELADOS no se resellan.
      - Comprobacion de contenido antes de sellar (archivo vacio, CSV sin filas
        o con identificadores vacios = no se sella).
      - -Horas y -USD omitidos se registran como UNKNOWN, nunca como cero.
      - -Libro es obligatorio en todos los modos y no tiene valor por defecto.
      - Respaldo del libro antes de cada escritura (salvo -SinRespaldo) y
        relectura posterior con recuento.

    Limitaciones conocidas (ver README)
      - Codigos de salida: muchos errores solo muestran un mensaje y terminan
        con codigo 0; solo las excepciones devuelven un codigo distinto de 0.
      - Hasta 999 identificadores por prefijo; el 1000 detiene el sellado.
      - Ejecucion secuencial: un sellado cada vez (respaldos con marca al segundo).
      - El libro debe existir con sus 13 columnas y una fila raiz (Nivel = 1).

    MODOS
      -Verificar     -Libro <ruta> [-Repo <ruta>]
      -Sellar        -Libro <ruta> -Artefacto <ruta> -Descripcion <texto> [-Dominio GOV] [-Capa RESERVADO] [-Horas <valor>] [-USD <valor>] [-SinRespaldo]
      -SellarCommit  -Libro <ruta> -Repo <ruta> -Descripcion <texto> [-Capa NUCLEO] [-SinRespaldo]
      -Congelar      -Libro <ruta> -Artefacto <ruta> -Descripcion <texto> [-SinRespaldo]
#>
[CmdletBinding()]
param(
    [string]$Libro,
    [switch]$Verificar,
    [switch]$Sellar,
    [switch]$SellarCommit,
    [switch]$Congelar,
    [string]$Artefacto,
    [string]$Repo,
    [string]$Descripcion,
    [string]$Dominio = 'GOV',
    [string]$Capa = 'RESERVADO',
    [string]$Horas,
    [string]$USD,
    [switch]$SinRespaldo
)

$ErrorActionPreference = 'Stop'

# ---------------------------------------------------------------
# UTILIDADES
# ---------------------------------------------------------------

function Get-HashArchivo {
    param([string]$Ruta)
    return (Get-FileHash -LiteralPath $Ruta -Algorithm SHA256).Hash.ToLower()
}

function Get-HashTexto {
    param([string]$Texto)
    $sha = [System.Security.Cryptography.SHA256]::Create()
    $bytes = $sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($Texto))
    $sha.Dispose()
    return (($bytes | ForEach-Object { $_.ToString('x2') }) -join '')
}

function Test-EsCommit {
    param($Token)
    return ($Token.Tipo -eq 'MAT' -or $Token.Artefacto -match '^commit\s+[0-9a-f]{40}')
}

function Get-SiguienteId {
    # Casteo explicito y comprobacion de no vacio. Causa de dos incidentes.
    param($Tokens, [string]$Prefijo)
    $nums = @()
    foreach ($t in $Tokens) {
        $m = [regex]::Match([string]$t.Token_ID, "^$([regex]::Escape($Prefijo))-(\d+)$")
        if ($m.Success) { $nums += [int]$m.Groups[1].Value }
    }
    $siguiente = 1
    if ($nums.Count -gt 0) { $siguiente = ([int](($nums | Measure-Object -Maximum).Maximum)) + 1 }
    $id = "{0}-{1:D3}" -f $Prefijo, [int]$siguiente
    if ([string]::IsNullOrWhiteSpace($id) -or $id -notmatch '^\S+-\d{3}$') {
        throw "GENERACION DE ID FALLIDA: '$id'. No se escribe nada."
    }
    return $id
}

function Test-ContenidoArtefacto {
    # D-043: comprobar el contenido ANTES de firmar, no despues.
    param([string]$Ruta)
    $avisos = @()
    $info = Get-Item -LiteralPath $Ruta
    if ($info.Length -eq 0) { $avisos += 'El archivo esta vacio' }
    if ($info.Extension -eq '.csv') {
        $filas = @(Import-Csv -LiteralPath $Ruta)
        if ($filas.Count -eq 0) {
            $avisos += 'CSV sin filas'
        } else {
            $primera = $filas[0].PSObject.Properties.Name[0]
            $vacias = @($filas | Where-Object { [string]::IsNullOrWhiteSpace($_.$primera) })
            if ($vacias.Count -gt 0) {
                $avisos += "$($vacias.Count) fila(s) con '$primera' vacio"
            }
        }
    }
    return $avisos
}

function Backup-Libro {
    param([string]$Ruta)
    $dir = Join-Path (Split-Path $Ruta) '_backup_libro'
    if (-not (Test-Path -LiteralPath $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $dst = Join-Path $dir ("12_LIBRO_DE_TOKENS_{0}.csv" -f (Get-Date -Format 'yyyyMMdd-HHmmss'))
    Copy-Item -LiteralPath $Ruta -Destination $dst -Force
    return $dst
}

if ([string]::IsNullOrWhiteSpace($Libro)) {
    throw "PARAMETRO -Libro OBLIGATORIO: sin valor por defecto. Indique la ruta explicita del libro de tokens."
}

if (-not $PSBoundParameters.ContainsKey('Horas')) { $Horas = 'UNKNOWN' }
if (-not $PSBoundParameters.ContainsKey('USD'))   { $USD   = 'UNKNOWN' }
foreach ($par in @(@('Horas',$Horas),@('USD',$USD))) {
    if ($par[1] -ne 'UNKNOWN' -and $par[1] -notmatch '^\d+(\.\d+)?$') {
        throw ("VALOR INVALIDO para -" + $par[0] + ": use UNKNOWN o un numero no negativo. Recibido: '" + $par[1] + "'.")
    }
}

if (-not (Test-Path -LiteralPath $Libro)) {
    Write-Host "LIBRO NO ENCONTRADO: $Libro" -ForegroundColor Red
    return
}

# ===============================================================
# MODO VERIFICAR
# ===============================================================
if ($Verificar) {
    $tokens = @(Import-Csv -LiteralPath $Libro)
    Write-Host "=== VERIFICACION DE LA CADENA ===" -ForegroundColor Cyan
    Write-Host ""

    $ok=0; $roto=0; $pend=0; $ausente=0; $sup=0; $enm=0; $commit=0; $sinid=0

    # Deteccion previa: filas sin identificador
    $vacios = @($tokens | Where-Object { [string]::IsNullOrWhiteSpace($_.Token_ID) })
    if ($vacios.Count -gt 0) {
        Write-Host ("AVISO: {0} fila(s) del libro sin Token_ID" -f $vacios.Count) -ForegroundColor Red
        $sinid = $vacios.Count
        Write-Host ""
    }

    # Deteccion previa: dos tokens activos sobre el mismo artefacto
    $activos = @($tokens | Where-Object { $_.Estado -eq 'SELLADO' -and -not (Test-EsCommit $_) -and $_.Artefacto })
    $dupes = @($activos | Group-Object Artefacto | Where-Object { $_.Count -gt 1 })
    if ($dupes.Count -gt 0) {
        Write-Host "AVISO: artefactos con mas de un sello ACTIVO:" -ForegroundColor Red
        foreach ($d in $dupes) {
            Write-Host ("  {0}" -f $d.Name) -ForegroundColor Red
            Write-Host ("    {0}" -f (($d.Group | ForEach-Object { $_.Token_ID }) -join ', ')) -ForegroundColor DarkGray
        }
        Write-Host ""
    }

    foreach ($t in $tokens) {

        if ([string]::IsNullOrWhiteSpace($t.Token_ID)) { continue }

        if ($t.Nivel -eq '1') {
            Write-Host ("{0,-22} RAIZ      {1}" -f $t.Token_ID, $t.Hash_Token.Substring(0,12)) -ForegroundColor Cyan
            continue
        }
        if ($t.Tipo -eq 'ENMIENDA') {
            Write-Host ("{0,-22} ENMIENDA  {1}" -f $t.Token_ID, $t.Artefacto) -ForegroundColor Cyan
            $enm++
            continue
        }
        if ($t.Estado -eq 'SUPERSEDIDO') {
            Write-Host ("{0,-22} SUPERSEDIDO" -f $t.Token_ID) -ForegroundColor DarkGray
            $sup++
            continue
        }
        if ($t.Estado -notin @('SELLADO','CONGELADO')) { $pend++; continue }

        # R-030: los tokens de commit no apuntan a un archivo
        if (Test-EsCommit $t) {
            $sha = ''
            $m = [regex]::Match([string]$t.Artefacto, '([0-9a-f]{40})')
            if ($m.Success) { $sha = $m.Groups[1].Value }
            $estado = 'NO_VERIFICABLE'
            if ($sha -and $Repo -and (Test-Path -LiteralPath $Repo)) {
                $existe = (& git -C $Repo cat-file -t $sha 2>$null)
                if ($existe -eq 'commit') { $estado = 'COMMIT OK' }
            } elseif ($sha) {
                $estado = 'COMMIT'
            }
            Write-Host ("{0,-22} {1,-10} {2}" -f $t.Token_ID, $estado, $(if($sha){$sha.Substring(0,12)}else{'-'})) -ForegroundColor Cyan
            $commit++
            continue
        }

        if ([string]::IsNullOrWhiteSpace($t.Artefacto) -or -not (Test-Path -LiteralPath $t.Artefacto)) {
            Write-Host ("{0,-22} AUSENTE   {1}" -f $t.Token_ID, $t.Artefacto) -ForegroundColor Red
            $ausente++
            continue
        }

        $h = Get-HashArchivo -Ruta $t.Artefacto
        if ($h -eq $t.Hash_Artefacto.ToLower()) {
            Write-Host ("{0,-22} OK  {1,-10} {2}" -f $t.Token_ID, $t.Estado, $h.Substring(0,12)) -ForegroundColor Green
            $ok++
        } else {
            Write-Host ("{0,-22} ROTO" -f $t.Token_ID) -ForegroundColor Red
            Write-Host ("    artefacto : {0}" -f $t.Artefacto) -ForegroundColor DarkGray
            Write-Host ("    registrado: {0}" -f $t.Hash_Artefacto) -ForegroundColor DarkGray
            Write-Host ("    real      : {0}" -f $h) -ForegroundColor Yellow
            $sucesor = @($tokens | Where-Object { $_.Artefacto -eq $t.Artefacto -and $_.Hash_Artefacto -eq $h -and $_.Token_ID -ne $t.Token_ID })
            if ($sucesor.Count -gt 0) {
                Write-Host ("    CAUSA PROBABLE: {0} ya sella este estado. Falta superseder este token." -f $sucesor[0].Token_ID) -ForegroundColor Yellow
            }
            $roto++
        }
    }

    Write-Host ""
    Write-Host ("Verificados OK .... {0}" -f $ok) -ForegroundColor Green
    Write-Host ("ROTOS ............. {0}" -f $roto) -ForegroundColor $(if($roto -eq 0){'Green'}else{'Red'})
    Write-Host ("Artefacto ausente . {0}" -f $ausente) -ForegroundColor $(if($ausente -eq 0){'Green'}else{'Yellow'})
    Write-Host ("Tokens de commit .. {0}" -f $commit) -ForegroundColor Cyan
    Write-Host ("Supersedidos ...... {0}" -f $sup) -ForegroundColor DarkGray
    Write-Host ("Enmiendas ......... {0}" -f $enm) -ForegroundColor Cyan
    Write-Host ("Sin sellar ........ {0}" -f $pend) -ForegroundColor Yellow
    if ($sinid -gt 0) { Write-Host ("SIN Token_ID ...... {0}" -f $sinid) -ForegroundColor Red }

    if ($roto -gt 0 -or $sinid -gt 0) {
        Write-Host ""
        Write-Host "INCIDENTE. Detener trabajo dependiente." -ForegroundColor Red
    }
    return
}

# ===============================================================
# MODOS DE SELLADO
# ===============================================================
if (-not ($Sellar -or $SellarCommit -or $Congelar)) {
    Write-Host "Indica un modo: -Verificar | -Sellar | -SellarCommit | -Congelar" -ForegroundColor Yellow
    return
}
if ([string]::IsNullOrWhiteSpace($Descripcion)) {
    Write-Host "FALTA -Descripcion. No se sella nada sin descripcion." -ForegroundColor Red
    return
}

$tokens = @(Import-Csv -LiteralPath $Libro)
$nAntes = $tokens.Count

# --- Determinar artefacto y hash -------------------------------
if ($SellarCommit) {
    if (-not (Test-Path -LiteralPath $Repo)) { Write-Host "REPO NO ENCONTRADO: $Repo" -ForegroundColor Red; return }
    $sha = (& git -C $Repo rev-parse HEAD).Trim().ToLower()
    if ($sha -notmatch '^[0-9a-f]{40}$') { Write-Host "No se pudo obtener HEAD del repositorio." -ForegroundColor Red; return }
    $rutaArtefacto = "commit $sha - $Descripcion"
    $hashArtefacto = $sha
    $tipo = 'MAT'
    $prefijo = 'DRAIGOS-MAT'
} else {
    if (-not (Test-Path -LiteralPath $Artefacto)) { Write-Host "ARTEFACTO NO ENCONTRADO: $Artefacto" -ForegroundColor Red; return }
    $rutaArtefacto = (Resolve-Path -LiteralPath $Artefacto).Path

    # D-043: verificar contenido ANTES de firmar
    $avisos = Test-ContenidoArtefacto -Ruta $rutaArtefacto
    if ($avisos.Count -gt 0) {
        Write-Host "VERIFICACION DE CONTENIDO — NO SE SELLA:" -ForegroundColor Red
        $avisos | ForEach-Object { Write-Host "  $_" -ForegroundColor Red }
        Write-Host "Corrige el contenido y vuelve a intentarlo." -ForegroundColor Yellow
        return
    }

    $hashArtefacto = Get-HashArchivo -Ruta $rutaArtefacto
    $tipo = 'SELLO'
    $prefijo = "DRAIGOS-$Dominio"
}

$estadoNuevo = 'SELLADO'
if ($Congelar) { $estadoNuevo = 'CONGELADO' }

# --- R-043: SUPERSESION AUTOMATICA -----------------------------
# Todo token SELLADO que apunte al mismo artefacto queda supersedido.
# Los CONGELADO NO se supersede: son evidencia inmutable por definicion.
$superseded = @()
if (-not $SellarCommit) {
    foreach ($t in $tokens) {
        if ($t.Estado -eq 'SELLADO' -and $t.Artefacto -eq $rutaArtefacto) {
            $superseded += $t.Token_ID
            $t.Estado = 'SUPERSEDIDO'
        }
        if ($t.Estado -eq 'CONGELADO' -and $t.Artefacto -eq $rutaArtefacto) {
            Write-Host "ARTEFACTO CONGELADO: $($t.Token_ID) lo declara inmutable. No se resella." -ForegroundColor Red
            return
        }
    }
}

# --- Construir el token nuevo ----------------------------------
$idNuevo = Get-SiguienteId -Tokens $tokens -Prefijo $prefijo
$fecha   = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
$ultimo  = $tokens[-1]
$prev    = $ultimo.Hash_Token

$payload = "DRAIGOS|$tipo|$idNuevo|$fecha|$Descripcion|$Horas|$USD|$hashArtefacto|$prev"
$hashTok = Get-HashTexto -Texto $payload

$filaNueva = [PSCustomObject]@{
    Token_ID       = $idNuevo
    Tipo           = $tipo
    Nivel          = '3'
    Fecha          = $fecha
    Descripcion    = $Descripcion
    Artefacto      = $rutaArtefacto
    Hash_Artefacto = $hashArtefacto
    Horas          = $Horas
    USD            = $USD
    Capa           = $Capa
    Token_Anterior = $ultimo.Token_ID
    Hash_Token     = $hashTok
    Estado         = $estadoNuevo
}

$nuevas = @($filaNueva)

# --- Enmienda automatica si hubo supersesion -------------------
if ($superseded.Count -gt 0) {
    $idEnm  = Get-SiguienteId -Tokens ($tokens + $nuevas) -Prefijo 'DRAIGOS-ENM'
    $descE  = "Enmienda: $($superseded -join ', ') supersedido(s) por $idNuevo al resellar el artefacto"
    $payE   = "DRAIGOS|ENMIENDA|$idEnm|$fecha|$descE|UNKNOWN|UNKNOWN|multiple|$hashTok"
    $hashE  = Get-HashTexto -Texto $payE
    $nuevas += [PSCustomObject]@{
        Token_ID       = $idEnm
        Tipo           = 'ENMIENDA'
        Nivel          = '3'
        Fecha          = $fecha
        Descripcion    = $descE
        Artefacto      = "$($superseded -join '/') -> $idNuevo"
        Hash_Artefacto = 'multiple'
        Horas          = 'UNKNOWN'
        USD            = 'UNKNOWN'
        Capa           = $Capa
        Token_Anterior = $idNuevo
        Hash_Token     = $hashE
        Estado         = 'SELLADO'
    }
}

# --- Respaldo previo y escritura -------------------------------
if (-not $SinRespaldo) {
    $bk = Backup-Libro -Ruta $Libro
    Write-Host "respaldo previo: $bk" -ForegroundColor DarkGray
}

($tokens + $nuevas) | Export-Csv -LiteralPath $Libro -NoTypeInformation -Encoding UTF8

# --- Relectura y comprobacion ----------------------------------
$verif = @(Import-Csv -LiteralPath $Libro)
$esperado = $nAntes + $nuevas.Count

Write-Host ""
Write-Host "=== SELLADO ===" -ForegroundColor Green
Write-Host ("Token .......... {0}" -f $idNuevo)
Write-Host ("Tipo ........... {0}  Estado: {1}" -f $tipo, $estadoNuevo)
Write-Host ("Artefacto ...... {0}" -f $rutaArtefacto)
Write-Host ("Hash artefacto . {0}" -f $hashArtefacto) -ForegroundColor Cyan
Write-Host ("Hash token ..... {0}" -f $hashTok) -ForegroundColor Cyan
Write-Host ("Encadenado a ... {0}" -f $ultimo.Token_ID)
if ($superseded.Count -gt 0) {
    Write-Host ("Supersedidos ... {0}" -f ($superseded -join ', ')) -ForegroundColor Yellow
    Write-Host ("Enmienda ....... {0}" -f $nuevas[1].Token_ID) -ForegroundColor Yellow
}
Write-Host ""
Write-Host ("libro: {0} -> {1} tokens  (esperado {2})" -f $nAntes, $verif.Count, $esperado) -ForegroundColor $(if($verif.Count -eq $esperado){'Green'}else{'Red'})
if ($verif.Count -ne $esperado) {
    Write-Host "RECUENTO INCORRECTO. Revisa el respaldo previo antes de continuar." -ForegroundColor Red
}
$ultimoLeido = $verif[-1]
if ([string]::IsNullOrWhiteSpace($ultimoLeido.Token_ID)) {
    Write-Host "LA ULTIMA FILA NO TIENE Token_ID. Restaura desde el respaldo." -ForegroundColor Red
}
