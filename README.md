# analysis-and-migration-ITHIC-DMS

CLI en Ruby para conciliar archivos `.txt` exportados de ITHIC (separados por `|`) contra
la base de datos DSM (PostgreSQL): defines en un mapeo YAML qué campos comparar contra qué
columnas, el sistema muestra las diferencias en reportes Markdown y, si hace falta, genera
y ejecuta la migración (INSERT / UPSERT) de los registros faltantes.

## Requisitos

- Ruby 3.1+ (desarrollado con 3.3)
- PostgreSQL (DSM)
- `libpq` (`sudo apt install libpq-dev`)

## Instalación

```bash
bundle install
cp config/.env.example .env   # edita credenciales
chmod +x bin/ithic
```

## Configuración (`.env`)

```ini
CONNECTION_STRING="host:5432"
USER="usuario"
PASSWORD="contraseña"
DATABASE="postgres"
SCHEMA="core"
```

## Comandos

```bash
bin/ithic mapeos                                      # lista los mapeos disponibles
bin/ithic importar "30 sep" [--origen DIR] [--mapeo pagares]
bin/ithic consultar pagares --param year=2026         # total de registros DSM
bin/ithic comparar pagares pagares-26.txt [--param year=2026]
bin/ithic migrar pagares pagares-con_id252852.txt --sql salida.sql --ejecutar
bin/ithic help COMMAND
```

`comparar` infiere parámetros desde el nombre del archivo (p. ej. `pagares-26.txt` → `year=2026`)
y genera en `data/reportes/<mapeo>/`:

- `diferencia_<CAMPO>-<aa>.md`: una tabla por campo con `CLAVE | ITHIC | DSM | Diferencia`
  (en montos la diferencia es `DSM - ITHIC`; lo que existe de un solo lado se marca
  `solo en ITHIC` / `solo en DSM`).
- `resumen-<mapeo>-<aa>.md`: totales y resultado `CUADRA` / `NO CUADRA`.

`migrar` es segura por defecto: **simula** y muestra el plan; solo aplica cambios con
`--ejecutar` (en una transacción). Opciones:

| Opción                   | Efecto                                                           |
| ------------------------ | ---------------------------------------------------------------- |
| `--sql RUTA`             | escribe el script SQL generado (sin ejecutarlo)                  |
| `--ejecutar`             | aplica las sentencias en una transacción                         |
| `--conflicto nada`       | `ON CONFLICT DO NOTHING`: solo inserta faltantes (default)       |
| `--conflicto actualizar` | `ON CONFLICT DO UPDATE`: inserta y actualiza existentes (upsert) |

## Arquitectura

```
bin/ithic                        punto de entrada
lib/ithic/
  cli.rb              Thor: comandos, opciones y salida por consola
  configuracion.rb    lectura de .env y rutas del proyecto
  base_datos.rb       conexión PostgreSQL (pg) y search_path
  repositorio_dsm.rb  consultas de apoyo (claves existentes, ejecución transaccional)
  lector_txt.rb       lectura de .txt separados por | (BOM, UTF-8, latin-1)
  normalizador.rb     conversión de tipos: uuid, fecha, decimal, entero
  mapeo.rb            carga y valida el YAML declarativo
  comparador.rb       motor genérico de comparación por clave
  reporte_markdown.rb reportes por campo + resumen
  migrador.rb         plan de migración, generación de SQL y UPSERT
config/mapeos/*.yml   mapeos declarativos (pagarés incluido)
data/entrada/         .txt importados desde ITHIC
data/reportes/        reportes generados (ignorado por git)
spec/                 pruebas RSpec con fixtures
```

Flujo de comparación: `LectorTxt` → `Normalizador` → `Comparador` → `ReporteMarkdown`.
Flujo de migración: `LectorTxt` + claves existentes en DSM (`RepositorioDsm`) → `Migrador` →
sentencias SQL transaccionales.

### Capas

- **Entrada**: `LectorTxt` normaliza encabezados y valores; el mapeo declara la clave.
- **Dominio**: `Comparador` y `Migrador` no conocen la base de datos ni la CLI (testeables con datos).
- **Infraestructura**: `BaseDatos`/`RepositorioDsm` aíslan `pg`; `Configuracion` aísla `.env`.
- **Presentación**: `CLI` (Thor) y `ReporteMarkdown`.

