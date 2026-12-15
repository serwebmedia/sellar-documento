# Sellar-Documento

Herramienta de Windows PowerShell 5.1 para registrar sellos de artefactos en un **libro de tokens** (CSV).

## Qué hace
- **Sellar** añade al libro una fila con el SHA-256 del artefacto y un `Hash_Token` calculado sobre los datos de la fila y el
  `Hash_Token` de la fila anterior. El encadenamiento se produce **al generar** cada fila.
- **Verificar** recalcula el SHA-256 de cada artefacto con sello activo y lo compara con el registrado. Avisa de filas sin
  identificador y de artefactos con más de un sello activo.

## Qué NO hace
- `-Verificar` **no recalcula los `Hash_Token` ni comprueba los enlaces `Token_Anterior`**. Por sí solo no detecta cualquier
  manipulación del libro: detecta artefactos cuyo contenido ya no coincide con su sello.
- **No es una firma digital**: no autentica a quien sella ni impide editar el CSV.

## Requisitos
- Windows PowerShell 5.1.
- Git, solo para `-SellarCommit` y para verificar tokens de commit con `-Repo`.

## Libro de tokens: esquema e inicialización
El libro debe existir antes del primer uso, con estas 13 columnas:

`Token_ID, Tipo, Nivel, Fecha, Descripcion, Artefacto, Hash_Artefacto, Horas, USD, Capa, Token_Anterior, Hash_Token, Estado`

y **una fila raíz** con `Nivel = 1` (el primer sellado se encadena a su `Hash_Token`). Con un libro vacío el encadenamiento no
tiene anterior.

## Uso
```powershell
powershell.exe -NoProfile -File .\Sellar-Documento.ps1 -Verificar -Libro .\libro.csv
powershell.exe -NoProfile -File .\Sellar-Documento.ps1 -Sellar -Libro .\libro.csv -Artefacto .\doc.md -Descripcion "Primera versión"
```
Modos: `-Verificar`, `-Sellar`, `-SellarCommit`, `-Congelar`. `-Libro` es obligatorio en todos.

## Parámetros que conviene conocer
- `-Horas` y `-USD`: si se omiten se registran como `UNKNOWN`; un cero explícito sigue siendo cero.
- `-SinRespaldo`: omite la copia de seguridad previa del libro. Úselo solo si ya tiene su propio respaldo.
- Sin `-SinRespaldo`, antes de cada escritura se copia el libro a `_backup_libro\12_LIBRO_DE_TOKENS_<fecha>.csv` junto al libro.

## Limitaciones conocidas
- **Códigos de salida:** muchos errores (libro o artefacto no encontrado, falta de descripción, verificación de contenido
  fallida, artefacto congelado) solo muestran un mensaje y terminan con código 0. Solo las excepciones devuelven un código
  distinto de 0. No use el código de salida como única señal de éxito: lea la salida.
- **Identificadores:** siguen el patrón `DRAIGOS-<Dominio>-NNN`, `DRAIGOS-MAT-NNN` y `DRAIGOS-ENM-NNN`, con un máximo de **999
  por prefijo**; el identificador 1000 detiene el sellado con error, sin escribir.
- **Ejecución secuencial:** un sellado cada vez sobre un mismo libro. Los respaldos llevan marca de tiempo al segundo.
- **Codificación:** el script está en UTF-8 sin BOM; en Windows PowerShell 5.1 algunos acentos de los comentarios y de un mensaje
  se verán alterados en pantalla. El libro se reescribe con `Export-Csv -Encoding UTF8`.

## Licencia
Apache License 2.0. Ver `LICENSE` y `NOTICE`.
