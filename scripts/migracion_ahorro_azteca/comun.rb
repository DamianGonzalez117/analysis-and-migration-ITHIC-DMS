# frozen_string_literal: true

require "bigdecimal"
require "csv"
require "fileutils"
require "optparse"
require "pathname"
require "securerandom"

RAIZ_PROYECTO = File.expand_path("../..", __dir__)
$LOAD_PATH.unshift(File.join(RAIZ_PROYECTO, "lib"))
require "ithic"

module MigracionAhorroAzteca
  class ErrorMigracion < StandardError; end

  DIR_ENTRADA = File.join(RAIZ_PROYECTO, "data", "entrada", "ahorro_azteca")
  RUTA_ARCHIVO = File.join(DIR_ENTRADA, "Ahorro_azteca.txt")
  DIR_REPORTES = File.join(RAIZ_PROYECTO, "data", "reportes", "ahorro_azteca")
  DIR_MIGRACIONES = "/home/damiangonzalez/DataGripProjects/copan/Migraciones/Ahorro Azteca"

  AREA_AHORRO_AZTECA = "01905729-9ac2-7b69-b6e6-255c0b34123a"
  ESTATUS_ACTIVO = "01905186-4ff0-7041-93a3-404eff394ff9"
  BUA_AHORRO_AZTECA = "116"

  CAMPOS_REQUERIDOS = %w[
    DISTRIBUTION_EXTERNAL_ID CSC_UUID BUA_ID AMOUNT_AHORRO PERCENTAGE
    MASTER_EXTERNAL_ID AMOUNT_MASTER CONTRACT_EXTERNAL_ID
    BAL_EXTERNAL_ID BAL_INVESTMENT_AMOUNT BAL_CONSUMPTION BAL_BALANCE
  ].freeze

  CAMPOS_DISTRIBUCION_DUPLICADOS = %w[
    CSC_UUID BUA_ID AMOUNT_AHORRO PERCENTAGE BLOCKED_AMOUNT COMPLEMENT_AMOUNT
    MASTER_EXTERNAL_ID AMOUNT_MASTER MASTER_BUA_ID N_MASTER SUM_NO_MASTER
    CONTRACT_EXTERNAL_ID CONTRACT_SHORT_NAME CONTRACT_BUA_ID
    AMOUNT_CONTRACT AMOUNT_REAL_CONTRACT
  ].freeze

  CONSULTA_DISTRIBUCIONES = <<~SQL
    SELECT
        cid.contract_investment_distribution_id,
        cid.external_id,
        cid.contract_id,
        cid.amount,
        cid.percentage,
        cid.blocked_amount,
        cid.complement_amount,
        cid.master,
        cid.object_status_id,
        cs.short_name AS status,
        cid.name,
        cid.short_name,
        cid.business_area_id,
        cid.subsidiary_id,
        cid.cat_investment_contract_type_id,
        c.external_id AS contract_external_id,
        c.short_name AS contract_short_name,
        c.name AS contract_name,
        c.business_area_id AS contract_business_area_id,
        c.subsidiary_id AS contract_subsidiary_id,
        c.company_id AS contract_company_id,
        c.customer_id AS contract_customer_id,
        c.cat_investment_contract_type_id AS contract_cat_investment_type_id,
        c.begin_date AS contract_begin_date,
        c.end_date AS contract_end_date,
        c.amount AS contract_amount,
        c.amount_real AS contract_amount_real
    FROM core.contracts_investment_distributions cid
    INNER JOIN core.contracts c ON c.contract_id = cid.contract_id
    LEFT JOIN core.object_status os ON os.object_status_id = cid.object_status_id
    LEFT JOIN core.cat_status cs ON cs.cat_status_id = os.cat_status_id
    WHERE cid.business_area_id = $1
  SQL

  CONSULTA_MASTERS = <<~SQL
    SELECT
        m.contract_investment_distribution_id,
        m.external_id,
        m.contract_id,
        m.amount,
        m.master,
        m.object_status_id,
        cs.short_name AS status,
        m.business_area_id,
        m.created_at,
        c.external_id AS contract_external_id
    FROM core.contracts_investment_distributions m
    INNER JOIN core.contracts c ON c.contract_id = m.contract_id
    LEFT JOIN core.object_status os ON os.object_status_id = m.object_status_id
    LEFT JOIN core.cat_status cs ON cs.cat_status_id = os.cat_status_id
    WHERE m.master = true
      AND c.external_id IN (%s)
    ORDER BY c.external_id, m.created_at DESC
  SQL

  CONSULTA_BALANCES = <<~SQL
    SELECT
        b.balances_contracts_oi_id,
        b.external_id,
        b.contract_investment_distribution_id,
        cid.external_id AS distribution_external_id,
        b.investment_amount,
        b.consumption_investment_amount,
        b.balance_investment_amount,
        b.object_status_id,
        cs.short_name AS status,
        b.business_area_id,
        b.contract_id,
        b.subsidiary_id,
        b.cat_investment_contract_type_id
    FROM core.balances_contracts_oi b
    INNER JOIN core.contracts_investment_distributions cid
            ON cid.contract_investment_distribution_id = b.contract_investment_distribution_id
    LEFT JOIN core.object_status os ON os.object_status_id = b.object_status_id
    LEFT JOIN core.cat_status cs ON cs.cat_status_id = os.cat_status_id
    WHERE cid.business_area_id = $1
  SQL

  CONSULTA_CONTRATOS = <<~SQL
    SELECT
        contract_id,
        external_id,
        name,
        short_name,
        subsidiary_id,
        company_id,
        customer_id,
        cat_investment_contract_type_id,
        begin_date,
        end_date,
        amount,
        amount_real,
        business_area_id
    FROM core.contracts
    WHERE external_id IN (%s)
  SQL

  module_function

  def fecha_migracion
    Time.now.strftime("%d-%m-%y")
  end

  def usuario_migracion
    "migracion-#{Time.now.strftime('%d%m%y')}@muahimi.com"
  end

  def ruta_sql_por_defecto(nombre = "Ahorro Azteca")
    File.join(DIR_MIGRACIONES, fecha_migracion, "#{nombre} #{fecha_migracion}.sql")
  end

  def cargar_env!
    ruta = File.join(RAIZ_PROYECTO, ".env")
    return unless File.file?(ruta)

    File.readlines(ruta).each do |linea|
      linea = linea.strip
      next if linea.empty? || linea.start_with?("#") || !linea.include?("=")

      clave, _, valor = linea.partition("=")
      ENV[clave.strip] = valor.strip.gsub(/\A["']|["']\z/, "")
    end
  end

  def conexion
    cargar_env!
    Ithic::BaseDatos.desde(Ithic::Configuracion.new)
  end

  def describir_conexion
    cargar_env!
    puts "Host: #{ENV['CONNECTION_STRING']} | base: #{ENV['DATABASE']} | " \
         "usuario: #{ENV['USER']} | esquema: #{ENV['SCHEMA']}"
  end

  def leer_registros(ruta = RUTA_ARCHIVO)
    ruta = Pathname.new(ruta).expand_path
    fuente = Ithic::LectorTxt.leer(ruta)
    faltantes = CAMPOS_REQUERIDOS - fuente.campos
    unless faltantes.empty?
      raise ErrorMigracion,
            "El archivo #{ruta.basename} no tiene las columnas esperadas; faltan: #{faltantes.join(', ')}"
    end

    grupos = fuente.filas.group_by { |fila| texto(fila["DISTRIBUTION_EXTERNAL_ID"]) }
    if grupos.key?("")
      raise ErrorMigracion, "El archivo tiene filas sin DISTRIBUTION_EXTERNAL_ID"
    end

    uuids = {}
    balances = {}
    registros = grupos.map do |externo, filas|
      fila = filas.first
      validar_duplicados!(externo, filas)

      uuid = uuid_postgres(fila["CSC_UUID"])
      if uuids.key?(uuid) && uuids[uuid] != externo
        raise ErrorMigracion,
              "El CSC_UUID #{uuid} está repetido en las distribuciones #{uuids[uuid]} y #{externo}"
      end
      uuids[uuid] = externo

      balance_externo = texto(fila["BAL_EXTERNAL_ID"])
      if balances.key?(balance_externo) && balances[balance_externo] != externo
        raise ErrorMigracion,
              "El BAL_EXTERNAL_ID #{balance_externo} está repetido en las distribuciones " \
              "#{balances[balance_externo]} y #{externo}"
      end
      balances[balance_externo] = externo

      bua = texto(fila["BUA_ID"])
      unless bua == BUA_AHORRO_AZTECA
        raise ErrorMigracion,
              "La distribución #{externo} tiene BUA_ID #{bua}; se esperaba #{BUA_AHORRO_AZTECA} (Ahorro Azteca)"
      end

      {
        distribution_ext: externo,
        distribution_uuid: uuid,
        amount: decimal_requerido(fila, "AMOUNT_AHORRO", externo),
        percentage: decimal_requerido(fila, "PERCENTAGE", externo),
        blocked_amount: decimal(fila["BLOCKED_AMOUNT"]),
        blocked_presente: presente?(fila["BLOCKED_AMOUNT"]),
        complement_amount: decimal(fila["COMPLEMENT_AMOUNT"]),
        complement_presente: presente?(fila["COMPLEMENT_AMOUNT"]),
        master_ext: texto(fila["MASTER_EXTERNAL_ID"]),
        amount_master: decimal_requerido(fila, "AMOUNT_MASTER", externo),
        n_master: texto(fila["N_MASTER"]).to_i,
        contrato_ext: texto(fila["CONTRACT_EXTERNAL_ID"]),
        contrato_short_name: texto(fila["CONTRACT_SHORT_NAME"]),
        amount_contract: decimal(fila["AMOUNT_CONTRACT"]),
        amount_real_contract: decimal(fila["AMOUNT_REAL_CONTRACT"]),
        amount_real_presente: presente?(fila["AMOUNT_REAL_CONTRACT"]),
        bal_ext: balance_externo,
        bal_investment: decimal_requerido(fila, "BAL_INVESTMENT_AMOUNT", externo),
        bal_consumption: decimal_requerido(fila, "BAL_CONSUMPTION", externo),
        bal_balance: decimal_requerido(fila, "BAL_BALANCE", externo),
        filas: filas.size,
        bal_ext_duplicados: filas.map { |f| texto(f["BAL_EXTERNAL_ID"]) }
      }
    end

    { ruta: ruta, filas: fuente.filas, registros: registros }
  end

  def validar_duplicados!(externo, filas)
    return if filas.size <= 1

    CAMPOS_DISTRIBUCION_DUPLICADOS.each do |campo|
      valores = filas.map { |fila| texto(fila[campo]) }.uniq
      next if valores.size <= 1

      raise ErrorMigracion,
            "La distribución #{externo} tiene #{filas.size} filas duplicadas con #{campo} distinto: " \
            "#{valores.inspect}"
    end
  end

  def cargar_dsm(base, registros)
    filas_distribuciones = base.consultar(CONSULTA_DISTRIBUCIONES, [AREA_AHORRO_AZTECA])
    duplicadas = filas_distribuciones.group_by { |fila| fila["EXTERNAL_ID"] }.select { |_, filas| filas.size > 1 }
    unless duplicadas.empty?
      raise ErrorMigracion,
            "Hay distribuciones duplicadas por external_id en DSM: #{duplicadas.keys.first(10).join(', ')}"
    end

    distribuciones = filas_distribuciones.to_h { |fila| [fila["EXTERNAL_ID"], fila] }
    distribuciones_por_uuid = filas_distribuciones.to_h do |fila|
      [fila["CONTRACT_INVESTMENT_DISTRIBUTION_ID"], fila]
    end
    contratos_ext = registros.map { |registro| registro[:contrato_ext] }.uniq
    maestros = cargar_maestros(base, contratos_ext)
    balances = base.consultar(CONSULTA_BALANCES, [AREA_AHORRO_AZTECA])
    balances_duplicados = balances.select { |fila| presente?(fila["EXTERNAL_ID"]) }
                                  .group_by { |fila| fila["EXTERNAL_ID"] }
                                  .select { |_, grupo| grupo.size > 1 }
    unless balances_duplicados.empty?
      raise ErrorMigracion,
            "Hay saldos OI duplicados por external_id en DSM: " \
            "#{balances_duplicados.keys.first(10).join(', ')}"
    end

    {
      distribuciones: distribuciones,
      distribuciones_por_uuid: distribuciones_por_uuid,
      maestros: maestros[:por_externo],
      maestros_por_contrato: maestros[:por_contrato],
      balances_por_distribucion: balances.group_by { |fila| fila["DISTRIBUTION_EXTERNAL_ID"] },
      balances_por_externo: balances.select { |fila| presente?(fila["EXTERNAL_ID"]) }
                                    .to_h { |fila| [fila["EXTERNAL_ID"], fila] },
      contratos: cargar_contratos(base, contratos_ext),
      balances: balances
    }
  end

  def cargar_maestros(base, contratos_externos)
    filas = consultar_en_lotes(base, CONSULTA_MASTERS, contratos_externos)
    duplicados = filas.group_by { |fila| fila["EXTERNAL_ID"] }.select { |_, grupo| grupo.size > 1 }
    unless duplicados.empty?
      raise ErrorMigracion,
            "Hay masters duplicados por external_id en DSM: #{duplicados.keys.first(10).join(', ')}"
    end

    {
      por_externo: filas.to_h { |fila| [fila["EXTERNAL_ID"], fila] },
      por_contrato: filas.group_by { |fila| fila["CONTRACT_EXTERNAL_ID"] }
    }
  end

  def cargar_contratos(base, contratos_externos)
    filas = consultar_en_lotes(base, CONSULTA_CONTRATOS, contratos_externos)
    duplicados = filas.group_by { |fila| fila["EXTERNAL_ID"] }.select { |_, grupo| grupo.size > 1 }
    unless duplicados.empty?
      raise ErrorMigracion,
            "Hay contratos duplicados por external_id en DSM para el archivo: " \
            "#{duplicados.keys.first(10).join(', ')}"
    end

    filas.to_h { |fila| [fila["EXTERNAL_ID"], fila] }
  end

  def consultar_en_lotes(base, plantilla, valores)
    resultado = []
    valores.each_slice(1000) do |lote|
      lista = lote.map { |valor| Ithic::Sql.literal(valor) }.join(", ")
      resultado.concat(base.consultar(format(plantilla, lista)))
    end
    resultado
  end

  def construir_plan(datos_archivo, dsm)
    plan = {
      archivo: datos_archivo[:ruta],
      filas_archivo: datos_archivo[:filas],
      registros: datos_archivo[:registros],
      actualizaciones_distribucion: [],
      actualizaciones_maestro: [],
      actualizaciones_balance: [],
      inserciones_distribucion: [],
      inserciones_balance: [],
      detalles_distribucion: [],
      detalles_maestro: [],
      detalles_alta: [],
      advertencias: [],
      descuadres_ithic: [],
      resumen_campos: Hash.new(0),
      dsm: dsm
    }

    externos_archivo = datos_archivo[:registros].map { |registro| registro[:distribution_ext] }
    externos_dsm = dsm[:distribuciones].keys
    (externos_dsm - externos_archivo).sort_by { |externo| orden_externo(externo) }.each do |externo|
      distribucion = dsm[:distribuciones][externo]
      advertencia(plan, :distribucion_sobrante, nil,
                  "La distribución #{externo} existe en DSM (contrato #{distribucion['CONTRACT_EXTERNAL_ID']}) " \
                  "pero no está en el archivo ITHIC")
    end

    datos_archivo[:registros].sort_by { |registro| orden_externo(registro[:distribution_ext]) }.each do |registro|
      distribucion = dsm[:distribuciones][registro[:distribution_ext]]
      if distribucion.nil?
        colision = dsm[:distribuciones_por_uuid][registro[:distribution_uuid]]
        if colision
          raise ErrorMigracion,
                "El CSC_UUID #{registro[:distribution_uuid]} de la distribución " \
                "#{registro[:distribution_ext]} ya existe en DSM con external_id #{colision['EXTERNAL_ID']}"
        end
        procesar_alta(plan, registro, dsm)
      else
        unless distribucion["CONTRACT_INVESTMENT_DISTRIBUTION_ID"] == registro[:distribution_uuid]
          advertencia(plan, :uuid_distinto, registro,
                      "El CSC_UUID del archivo (#{registro[:distribution_uuid]}) no coincide con el UUID de " \
                      "DSM (#{distribucion['CONTRACT_INVESTMENT_DISTRIBUTION_ID']}); se actualiza por external_id")
        end
        procesar_existente(plan, registro, distribucion, dsm)
      end
      registrar_advertencias_comunes(plan, registro, dsm)
    end

    ordenar_plan!(plan)
    plan
  end

  def procesar_alta(plan, registro, dsm)
    contrato = dsm[:contratos][registro[:contrato_ext]]
    if contrato.nil?
      advertencia(plan, :contrato_ausente, registro,
                  "No existe el contrato #{registro[:contrato_ext]} en DSM; no se puede dar de alta la distribución")
      return
    end

    if contrato["CAT_INVESTMENT_CONTRACT_TYPE_ID"].nil?
      raise ErrorMigracion,
            "El contrato #{registro[:contrato_ext]} no tiene cat_investment_contract_type_id; " \
            "no se puede dar de alta la distribución #{registro[:distribution_ext]}"
    end

    plan[:inserciones_distribucion] << { registro: registro, contrato: contrato }
    plan[:detalles_alta] << {
      uuid: registro[:distribution_uuid],
      status: ESTATUS_ACTIVO,
      final: registro[:amount],
      accion: registro[:amount].negative? ? "DECREASE" : "INCREASE",
      comentario: "Alta por cuadre Ahorro Azteca vs ITHIC"
    }
    agregar_insercion_balance(plan, registro, distribucion: nil, contrato: contrato, dsm: dsm, origen: :alta)
    procesar_maestro(plan, registro, dsm, old_aa: nil)

    if contrato["SHORT_NAME"].to_s != registro[:contrato_short_name].to_s
      advertencia(plan, :short_name_contrato, registro,
                  "El archivo trae CONTRACT_SHORT_NAME #{registro[:contrato_short_name].inspect} " \
                  "y DSM tiene #{contrato['SHORT_NAME'].inspect}; el alta usará el short_name de DSM")
    end
  end

  def procesar_existente(plan, registro, distribucion, dsm)
    status = distribucion["STATUS"]
    unless status.nil? || status == "ACTIVO"
      advertencia(plan, :distribucion_inactiva, registro,
                  "La distribución está #{status} en DSM; se omite del cuadre")
      return
    end

    cambios = cambios_distribucion(registro, distribucion)
    unless cambios.empty?
      plan[:actualizaciones_distribucion] << {
        registro: registro,
        distribucion: distribucion,
        cambios: cambios
      }
      cambios.each_key { |campo| plan[:resumen_campos][campo] += 1 }
      if cambios.key?(:amount)
        plan[:detalles_distribucion] << detalle_actualizacion(
          uuid: distribucion["CONTRACT_INVESTMENT_DISTRIBUTION_ID"],
          status: distribucion["OBJECT_STATUS_ID"],
          cambio: cambios[:amount],
          comentario: "Cuadre Ahorro Azteca vs ITHIC",
          guard: :distribucion
        )
      end
    end

    procesar_maestro(plan, registro, dsm, old_aa: decimal(distribucion["AMOUNT"]))
    procesar_balance(plan, registro, distribucion, dsm)
  end

  def cambios_distribucion(registro, distribucion)
    cambios = {}

    anterior = r2(distribucion["AMOUNT"])
    nuevo = r2(registro[:amount])
    cambios[:amount] = { anterior: anterior, nuevo: registro[:amount] } if anterior != nuevo

    anterior_pct = decimal(distribucion["PERCENTAGE"]) || BigDecimal("0")
    nuevo_pct = registro[:percentage] || BigDecimal("0")
    cambios[:percentage] = { anterior: anterior_pct, nuevo: nuevo_pct } if anterior_pct != nuevo_pct

    if registro[:blocked_presente]
      anterior_bloqueado = r2_cero(distribucion["BLOCKED_AMOUNT"])
      nuevo_bloqueado = r2_cero(registro[:blocked_amount])
      if anterior_bloqueado != nuevo_bloqueado
        cambios[:blocked_amount] = { anterior: anterior_bloqueado, nuevo: registro[:blocked_amount] }
      end
    end

    if registro[:complement_presente]
      anterior_complemento = r2_cero(distribucion["COMPLEMENT_AMOUNT"])
      nuevo_complemento = r2_cero(registro[:complement_amount])
      if anterior_complemento != nuevo_complemento
        cambios[:complement_amount] = { anterior: anterior_complemento, nuevo: registro[:complement_amount] }
      end
    end

    cambios
  end

  def procesar_maestro(plan, registro, dsm, old_aa:)
    maestro = dsm[:maestros][registro[:master_ext]]
    if maestro.nil?
      advertencia(plan, :maestro_ausente, registro,
                  "No existe la distribución master #{registro[:master_ext]} en DSM")
      return
    end

    unless maestro["MASTER"] == "t"
      advertencia(plan, :no_es_maestro, registro,
                  "La distribución #{registro[:master_ext]} no está marcada como master en DSM")
      return
    end

    anterior = r2(maestro["AMOUNT"])
    nuevo = r2(master_calculado(anterior, old_aa, registro[:amount]))
    if anterior != nuevo
      cambio = { anterior: anterior, nuevo: nuevo }
      plan[:actualizaciones_maestro] << { registro: registro, maestro: maestro, cambio: cambio }
      plan[:resumen_campos][:master_amount] += 1
      plan[:detalles_maestro] << detalle_actualizacion(
        uuid: maestro["CONTRACT_INVESTMENT_DISTRIBUTION_ID"],
        status: maestro["OBJECT_STATUS_ID"],
        cambio: cambio,
        comentario: "Cuadre Ahorro Azteca vs ITHIC",
        guard: :maestro
      )
    end

    monto_archivo = r2(registro[:amount_master])
    return if monto_archivo == nuevo

    advertencia(plan, :master_archivo, registro,
                "AMOUNT_MASTER del archivo #{formatear(monto_archivo)}; la regla Ahorro Azteca calcula " \
                "#{formatear(nuevo)} (master actual #{formatear(anterior)}, " \
                "AA actual #{formatear(old_aa || BigDecimal('0'))}, AA nuevo #{formatear(registro[:amount])}). " \
                "El UPDATE usa la regla, no el monto del archivo")
  end

  def master_calculado(master_actual, old_aa, new_aa)
    positivo_actual = old_aa.nil? ? BigDecimal("0") : [old_aa, BigDecimal("0")].max
    positivo_nuevo = [new_aa, BigDecimal("0")].max
    master_actual + positivo_actual - positivo_nuevo
  end

  def procesar_balance(plan, registro, distribucion, dsm)
    balances = dsm[:balances_por_distribucion][registro[:distribution_ext]] || []
    if balances.empty?
      conflicto = dsm[:balances_por_externo][registro[:bal_ext]]
      if conflicto
        advertencia(plan, :balance_en_otra_distribucion, registro,
                    "El saldo OI #{registro[:bal_ext]} ya existe en DSM asociado a la distribución " \
                    "#{conflicto['DISTRIBUTION_EXTERNAL_ID']}; se omite")
        return
      end

      agregar_insercion_balance(plan, registro, distribucion: distribucion,
                                contrato: dsm[:contratos][registro[:contrato_ext]],
                                dsm: dsm, origen: :existente)
      return
    end

    balance = elegir_balance(plan, registro, balances)
    return if balance.nil?

    if !presente?(balance["EXTERNAL_ID"])
      advertencia(plan, :balance_sin_external, registro,
                  "El saldo OI #{balance['BALANCES_CONTRACTS_OI_ID']} de la distribución no tiene " \
                  "external_id; se actualizará por distribución y se completará con #{registro[:bal_ext]}")
    end

    cambios = cambios_balance(registro, balance)
    return if cambios.empty?

    plan[:actualizaciones_balance] << { registro: registro, balance: balance, cambios: cambios }
    cambios.each_key { |campo| plan[:resumen_campos][campo] += 1 }
  end

  def elegir_balance(plan, registro, balances)
    return balances.first if balances.size == 1

    elegido = balances.find { |balance| balance["EXTERNAL_ID"] == registro[:bal_ext] }
    if elegido.nil?
      raise ErrorMigracion,
            "La distribución #{registro[:distribution_ext]} tiene #{balances.size} saldos OI en DSM y " \
            "ninguno coincide con BAL_EXTERNAL_ID #{registro[:bal_ext]}"
    end

    advertencia(plan, :varios_balances, registro,
                "La distribución tiene #{balances.size} saldos OI en DSM; se usa el que coincide con " \
                "#{registro[:bal_ext]}")
    elegido
  end

  def cambios_balance(registro, balance)
    cambios = {}
    comparaciones = {
      investment_amount: [balance["INVESTMENT_AMOUNT"], registro[:bal_investment]],
      consumption_investment_amount: [balance["CONSUMPTION_INVESTMENT_AMOUNT"], registro[:bal_consumption]],
      balance_investment_amount: [balance["BALANCE_INVESTMENT_AMOUNT"], registro[:bal_balance]]
    }
    comparaciones.each do |campo, (anterior, nuevo)|
      next if r2_cero(anterior) == r2_cero(nuevo)

      cambios[campo] = { anterior: decimal(anterior) || BigDecimal("0"), nuevo: nuevo }
    end
    cambios
  end

  def agregar_insercion_balance(plan, registro, distribucion:, contrato:, dsm:, origen:)
    if contrato.nil?
      advertencia(plan, :contrato_ausente_balance, registro,
                  "No existe el contrato #{registro[:contrato_ext]} en DSM; no se puede dar de alta el saldo OI")
      return
    end

    conflicto = dsm[:balances_por_externo][registro[:bal_ext]]
    if conflicto
      advertencia(plan, :balance_en_otra_distribucion, registro,
                  "El saldo OI #{registro[:bal_ext]} ya existe en DSM asociado a la distribución " \
                  "#{conflicto['DISTRIBUTION_EXTERNAL_ID']}; se omite")
      return
    end

    plan[:inserciones_balance] << {
      registro: registro,
      distribucion: distribucion,
      contrato: contrato,
      uuid: SecureRandom.uuid,
      origen: origen
    }
  end

  def detalle_actualizacion(uuid:, status:, cambio:, comentario:, guard:)
    {
      uuid: uuid,
      status: status || ESTATUS_ACTIVO,
      inicial: cambio[:anterior],
      final: cambio[:nuevo],
      monto: (cambio[:nuevo] - cambio[:anterior]).abs,
      accion: cambio[:nuevo] > cambio[:anterior] ? "INCREASE" : "DECREASE",
      comentario: comentario,
      guard: guard
    }
  end

  def registrar_advertencias_comunes(plan, registro, dsm)
    if registro[:filas] > 1
      extras = registro[:bal_ext_duplicados].drop(1)
      advertencia(plan, :filas_duplicadas, registro,
                  "El archivo trae #{registro[:filas]} filas para la distribución; se usa " \
                  "BAL_EXTERNAL_ID #{registro[:bal_ext]} y se omiten #{extras.join(', ')}")
    end

    maestros = dsm[:maestros_por_contrato][registro[:contrato_ext]] || []
    if registro[:n_master].positive? && maestros.size != registro[:n_master]
      advertencia(plan, :conteo_maestros, registro,
                  "El archivo reporta #{registro[:n_master]} masters para el contrato " \
                  "#{registro[:contrato_ext]} y DSM tiene #{maestros.size}")
    end

    if registro[:n_master].to_i > 1
      mas_reciente = maestros.first
      detalle = "El contrato #{registro[:contrato_ext]} tiene #{registro[:n_master]} masters en ITHIC; " \
                "el archivo usa #{registro[:master_ext]}"
      if mas_reciente && mas_reciente["EXTERNAL_ID"] != registro[:master_ext]
        detalle += ". La consulta DSM (master más reciente) tomaría #{mas_reciente['EXTERNAL_ID']} " \
                   "con monto #{mas_reciente['AMOUNT']}"
      end
      advertencia(plan, :varios_maestros, registro, detalle)
    end

    if r2(registro[:amount]) != r2(registro[:bal_investment])
      plan[:descuadres_ithic] << {
        registro: registro,
        detalle: "El archivo ITHIC trae AMOUNT_AHORRO #{formatear(registro[:amount])} y " \
                 "BAL_INVESTMENT_AMOUNT #{formatear(registro[:bal_investment])}; el cuadre contra ITHIC " \
                 "quedaría con bal_descuadre"
      }
    end

    contrato = dsm[:contratos][registro[:contrato_ext]]
    return if contrato.nil?

    if registro[:amount_contract] && r2(contrato["AMOUNT"]) != r2(registro[:amount_contract])
      advertencia(plan, :monto_contrato, registro,
                  "El archivo trae AMOUNT_CONTRACT #{formatear(registro[:amount_contract])} y DSM tiene " \
                  "#{formatear(contrato['AMOUNT'])}; el proceso no actualiza contratos")
    end

    return unless registro[:amount_real_presente]

    amount_real_dsm = decimal(contrato["AMOUNT_REAL"])
    return if amount_real_dsm.nil?

    if r2(amount_real_dsm) != r2(registro[:amount_real_contract])
      advertencia(plan, :monto_real_contrato, registro,
                  "El archivo trae AMOUNT_REAL_CONTRACT #{formatear(registro[:amount_real_contract])} y " \
                  "DSM tiene #{formatear(contrato['AMOUNT_REAL'])}; el proceso no actualiza contratos")
    end
  end

  def advertencia(plan, tipo, registro, detalle)
    plan[:advertencias] << {
      tipo: tipo,
      distribution_ext: registro && registro[:distribution_ext],
      contrato_ext: registro && registro[:contrato_ext],
      detalle: detalle
    }
  end

  def ordenar_plan!(plan)
    plan[:actualizaciones_distribucion].sort_by! { |fila| orden_externo(fila[:registro][:distribution_ext]) }
    plan[:actualizaciones_maestro].sort_by! { |fila| orden_externo(fila[:registro][:master_ext]) }
    plan[:actualizaciones_balance].sort_by! { |fila| orden_externo(fila[:registro][:distribution_ext]) }
    plan[:inserciones_distribucion].sort_by! { |fila| orden_externo(fila[:registro][:distribution_ext]) }
    plan[:inserciones_balance].sort_by! { |fila| orden_externo(fila[:registro][:distribution_ext]) }
    plan[:detalles_distribucion].sort_by! { |fila| fila[:uuid].to_s }
    plan[:detalles_maestro].sort_by! { |fila| fila[:uuid].to_s }
    plan[:detalles_alta].sort_by! { |fila| fila[:uuid].to_s }
    plan[:advertencias].sort_by! do |fila|
      [fila[:distribution_ext].to_s.to_i, fila[:tipo].to_s]
    end
    plan[:descuadres_ithic].sort_by! { |fila| orden_externo(fila[:registro][:distribution_ext]) }
  end

  def orden_externo(valor)
    texto = valor.to_s
    [texto.to_i, texto]
  end

  def texto(valor)
    valor.to_s.strip
  end

  def presente?(valor)
    !texto(valor).empty?
  end

  def decimal(valor)
    limpio = texto(valor)
    return nil if limpio.empty?

    BigDecimal(limpio)
  rescue ArgumentError
    raise ErrorMigracion, "Valor decimal inválido: #{valor.inspect}"
  end

  def decimal_requerido(fila, campo, externo)
    valor = decimal(fila[campo])
    if valor.nil?
      raise ErrorMigracion, "La distribución #{externo} no tiene #{campo}"
    end

    valor
  end

  def r2(valor)
    return nil if valor.nil?

    BigDecimal(valor.to_s).round(2)
  end

  def r2_cero(valor)
    (decimal(valor) || BigDecimal("0")).round(2)
  end

  def uuid_postgres(valor)
    uuid = Ithic::Normalizador.uuid_postgres(valor)
    unless uuid.match?(/\A[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\z/)
      raise ErrorMigracion, "UUID inválido: #{valor.inspect}"
    end

    uuid
  end

  def formatear(valor)
    decimal(valor)&.to_s("F") || ""
  end

  def etiqueta_resultado(resumen_plan)
    return "NO CUADRA" unless resumen_plan[:cuadra]
    return "CUADRA vs ITHIC (con #{resumen_plan[:descuadres_ithic]} descuadres internos ITHIC)" if resumen_plan[:descuadres_ithic].positive?

    "CUADRA"
  end

  def resumen(plan)
    campos = plan[:resumen_campos]
    {
      filas_archivo: plan[:filas_archivo].size,
      distribuciones_archivo: plan[:registros].size,
      distribuciones_duplicadas: plan[:registros].count { |registro| registro[:filas] > 1 },
      filas_duplicadas: plan[:registros].sum { |registro| registro[:filas] - 1 },
      distribuciones_dsm: plan[:dsm][:distribuciones].size,
      actualizaciones_distribucion: plan[:actualizaciones_distribucion].size,
      actualizaciones_maestro: plan[:actualizaciones_maestro].size,
      actualizaciones_balance: plan[:actualizaciones_balance].size,
      inserciones_distribucion: plan[:inserciones_distribucion].size,
      inserciones_balance: plan[:inserciones_balance].size,
      detalles: plan[:detalles_distribucion].size + plan[:detalles_maestro].size + plan[:detalles_alta].size,
      campos: campos,
      advertencias: plan[:advertencias].size,
      descuadres_ithic: plan[:descuadres_ithic].size,
      cuadra: plan[:actualizaciones_distribucion].empty? &&
              plan[:actualizaciones_maestro].empty? &&
              plan[:actualizaciones_balance].empty? &&
              plan[:inserciones_distribucion].empty? &&
              plan[:inserciones_balance].empty?
    }
  end

  def escribir_sql(ruta, plan, usuario)
    resumen_plan = resumen(plan)
    ahora = Time.now
    lineas = []
    lineas << "-- Cuadre Ahorro Azteca vs ITHIC"
    lineas << "-- Generado: #{ahora.strftime('%Y-%m-%d %H:%M:%S')}"
    lineas << "-- Archivo ITHIC: #{plan[:archivo]}"
    lineas << "-- Área: AHORRO AZTECA (BUA #{BUA_AHORRO_AZTECA})"
    lineas << "-- created_by / updated_by / requested_by: #{usuario}"
    lineas << "--"
    lineas << "-- Resumen"
    lineas << "--   Filas ITHIC: #{resumen_plan[:filas_archivo]} " \
             "(#{resumen_plan[:distribuciones_archivo]} distribuciones únicas, " \
             "#{resumen_plan[:distribuciones_duplicadas]} con filas duplicadas)"
    lineas << "--   Distribuciones DSM: #{resumen_plan[:distribuciones_dsm]}"
    lineas << "--   Actualizaciones distribución: #{resumen_plan[:actualizaciones_distribucion]} " \
             "(#{describir_campos(campos_distribucion(resumen_plan[:campos]))})"
    lineas << "--   Actualizaciones master: #{resumen_plan[:actualizaciones_maestro]}"
    lineas << "--   Actualizaciones saldo OI: #{resumen_plan[:actualizaciones_balance]}"
    lineas << "--   Altas distribución: #{resumen_plan[:inserciones_distribucion]}"
    lineas << "--   Altas saldo OI: #{resumen_plan[:inserciones_balance]}"
    lineas << "--   Bitácoras: #{resumen_plan[:detalles]}"
    unless plan[:advertencias].empty?
      lineas << "--"
      lineas << "-- ADVERTENCIAS: #{plan[:advertencias].size} (revisar antes de ejecutar)"
      plan[:advertencias].each do |advertencia|
        lineas << "-- - #{identificar(advertencia)}: #{advertencia[:detalle]}"
      end
    end
    unless plan[:descuadres_ithic].empty?
      lineas << "--"
      lineas << "-- DESCUADRES INTERNOS DEL ARCHIVO ITHIC: #{plan[:descuadres_ithic].size}"
      plan[:descuadres_ithic].each do |descuadre|
        lineas << "-- - #{identificar(descuadre)}: #{descuadre[:detalle]}"
      end
    end
    lineas << ""
    lineas << "BEGIN;"
    lineas << ""

    seccion(lineas, "1.1 Bitácora de cambios de monto (distribución y master)")
    (plan[:detalles_distribucion] + plan[:detalles_maestro]).each do |detalle|
      lineas.concat(sentencia_detalle_actualizacion(detalle, usuario))
    end
    lineas << "-- Sin bitácoras de cambios de monto." if (plan[:detalles_distribucion] + plan[:detalles_maestro]).empty?
    lineas << ""

    seccion(lineas, "1.2 Distribuciones Ahorro Azteca")
    if plan[:actualizaciones_distribucion].empty?
      lineas << "-- Sin actualizaciones de distribución."
    else
      plan[:actualizaciones_distribucion].each do |actualizacion|
        lineas.concat(sentencia_actualizacion_distribucion(actualizacion, usuario))
      end
    end
    lineas << ""

    seccion(lineas, "1.3 Master")
    if plan[:actualizaciones_maestro].empty?
      lineas << "-- Sin actualizaciones de master."
    else
      plan[:actualizaciones_maestro].each do |actualizacion|
        lineas.concat(sentencia_actualizacion_maestro(actualizacion, usuario))
      end
    end
    lineas << ""

    seccion(lineas, "1.4 Saldos OI")
    if plan[:actualizaciones_balance].empty?
      lineas << "-- Sin actualizaciones de saldo OI."
    else
      plan[:actualizaciones_balance].each do |actualizacion|
        lineas.concat(sentencia_actualizacion_balance(actualizacion, usuario))
      end
    end
    lineas << ""

    seccion(lineas, "2.1 Distribuciones Ahorro Azteca faltantes")
    if plan[:inserciones_distribucion].empty?
      lineas << "-- Sin altas de distribución."
    else
      plan[:inserciones_distribucion].each do |insercion|
        lineas.concat(sentencia_insercion_distribucion(insercion, usuario))
      end
    end
    lineas << ""

    seccion(lineas, "2.2 Bitácora de las altas")
    if plan[:detalles_alta].empty?
      lineas << "-- Sin bitácoras de altas."
    else
      plan[:detalles_alta].each do |detalle|
        lineas.concat(sentencia_detalle_alta(detalle, usuario))
      end
    end
    lineas << ""

    seccion(lineas, "2.3 Saldos OI faltantes")
    if plan[:inserciones_balance].empty?
      lineas << "-- Sin altas de saldo OI."
    else
      plan[:inserciones_balance].each do |insercion|
        lineas.concat(sentencia_insercion_balance(insercion, usuario))
      end
    end
    lineas << ""
    lineas << "COMMIT;"

    FileUtils.mkdir_p(File.dirname(ruta))
    File.write(ruta, lineas.join("\n") + "\n")
  end

  def seccion(lineas, titulo)
    lineas << "-- ---------------------------------------------------------------------------"
    lineas << "-- #{titulo}"
    lineas << "-- ---------------------------------------------------------------------------"
  end

  def sentencia_detalle_actualizacion(detalle, usuario)
    guard = if detalle[:guard] == :maestro
              "SELECT 1 FROM core.contracts_investment_distributions m " \
              "WHERE m.contract_investment_distribution_id = #{lit(detalle[:uuid])} " \
              "AND round(m.amount::numeric, 2) = round(#{lit(detalle[:inicial])}::numeric, 2)"
            else
              "SELECT 1 FROM core.contracts_investment_distributions cid " \
              "WHERE cid.contract_investment_distribution_id = #{lit(detalle[:uuid])} " \
              "AND round(cid.amount::numeric, 2) = round(#{lit(detalle[:inicial])}::numeric, 2)"
            end
    [
      "-- Bitácora #{detalle[:guard] == :maestro ? 'master' : 'distribución'} #{detalle[:uuid]} | " \
      "#{formatear(detalle[:inicial])} -> #{formatear(detalle[:final])} | #{detalle[:accion]}",
      "INSERT INTO core.contract_investment_details (" \
      "contract_investment_detail_id, contract_investment_distribution_id, object_status_id, " \
      "initial_amount, final_amount, amount, type_action, comments, created_by, requested_by, application_date)",
      "SELECT gen_random_uuid(), #{lit(detalle[:uuid])}, #{lit(detalle[:status])}, " \
      "#{lit(detalle[:inicial])}, #{lit(detalle[:final])}, #{lit(detalle[:monto])}, " \
      "#{lit(detalle[:accion])}, #{lit(detalle[:comentario])}, #{lit(usuario)}, #{lit(usuario)}, current_date",
      "WHERE EXISTS (#{guard});",
      ""
    ]
  end

  def sentencia_actualizacion_distribucion(actualizacion, usuario)
    registro = actualizacion[:registro]
    distribucion = actualizacion[:distribucion]
    cambios = actualizacion[:cambios]
    asignaciones = []
    asignaciones << "amount = #{lit(cambios[:amount][:nuevo])}" if cambios.key?(:amount)
    asignaciones << "percentage = #{lit(cambios[:percentage][:nuevo])}" if cambios.key?(:percentage)
    asignaciones << "blocked_amount = #{lit(cambios[:blocked_amount][:nuevo])}" if cambios.key?(:blocked_amount)
    if cambios.key?(:complement_amount)
      asignaciones << "complement_amount = #{lit(cambios[:complement_amount][:nuevo])}"
    end
    asignaciones << "updated_by = #{lit(usuario)}"
    asignaciones << "updated_at = now()"

    [
      "-- Distribución #{registro[:distribution_ext]} | contrato #{registro[:contrato_ext]} | " \
      "#{cambios.keys.join(', ')} | UUID #{distribucion['CONTRACT_INVESTMENT_DISTRIBUTION_ID']}",
      "UPDATE core.contracts_investment_distributions",
      "SET #{asignaciones.join(",\n    ")}",
      "WHERE external_id = #{lit(registro[:distribution_ext])}",
      "  AND business_area_id = #{lit(AREA_AHORRO_AZTECA)};",
      ""
    ]
  end

  def sentencia_actualizacion_maestro(actualizacion, usuario)
    registro = actualizacion[:registro]
    maestro = actualizacion[:maestro]
    [
      "-- Master #{registro[:master_ext]} | contrato #{registro[:contrato_ext]} | " \
      "regla #{formatear(actualizacion[:cambio][:anterior])} -> #{formatear(actualizacion[:cambio][:nuevo])} | " \
      "AMOUNT_MASTER archivo #{formatear(registro[:amount_master])} | " \
      "UUID #{maestro['CONTRACT_INVESTMENT_DISTRIBUTION_ID']}",
      "UPDATE core.contracts_investment_distributions",
      "SET amount = #{lit(actualizacion[:cambio][:nuevo])},",
      "    updated_by = #{lit(usuario)},",
      "    updated_at = now()",
      "WHERE external_id = #{lit(registro[:master_ext])}",
      "  AND master = true;",
      ""
    ]
  end

  def sentencia_actualizacion_balance(actualizacion, usuario)
    registro = actualizacion[:registro]
    balance = actualizacion[:balance]
    cambios = actualizacion[:cambios]
    asignaciones = []
    if !presente?(balance["EXTERNAL_ID"]) && presente?(registro[:bal_ext])
      asignaciones << "external_id = #{lit(registro[:bal_ext])}"
    end
    asignaciones.concat(cambios.map { |campo, cambio| "#{campo} = #{lit(cambio[:nuevo])}" })
    asignaciones << "updated_by = #{lit(usuario)}"
    asignaciones << "updated_at = now()"
    [
      "-- Saldo OI #{balance['EXTERNAL_ID'] || 'sin external_id'} | distribución #{registro[:distribution_ext]} | " \
      "#{cambios.keys.join(', ')} | UUID #{balance['BALANCES_CONTRACTS_OI_ID']}",
      "UPDATE core.balances_contracts_oi",
      "SET #{asignaciones.join(",\n    ")}",
      "WHERE balances_contracts_oi_id = #{lit(balance['BALANCES_CONTRACTS_OI_ID'])};",
      ""
    ]
  end

  def sentencia_insercion_distribucion(insercion, usuario)
    registro = insercion[:registro]
    contrato = insercion[:contrato]
    columnas = %w[
      contract_investment_distribution_id external_id contract_id business_area_id
      cat_investment_contract_type_id object_status_id subsidiary_id company_id customer_id
      name short_name begin_date end_date amount percentage master consumed_amount
      blocked_amount complement_amount created_by created_at
    ]
    valores = [
      lit(registro[:distribution_uuid]),
      lit(registro[:distribution_ext]),
      lit(contrato["CONTRACT_ID"]),
      lit(AREA_AHORRO_AZTECA),
      lit(contrato["CAT_INVESTMENT_CONTRACT_TYPE_ID"]),
      lit(ESTATUS_ACTIVO),
      lit(contrato["SUBSIDIARY_ID"]),
      lit(contrato["COMPANY_ID"]),
      lit(contrato["CUSTOMER_ID"]),
      lit(contrato["SHORT_NAME"]),
      lit(contrato["SHORT_NAME"]),
      lit(contrato["BEGIN_DATE"]),
      lit(contrato["END_DATE"]),
      lit(registro[:amount]),
      lit(registro[:percentage]),
      "false",
      "0",
      lit(registro[:blocked_presente] ? registro[:blocked_amount] : nil),
      lit(registro[:complement_presente] ? registro[:complement_amount] : nil),
      lit(usuario),
      "now()"
    ]
    [
      "-- Alta distribución #{registro[:distribution_ext]} | contrato #{registro[:contrato_ext]} | " \
      "#{contrato['SHORT_NAME']} | UUID #{registro[:distribution_uuid]}",
      "INSERT INTO core.contracts_investment_distributions (#{columnas.join(', ')})",
      "VALUES (#{valores.join(', ')})",
      "ON CONFLICT DO NOTHING;",
      ""
    ]
  end

  def sentencia_detalle_alta(detalle, usuario)
    [
      "-- Bitácora alta distribución #{detalle[:uuid]} | 0 -> #{formatear(detalle[:final])} | #{detalle[:accion]}",
      "INSERT INTO core.contract_investment_details (" \
      "contract_investment_detail_id, contract_investment_distribution_id, object_status_id, " \
      "initial_amount, final_amount, amount, type_action, comments, created_by, requested_by, application_date)",
      "SELECT gen_random_uuid(), #{lit(detalle[:uuid])}, #{lit(detalle[:status])}, 0, " \
      "#{lit(detalle[:final])}, #{lit(detalle[:final].abs)}, #{lit(detalle[:accion])}, " \
      "#{lit(detalle[:comentario])}, #{lit(usuario)}, #{lit(usuario)}, current_date",
      "WHERE NOT EXISTS (" \
      "SELECT 1 FROM core.contract_investment_details d " \
      "WHERE d.contract_investment_distribution_id = #{lit(detalle[:uuid])});",
      ""
    ]
  end

  def sentencia_insercion_balance(insercion, usuario)
    registro = insercion[:registro]
    distribucion = insercion[:distribucion]
    contrato = insercion[:contrato]
    contract_id = distribucion ? distribucion["CONTRACT_ID"] : contrato["CONTRACT_ID"]
    dist_uuid = distribucion ? distribucion["CONTRACT_INVESTMENT_DISTRIBUTION_ID"] : registro[:distribution_uuid]
    subsidiary_id = distribucion ? distribucion["SUBSIDIARY_ID"] : contrato["SUBSIDIARY_ID"]
    business_area_id = distribucion ? distribucion["BUSINESS_AREA_ID"] : AREA_AHORRO_AZTECA
    cat_type_id = distribucion ? distribucion["CAT_INVESTMENT_CONTRACT_TYPE_ID"] : contrato["CAT_INVESTMENT_CONTRACT_TYPE_ID"]
    origen = insercion[:origen] == :alta ? "distribución nueva" : "distribución existente"
    columnas = %w[
      balances_contracts_oi_id external_id contract_id contract_investment_distribution_id
      subsidiary_id business_area_id cat_investment_contract_type_id object_status_id
      investment_amount consumption_investment_amount balance_investment_amount
      created_by created_at
    ]
    valores = [
      lit(insercion[:uuid]),
      lit(registro[:bal_ext]),
      lit(contract_id),
      lit(dist_uuid),
      lit(subsidiary_id),
      lit(business_area_id),
      lit(cat_type_id),
      lit(ESTATUS_ACTIVO),
      lit(registro[:bal_investment]),
      lit(registro[:bal_consumption]),
      lit(registro[:bal_balance]),
      lit(usuario),
      "now()"
    ]
    [
      "-- Alta saldo OI #{registro[:bal_ext]} | distribución #{registro[:distribution_ext]} | " \
      "#{origen} | UUID #{dist_uuid}",
      "INSERT INTO core.balances_contracts_oi (#{columnas.join(', ')})",
      "SELECT #{valores.join(', ')}",
      "WHERE NOT EXISTS (" \
      "SELECT 1 FROM core.balances_contracts_oi b " \
      "WHERE b.external_id = #{lit(registro[:bal_ext])} " \
      "OR b.contract_investment_distribution_id = #{lit(dist_uuid)});",
      ""
    ]
  end

  def escribir_reporte(plan, ruta_md, ruta_csv)
    resumen_plan = resumen(plan)
    escribir_csv(plan, ruta_csv)
    escribir_md(plan, ruta_md, ruta_csv, resumen_plan)
  end

  def escribir_csv(plan, ruta)
    FileUtils.mkdir_p(File.dirname(ruta))
    CSV.open(ruta, "w") do |csv|
      csv << %w[
        TIPO_DIFERENCIA DISTRIBUTION_EXTERNAL_ID CONTRACT_EXTERNAL_ID CAMPO
        ITHIC DSM DIFERENCIA DETALLE
      ]
      plan[:actualizaciones_distribucion].each do |actualizacion|
        registro = actualizacion[:registro]
        actualizacion[:cambios].each do |campo, cambio|
          csv << ["DISTRIBUCION", registro[:distribution_ext], registro[:contrato_ext], campo,
                  formatear(cambio[:nuevo]), formatear(cambio[:anterior]),
                  formatear(cambio[:nuevo] - cambio[:anterior]), "Actualizar distribución"]
        end
      end
      plan[:actualizaciones_maestro].each do |actualizacion|
        registro = actualizacion[:registro]
        cambio = actualizacion[:cambio]
        csv << ["MASTER", registro[:distribution_ext], registro[:contrato_ext], "master_amount_regla",
                formatear(cambio[:nuevo]), formatear(cambio[:anterior]),
                formatear(cambio[:nuevo] - cambio[:anterior]),
                "Actualizar master #{registro[:master_ext]} con regla; " \
                "AMOUNT_MASTER archivo=#{formatear(registro[:amount_master])}"]
      end
      plan[:actualizaciones_balance].each do |actualizacion|
        registro = actualizacion[:registro]
        actualizacion[:cambios].each do |campo, cambio|
          csv << ["BALANCE", registro[:distribution_ext], registro[:contrato_ext], campo,
                  formatear(cambio[:nuevo]), formatear(cambio[:anterior]),
                  formatear(cambio[:nuevo] - cambio[:anterior]), "Actualizar saldo OI"]
        end
      end
      plan[:inserciones_distribucion].each do |insercion|
        registro = insercion[:registro]
        csv << ["FALTA_DISTRIBUCION", registro[:distribution_ext], registro[:contrato_ext], "amount",
                formatear(registro[:amount]), "", formatear(registro[:amount]), "Alta de distribución"]
      end
      plan[:inserciones_balance].each do |insercion|
        registro = insercion[:registro]
        csv << ["FALTA_BALANCE", registro[:distribution_ext], registro[:contrato_ext], "investment_amount",
                formatear(registro[:bal_investment]), "", formatear(registro[:bal_investment]),
                "Alta de saldo OI #{registro[:bal_ext]}"]
      end
      plan[:descuadres_ithic].each do |descuadre|
        registro = descuadre[:registro]
        csv << ["DESCUADRE_ITHIC", registro[:distribution_ext], registro[:contrato_ext], "amount_vs_balance",
                formatear(registro[:amount]), formatear(registro[:bal_investment]), "", descuadre[:detalle]]
      end
      plan[:advertencias].each do |advertencia|
        csv << ["ADVERTENCIA", advertencia[:distribution_ext], advertencia[:contrato_ext],
                advertencia[:tipo], "", "", "", advertencia[:detalle]]
      end
    end
  end

  def escribir_md(plan, ruta, ruta_csv, resumen_plan)
    lineas = []
    lineas << "# Cuadre Ahorro Azteca vs ITHIC"
    lineas << ""
    lineas << "- Archivo ITHIC: `#{ruta_relativa(plan[:archivo])}`"
    lineas << "- Área DSM: `core.business_areas` AHORRO AZTECA (BUA #{BUA_AHORRO_AZTECA})"
    lineas << "- Fecha de ejecución: #{Time.now.strftime('%Y-%m-%d %H:%M:%S')}"
    lineas << "- Conexión: `#{ENV['CONNECTION_STRING']}` / base `#{ENV['DATABASE']}` / usuario `#{ENV['USER']}`"
    lineas << "- Resultado: **#{etiqueta_resultado(resumen_plan)}**"
    lineas << ""
    lineas << "## Resumen"
    lineas << ""
    lineas << "| Métrica | Cantidad |"
    lineas << "| --- | ---: |"
    lineas << "| Filas ITHIC | #{resumen_plan[:filas_archivo]} |"
    lineas << "| Distribuciones únicas ITHIC | #{resumen_plan[:distribuciones_archivo]} |"
    lineas << "| Distribuciones con filas duplicadas | #{resumen_plan[:distribuciones_duplicadas]} " \
              "(#{resumen_plan[:filas_duplicadas]} filas extra) |"
    lineas << "| Distribuciones en DSM | #{resumen_plan[:distribuciones_dsm]} |"
    lineas << "| Actualizaciones de distribución | #{resumen_plan[:actualizaciones_distribucion]} |"
    lineas << "| Actualizaciones de master | #{resumen_plan[:actualizaciones_maestro]} |"
    lineas << "| Actualizaciones de saldo OI | #{resumen_plan[:actualizaciones_balance]} |"
    lineas << "| Altas de distribución | #{resumen_plan[:inserciones_distribucion]} |"
    lineas << "| Altas de saldo OI | #{resumen_plan[:inserciones_balance]} |"
    lineas << "| Bitácoras a insertar | #{resumen_plan[:detalles]} |"
    lineas << "| Advertencias | #{resumen_plan[:advertencias]} |"
    lineas << "| Descuadres internos ITHIC | #{resumen_plan[:descuadres_ithic]} |"
    lineas << ""
    lineas << "### Diferencias por campo"
    lineas << ""
    lineas << "| Campo | Diferencias |"
    lineas << "| --- | ---: |"
    campos_ordenados = resumen_plan[:campos].sort_by { |campo, _| campo.to_s }
    if campos_ordenados.empty?
      lineas << "| — | 0 |"
    else
      campos_ordenados.each { |campo, cantidad| lineas << "| #{campo} | #{cantidad} |" }
    end
    lineas << ""
    lineas << "## Actualizaciones de distribución"
    lineas << ""
    lineas.concat(tabla_actualizaciones(plan[:actualizaciones_distribucion], :distribucion))
    lineas << ""
    lineas << "## Actualizaciones de master"
    lineas << ""
    lineas.concat(tabla_actualizaciones(plan[:actualizaciones_maestro], :maestro))
    lineas << ""
    lineas << "## Actualizaciones de saldo OI"
    lineas << ""
    lineas.concat(tabla_actualizaciones(plan[:actualizaciones_balance], :balance))
    lineas << ""
    lineas << "## Distribuciones faltantes"
    lineas << ""
    if plan[:inserciones_distribucion].empty?
      lineas << "Sin altas de distribución."
    else
      lineas << "| DISTRIBUTION_EXTERNAL_ID | CONTRACT_EXTERNAL_ID | MONTO ITHIC | PORCENTAJE | UUID |"
      lineas << "| --- | --- | ---: | ---: | --- |"
      plan[:inserciones_distribucion].each do |insercion|
        registro = insercion[:registro]
        lineas << "| #{celda(registro[:distribution_ext])} | #{celda(registro[:contrato_ext])} | " \
                  "#{formatear(registro[:amount])} | #{formatear(registro[:percentage])} | " \
                  "#{celda(registro[:distribution_uuid])} |"
      end
    end
    lineas << ""
    lineas << "## Saldos OI faltantes"
    lineas << ""
    if plan[:inserciones_balance].empty?
      lineas << "Sin altas de saldo OI."
    else
      lineas << "Total: #{plan[:inserciones_balance].size}. Se muestran los primeros 50; el detalle completo " \
                "está en el CSV."
      lineas << ""
      lineas << "| DISTRIBUTION_EXTERNAL_ID | BAL_EXTERNAL_ID | INVESTMENT | CONSUMPTION | BALANCE |"
      lineas << "| --- | --- | ---: | ---: | ---: |"
      plan[:inserciones_balance].first(50).each do |insercion|
        registro = insercion[:registro]
        lineas << "| #{celda(registro[:distribution_ext])} | #{celda(registro[:bal_ext])} | " \
                  "#{formatear(registro[:bal_investment])} | #{formatear(registro[:bal_consumption])} | " \
                  "#{formatear(registro[:bal_balance])} |"
      end
    end
    lineas << ""
    lineas << "## Descuadres internos del archivo ITHIC"
    lineas << ""
    if plan[:descuadres_ithic].empty?
      lineas << "Sin descuadres internos."
    else
      plan[:descuadres_ithic].each do |descuadre|
        lineas << "- #{identificar(descuadre)}: #{descuadre[:detalle]}"
      end
    end
    lineas << ""
    lineas << "## Advertencias"
    lineas << ""
    if plan[:advertencias].empty?
      lineas << "Sin advertencias."
    else
      plan[:advertencias].each do |advertencia|
        lineas << "- #{identificar(advertencia)}: #{advertencia[:detalle]}"
      end
    end
    lineas << ""
    lineas << "## Archivos generados"
    lineas << ""
    lineas << "- `#{ruta_relativa(ruta_csv)}`"
    lineas << ""

    FileUtils.mkdir_p(File.dirname(ruta))
    File.write(ruta, lineas.join("\n"))
  end

  def tabla_actualizaciones(actualizaciones, tipo)
    return ["Sin diferencias."] if actualizaciones.empty?

    lineas = []
    case tipo
    when :maestro
      lineas << "| MASTER_EXTERNAL_ID | CONTRACT_EXTERNAL_ID | CAMPO | REGLA | DSM | DIFERENCIA | AMOUNT_MASTER ARCHIVO |"
      lineas << "| --- | --- | --- | ---: | ---: | ---: | ---: |"
      actualizaciones.each do |actualizacion|
        registro = actualizacion[:registro]
        cambio = actualizacion[:cambio]
        lineas << "| #{celda(registro[:master_ext])} | #{celda(registro[:contrato_ext])} | master_amount_regla | " \
                  "#{formatear(cambio[:nuevo])} | #{formatear(cambio[:anterior])} | " \
                  "#{formatear(cambio[:nuevo] - cambio[:anterior])} | " \
                  "#{formatear(registro[:amount_master])} |"
      end
    else
      lineas << "| DISTRIBUTION_EXTERNAL_ID | CONTRACT_EXTERNAL_ID | CAMPO | ITHIC | DSM | DIFERENCIA |"
      lineas << "| --- | --- | --- | ---: | ---: | ---: |"
      actualizaciones.each do |actualizacion|
        registro = actualizacion[:registro]
        actualizacion[:cambios].each do |campo, cambio|
          lineas << "| #{celda(registro[:distribution_ext])} | #{celda(registro[:contrato_ext])} | #{campo} | " \
                    "#{formatear(cambio[:nuevo])} | #{formatear(cambio[:anterior])} | " \
                    "#{formatear(cambio[:nuevo] - cambio[:anterior])} |"
        end
      end
    end
    lineas
  end

  def describir_campos(campos)
    return "sin cambios" if campos.empty?

    campos.sort_by { |campo, _| campo.to_s }.map { |campo, cantidad| "#{campo}: #{cantidad}" }.join(", ")
  end

  def campos_distribucion(campos)
    campos.slice(:amount, :percentage, :blocked_amount, :complement_amount)
  end

  def campos_maestro(campos)
    campos.slice(:master_amount)
  end

  def campos_balance(campos)
    campos.slice(:investment_amount, :consumption_investment_amount, :balance_investment_amount)
  end

  def identificar(dato)
    registro = dato[:registro] || dato
    distribution_ext = dato[:distribution_ext] || registro[:distribution_ext]
    contrato_ext = dato[:contrato_ext] || registro[:contrato_ext]
    partes = []
    partes << "distribución #{distribution_ext}" if distribution_ext
    partes << "contrato #{contrato_ext}" if contrato_ext
    partes.empty? ? "general" : partes.join(" / ")
  end

  def celda(valor)
    valor.to_s.gsub("|", "\\|").gsub(/\r?\n/, " ")
  end

  def ruta_relativa(ruta)
    Pathname.new(ruta).relative_path_from(Pathname.new(RAIZ_PROYECTO)).to_s
  rescue ArgumentError
    ruta.to_s
  end

  def lit(valor)
    Ithic::Sql.literal(valor)
  end
end