## Mapeo YAML

```yaml
nombre: pagares
clave: # campo que identifica el registro
  fuente: COI_UUID # columna en el .txt
  dsm: COI_UUID # alias devuelto por la consulta
  tipo: uuid
parametros: # parámetros de la consulta
  - nombre: year
    tipo: entero
    desde_nombre: 'pagares-(\d+)\.txt$' # se infiere del archivo
    sumar: 2000 # 26 -> 2026
consulta: | # SQL con placeholders :nombre -> $1, $2...
  select ... where con.year = :year
campos: # columnas comparadas y reportadas
  - fuente: COI_AMOUNT
    dsm: COI_AMOUNT
    tipo: decimal
reporte:
  carpeta: pagares
migracion:
  tabla: promissory_notes
  conflicto: nada # nada | actualizar
  clave:
    fuente: COI_UUID
    columna: promissory_note_id
    tipo: uuid_postgres
  columnas:
    - fuente: COI_AMOUNT
      columna: amount
      tipo: decimal
```

Tipos de normalización disponibles:

| Tipo                 | Uso                                                               |
| -------------------- | ----------------------------------------------------------------- |
| `texto`              | comparación literal (trim)                                        |
| `entero` / `decimal` | comparación numérica; en decimales el reporte resta `DSM - ITHIC` |
| `fecha`              | comparación por día (`20/07/2026 00:00` = `20/07/2026`)           |
| `fecha_iso`          | conversión a `YYYY-MM-DD` para migración                          |
| `uuid`               | mayúsculas sin guiones (comparación)                              |
| `uuid_postgres`      | minúsculas con guiones (clave para INSERT)                        |

Si el `.txt` no trae un campo declarado, se omite de la comparación y se reporta como
ausente. Si un campo de migración obligatorio falta en el `.txt`, `migrar` falla con un
mensaje claro (marca `opcional: true` para permitir `NULL`).

## Pruebas

```bash
bundle exec rspec
```

Sin Ruby local, con Docker (requiere `--network host` si el DNS del contenedor no resuelve):

```bash
docker run --rm --network host -v "$PWD":/app -w /app ruby:3.3 \
  bash -lc "apt-get update && apt-get install -y libpq-dev && bundle install && bundle exec rspec"
```

## Migrado desde `balance-of-ITHIC` (Python)

| Original                               | Ruby                                               |
| -------------------------------------- | -------------------------------------------------- |
| `app.py` + `nucleo/ejecutor.py`        | `bin/ithic` + Thor (`lib/ithic/cli.rb`)            |
| `conexion/database.py`                 | `lib/ithic/base_datos.rb` + `configuracion.rb`     |
| `pagares/compare/compare.py`           | `comparador.rb` + `reporte_markdown.rb` (genérico) |
| `pagares/compare/query.py`             | mapeo YAML (`consulta`) + `consultar`              |
| `pagares/compare/import_pagares.py`    | `ithic importar`                                   |
| `pagares/migracion/migrate.py` (vacío) | `migrador.rb` + `ithic migrar`                     |

El motor es genérico y guiado por configuración: para una entidad nueva basta crear otro
`.yml` en `config/mapeos/`.

## Migración de consumos (scripts puntuales)

`data/entrada/migracion/consumos/` contiene el export de ITHIC
(`consumption_blocked_details.txt` con 122,270 registros + catálogos). El flujo usa cuatro
scripts:

```bash
# 1) Insertar los catálogos si aún no existen en DSM (simula por defecto)
bundle exec ruby scripts/migracion_consumos/insertar_catalogos.rb
bundle exec ruby scripts/migracion_consumos/insertar_catalogos.rb --actualizar --ejecutar

# 2) Resolver los UUID existentes en DSM y escribir mapa_catalogos.json
bundle exec ruby scripts/migracion_consumos/generar_mapa.rb

# 3) Simular (no escribe nada) o insertar
bundle exec ruby scripts/migracion_consumos/insertar_consumos.rb
bundle exec ruby scripts/migracion_consumos/insertar_consumos.rb --ejecutar
bundle exec ruby scripts/migracion_consumos/insertar_consumos.rb --actualizar --ejecutar  # rellena cat_*_id NULL
bundle exec ruby scripts/migracion_consumos/insertar_consumos.rb --limite 10 --ejecutar  # prueba
bundle exec ruby scripts/migracion_consumos/insertar_consumos.rb --sql salida.sql --reporte incidencias.csv --ejecutar

# 4) Configuración de consumos (data_config_consumption.txt)
bundle exec ruby scripts/migracion_consumos/insertar_config_consumption.rb
bundle exec ruby scripts/migracion_consumos/insertar_config_consumption.rb --actualizar --ejecutar
```

Reglas aplicadas:

- `external_id` ya existente en DSM: se omite. Nuevo: se inserta con UUID generado.
  Con `--actualizar` se rellenan sus `cat_*_id` que estén en `NULL` usando `COALESCE`
  (no sobrescribe valores ya asignados).
- `object_status_id = CREADO` (`1f0746ed-9ae6-4055-a641-efb4bf7d0a56`); los estatus
  válidos alternos son ENVIADO A SAP, NO ENVIADO A SAP y ELIMINADO.
- Booleanos: `1` => `true`; vacío o `0` => `false`.
- Fechas `d/m/AAAA` o `AAAA-MM-DD`; campos vacíos => `NULL`. `sap_date` se toma de
  `CBD_SEND_SAP_DATE`.
- Catálogos: el UUID se toma de DSM priorizando el de mayor uso real en consumos
  existentes (y el más antiguo si hay empate). Códigos vacíos o `0` => `NULL`.
- `insertar_catalogos.rb` inserta `cat_accounting_record_types` →
  `cat_cost_center_consumption` → `cat_sales_types` → `cat_sales_details_types` (ese orden
  por la FK de centros de costo). Omite los `external_id` existentes, usa el estatus
  `ACTIVO` y resuelve `cat_accounting_record_type_id` por código externo. `--actualizar`
  corrige nombre/descripción de las filas existentes.
- `cat_sales_details_types.external_id` es `varchar(25)` en DSM: sus filas se insertan con
  el `EXTERNAL_ID` del archivo y se identifican por ese código; si la fila aún no lo tiene,
  se compara por nombre (los nombres repetidos se comparan por cantidad). `--actualizar`
  rellena el `external_id` de las filas existentes que esté vacío, sin sobrescribir valores
  ya asignados. Si el entorno no tiene esa columna, se omite y se identifica solo por nombre.
- Distribuciones referenciadas que no existen en DSM => `contract_investment_distribution_id`
  `NULL` (decisión de negocio).
- 4 filas con defecto de exportación (campo extra o `|` dentro de COMENTS) se corrigen
  por `external_id` en `comun.rb`.

Configuración de consumos (`data_config_consumption`, 1,344 filas):

- La existencia se evalúa por **clave de negocio** (área, tipo de venta, tipo de contrato
  de inversión, registro contable, centro de costo y detalle de venta) comparando códigos
  externos, no UUID: la migración previa eligió otras filas duplicadas de los mismos
  catálogos. Las 1,344 claves ya existen en DSM.
- Las filas nuevas se insertan con status `ACTIVO` (consistente con esta tabla de
  configuración y los catálogos) y `account_cost` vacío => `0` (columna NOT NULL).
- `--actualizar` corrige `account_cost` y `send_sap_cost` de las filas existentes
  (DSM las tenía en `0`/`false`): 1,214 filas a corregir.

## Migración de marcas y customer_brands (scripts puntuales)

`data/entrada/marcas/Marcas.txt` es el export de submarcas de ITHIC. La subsidiaria se
obtiene de su columna `SUBSIDIARY_NUMBER` (`0` = NACIONAL, `1` = JALISCO, etc.), se
valida contra `core.subsidiaries` y se usa tanto en la consulta a DSM como en el SQL
generado. Los scripts de `scripts/migracion_brands_and_customerbrands/` lo comparan
contra `core.sub_brands` (vía `customers_brands` → `shared_customers` → `subsidiaries`)
y aplican los faltantes. `customer_brands.txt` y `sub_brands.txt` siguen aportando las
relaciones (`CUSTOMER_ID`, `CUSTOMER_BRAND_ID`, `brand_id`, etc.) para el alta; la
subsidiaria de `customer_brands.txt` se reemplaza por la de `Marcas.txt`.

La comparación y la verificación pueden hacerse solo con `Marcas.txt`. El alta de
marcas que no existen en DSM sigue necesitando `customer_brands.txt` y `sub_brands.txt`,
porque `Marcas.txt` no trae `CUSTOMER_ID`/`CUSTOMER_BRAND_ID`.

```bash
# 1) Comparar contra DSM (solo lectura: no genera ni ejecuta SQL)
bundle exec ruby scripts/migracion_brands_and_customerbrands/comparar_marcas.rb

# 2) Con el listado de faltantes, completar customer_brands.txt y sub_brands.txt
# 3) Generar el script de cuadre en la carpeta de migraciones (simula por defecto)
bundle exec ruby scripts/migracion_brands_and_customerbrands/cuadrar_marcas.rb
bundle exec ruby scripts/migracion_brands_and_customerbrands/cuadrar_marcas.rb --ejecutar

# Base existente: con NACIONAL corrige los 6 sub_brands conocidos y crea el
# shared_customer de GRUPO POSADAS si falta; con otra subsidiaria actualiza los
# sub_brands existentes y sus shared_customers, y reporta los que requieren alta
# (simula por defecto)
bundle exec ruby scripts/migracion_brands_and_customerbrands/actualizar_marcas.rb
bundle exec ruby scripts/migracion_brands_and_customerbrands/actualizar_marcas.rb --ejecutar

# Entorno limpio: inserta shared_customer, customers_brands y sub_brands
bundle exec ruby scripts/migracion_brands_and_customerbrands/insertar_marcas.rb
bundle exec ruby scripts/migracion_brands_and_customerbrands/insertar_marcas.rb --ejecutar
```

Reglas aplicadas:

- `comparar_marcas.rb` solo compara: no genera ni ejecuta SQL. Toma la subsidiaria de
  `Marcas.txt`, reporta faltantes, sobrantes, `external_id` duplicados y diferencias de
  nombre/`short_name`; escribe `data/reportes/marcas/comparacion_marcas.md`,
  `faltantes_en_dsm.csv` y `diferencias_nombres.csv`, y sale con código 2 si `NO CUADRA`.
- `cuadrar_marcas.rb` toma `customer_brands.txt` y `sub_brands.txt`, genera el SQL
  idempotente (shared_customer, INSERT de customer_brands/sub_brands y UPDATE del vínculo)
  en `.../Migraciones/Marcas y SubMarcas Nacional/<dd-mm-aa>/`, usando la subsidiaria de
  `Marcas.txt`, con `created_by = migracion@muhami.mx` y
  `updated_by = migracion-<ddmmaa>@muhami.mx`. Simula por defecto; con `--ejecutar`
  aplica en una transacción y verifica (`CUADRA`).
- `actualizar_marcas.rb` para NACIONAL cambia el `external_id` de TENIS CHARLY de `45661`
  a `68159` y enlaza los 6 `sub_brands` con sus `customer_brand_id`; aborta si los IDs
  esperados no existen (en ese caso corresponde `insertar_marcas.rb`). Para otras
  subsidiarias actualiza los `sub_brands` que ya existen (nombre, `short_name`,
  `bra_id_external` y `external_id`) y asegura su `shared_customer`; los que no existen
  se reportan para darlos de alta con `customer_brands.txt` y `sub_brands.txt`.
- `insertar_marcas.rb` usa `MARCA_SIN_MARCA` (o `MARCA_ALTERNA`) como `brand_id` y empareja
  `customer_brands.txt` con `sub_brands.txt` por posición, usando la subsidiaria de
  `Marcas.txt`. Si el `sub_brand_id` ya existe, no inserta y sugiere `actualizar_marcas.rb`.
- Ambos comandos aceptan `--sql RUTA` (escribe el plan con `BEGIN`/`COMMIT`), simulan por
  defecto, aplican en una transacción con `--ejecutar` y verifican el resultado
  (`CUADRA` / `NO CUADRA`).
- `insert_marcas.sql` y `update_marcas_qa.sql` son los planes ya generados para QA.

## Comparación de descuentos por tipo de pauta (script puntual)

`data/entrada/descuentos_tipo_pauta/Descuentos_tipo_pauta_26.txt` contiene los descuentos
de contratos 2026 con sus banderas `TF`, `SR` y `PI` (una fila por `CONTRACT_ID` +
`DISCOUNT_ID`). El script de `scripts/migracion_descuentos_tipo_pauta/` compara ese archivo
contra la consulta DSM de `core.contracts` / `core.contract_discounts` /
`core.guideline_types` y escribe los resultados en `data/reportes/descuentos_tipo_pauta/`.

```bash
# El año se infiere del sufijo del archivo: _26.txt -> 2026, _25.txt -> 2025
bundle exec ruby scripts/migracion_descuentos_tipo_pauta/comparar_descuentos_tipo_pauta.rb

# También se puede indicar otro archivo
bundle exec ruby scripts/migracion_descuentos_tipo_pauta/comparar_descuentos_tipo_pauta.rb \
  data/entrada/descuentos_tipo_pauta/Descuentos_tipo_pauta_25.txt
```

Reglas aplicadas:

- La clave es `contract_id` + `discount_id`; los UUID se normalizan sin guiones y en
  mayúsculas para comparar el `.txt` contra DSM.
- Compara la cantidad de registros, claves únicas y contratos de cada lado, además de las
  banderas `TF`, `SR` y `PI` de cada descuento.
- Reporta descuentos con diferencias de valores, solo en ITHIC, solo en DSM y contratos con
  distinta cantidad de descuentos. La consola muestra el resumen y el detalle con
  `CONTRACT_ID`, `DISCOUNT_ID` y las diferencias.
- Es solo lectura: no genera ni ejecuta SQL. Sale con código 2 si `NO CUADRA`
  (0 si `CUADRA`).

Archivos generados:

- `data/reportes/descuentos_tipo_pauta/comparacion_descuentos_tipo_pauta-<aa>.md`: resumen,
  totales, diferencias por campo y tablas con `CONTRACT_ID`, `DISCOUNT_ID`, valores ITHIC/DSM
  y detalle de cada diferencia.
- `data/reportes/descuentos_tipo_pauta/diferencias_descuentos_tipo_pauta-<aa>.csv`: una fila
  por descuento con diferencia (`VALORES`, `SOLO_ITHIC`, `SOLO_DSM`), banderas `TF`/`SR`/`PI`
  de ambos lados y el detalle en la columna `DIFERENCIAS`.

### Generación del SQL de inserción

Con el mismo archivo ITHIC y la misma consulta, el generador crea los `INSERT` faltantes en
`core.contract_discount_guideline_types`:

```bash
bundle exec ruby scripts/migracion_descuentos_tipo_pauta/generar_sql_descuentos_tipo_pauta.rb
```

El SQL se guarda en
`/home/damiangonzalez/DataGripProjects/copan/Migraciones/Descuentos Tipo Pauta/<dd-mm-aa>/Descuentos Tipo Pauta <dd-mm-aa>.sql`
y contiene un `INSERT` por cada bandera que está en `1` en ITHIC y en `0` en DSM. Usa los
`guideline_type_id` de `TF`, `SR` y `PI`, el `object_status_id` ACTIVO que ya utiliza la tabla
y `created_by = migracion-<ddmmaa>@muhami.com`; los `INSERT` son idempotentes con
`ON CONFLICT (contract_discount_id, guideline_type_id) DO NOTHING`.

- Solo genera inserciones: no elimina ni modifica registros existentes.
- Las banderas que DSM tiene en `1` e ITHIC en `0`, y los descuentos que no existen en DSM,
  se listan como advertencias en consola y en el encabezado del `.sql` (no se insertan).
- Opciones: `--archivo RUTA` (por defecto el `_26.txt`), `--sql RUTA` (ruta de salida) y
  `--object-status UUID` (forzar el estado; por defecto se detecta el ACTIVO de la tabla).

## Cuadre de Ahorro Azteca (script puntual)

`data/entrada/ahorro_azteca/Ahorro_azteca.txt` es el export de ITHIC de las distribuciones
de inversión del área **AHORRO AZTECA** (`BUA 116`), con una fila por distribución y saldo
OI. Los scripts de `scripts/migracion_ahorro_azteca/` comparan ese archivo contra
`core.contracts_investment_distributions`, `core.balances_contracts_oi` y los masters de
cada contrato, y generan el SQL de cuadre.

```bash
# 1) Comparar contra DSM (solo lectura)
bundle exec ruby scripts/migracion_ahorro_azteca/comparar_ahorro_azteca.rb
bundle exec ruby scripts/migracion_ahorro_azteca/comparar_ahorro_azteca.rb \
  --archivo data/entrada/ahorro_azteca/Ahorro_azteca.txt

# 2) Generar el SQL de actualización/inserción (simula por defecto)
bundle exec ruby scripts/migracion_ahorro_azteca/generar_sql_ahorro_azteca.rb
bundle exec ruby scripts/migracion_ahorro_azteca/generar_sql_ahorro_azteca.rb \
  --sql /ruta/salida.sql
```

El SQL se guarda en
`/home/damiangonzalez/DataGripProjects/copan/Migraciones/Ahorro Azteca/<dd-mm-aa>/Ahorro Azteca <dd-mm-aa>.sql`
y usa `created_by`, `updated_by` y `requested_by = migracion-<ddmmyy>@muahimi.com`.

Reglas aplicadas:

- La clave del archivo es `DISTRIBUTION_EXTERNAL_ID`; `CSC_UUID` es el
  `contract_investment_distribution_id` de la distribución. Los totales se comparan
  redondeados a 2 decimales; el porcentaje se compara con la precisión de ITHIC.
- Compara `amount`, `percentage`, `blocked_amount`, `complement_amount`, el monto del master
  y los tres montos del saldo OI (`investment_amount`, `consumption_investment_amount`,
  `balance_investment_amount`).
- El master **no** se actualiza con `AMOUNT_MASTER` del archivo. Se aplica la regla de
  Ahorro Azteca:
  - si la distribución AA no existe:
    `master_nuevo = master_actual - max(AA_nuevo, 0)`
  - si ya existe:
    `master_nuevo = master_actual + max(AA_actual, 0) - max(AA_nuevo, 0)`

  El `AMOUNT_MASTER` del archivo se conserva solo como referencia y se reporta cuando no
  coincide con el valor calculado por la regla.
- Actualiza las distribuciones existentes, el master calculado y los saldos OI. Inserta
  las distribuciones y saldos faltantes. Los saldos existentes se buscan primero por
  distribución (para cubrir los que tienen `external_id` nulo) y luego por `external_id`;
  si el saldo existente no tiene `external_id`, se completa con el del archivo.
- Inserta bitácora en `core.contract_investment_details` solo cuando cambia un monto
  (distribución o master) y en las altas de distribución, con
  `comments = 'Cuadre Ahorro Azteca vs ITHIC'` / `'Alta por cuadre Ahorro Azteca vs ITHIC'`.
- El archivo trae filas repetidas para algunas distribuciones (mismo `CSC_UUID`, distinto
  `BAL_EXTERNAL_ID`). Se usa la primera fila y se listan las demás como advertencia; no se
  insertan saldos duplicados.
- Las distribuciones `INACTIVO` en DSM se omiten y se reportan. Los contratos no se
  actualizan (`AMOUNT`, `AMOUNT_REAL` solo se validan como advertencia).
- Si un contrato tiene varios masters (`N_MASTER > 1`) se advierte cuál usa el archivo y
  cuál tomaría la consulta DSM del master más reciente.
- Si el propio archivo ITHIC trae `AMOUNT_AHORRO` distinto de `BAL_INVESTMENT_AMOUNT`, se
  reporta como descuadre interno; el SQL reproduce los valores de ITHIC y el `bal_descuadre`
  persistirá hasta que negocio decida cuál valor corregir.
- `comparar_ahorro_azteca.rb` escribe
  `data/reportes/ahorro_azteca/comparacion_ahorro_azteca-<dd-mm-aa>.md` y
  `diferencias_ahorro_azteca-<dd-mm-aa>.csv`, y sale con código 2 si `NO CUADRA`.
- `generar_sql_ahorro_azteca.rb` solo genera el `.sql` (no ejecuta). El script tiene
  `BEGIN`/`COMMIT`, es idempotente en altas y guarda las bitácoras antes de los `UPDATE`
  para no duplicarlas si se vuelve a ejecutar.

Después de ejecutar el `.sql` en DataGrip, vuelve a correr
`comparar_ahorro_azteca.rb`: debe reportar `CUADRA` (o
`CUADRA vs ITHIC (con N descuadres internos ITHIC)` si el propio archivo trae
`AMOUNT_AHORRO` distinto de `BAL_INVESTMENT_AMOUNT`).
