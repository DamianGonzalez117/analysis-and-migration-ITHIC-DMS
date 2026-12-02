#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require "optparse"
require "pathname"

require_relative "comun"

module MigracionAhorroAzteca
  module GeneradorSql
    extend MigracionAhorroAzteca

    module_function

    def ejecutar(argv)
      opciones = parsear(argv)
      describir_conexion
      base = nil

      begin
        base = conexion
        usuario = opciones[:usuario] || usuario_migracion
        ruta_sql = opciones[:sql] || ruta_sql_por_defecto
        datos = leer_registros(opciones[:archivo])
        puts "Archivo ITHIC: #{datos[:ruta]}"

        dsm = cargar_dsm(base, datos[:registros])
        plan = construir_plan(datos, dsm)
        resumen_plan = resumen(plan)

        escribir_sql(ruta_sql, plan, usuario)
        imprimir_resumen(resumen_plan, usuario, ruta_sql, plan)
        puts "\nSimulación: no se ejecutó nada. Revisa el SQL y ejecútalo desde DataGrip."
        0
      rescue Ithic::ErrorIthic, PG::Error, OptionParser::ParseError, ErrorMigracion => e
        warn "\nERROR: #{e.message}"
        1
      ensure
        base&.cerrar
      end
    end

    def parsear(argv)
      opciones = { archivo: RUTA_ARCHIVO, sql: nil, usuario: nil }
      parser = OptionParser.new do |opts|
        opts.banner = "Uso: bundle exec ruby scripts/migracion_ahorro_azteca/generar_sql_ahorro_azteca.rb [--archivo RUTA] [--sql RUTA]"
        opts.on("-a", "--archivo RUTA", "Archivo ITHIC separado por |") { |ruta| opciones[:archivo] = ruta }
        opts.on("--sql RUTA", "Ruta del SQL generado") { |ruta| opciones[:sql] = ruta }
        opts.on("--usuario USUARIO", "created_by/updated_by/requested_by") do |usuario|
          opciones[:usuario] = usuario
        end
        opts.on("-h", "--help", "Muestra esta ayuda") do
          puts opts
          exit(0)
        end
      end
      parser.parse!(argv)

      raise ErrorMigracion, "Argumentos no reconocidos: #{argv.join(' ')}" unless argv.empty?

      opciones
    end

    def imprimir_resumen(resumen_plan, usuario, ruta_sql, plan)
      puts "Distribuciones ITHIC: #{resumen_plan[:distribuciones_archivo]} " \
           "(#{resumen_plan[:filas_archivo]} filas, #{resumen_plan[:distribuciones_duplicadas]} con duplicados)"
      puts "Distribuciones DSM: #{resumen_plan[:distribuciones_dsm]}"
      puts "Actualizaciones distribución: #{resumen_plan[:actualizaciones_distribucion]} " \
           "(#{describir_campos(campos_distribucion(resumen_plan[:campos]))})"
      puts "Actualizaciones master: #{resumen_plan[:actualizaciones_maestro]} " \
           "(#{describir_campos(campos_maestro(resumen_plan[:campos]))})"
      puts "Actualizaciones saldo OI: #{resumen_plan[:actualizaciones_balance]} " \
           "(#{describir_campos(campos_balance(resumen_plan[:campos]))})"
      puts "Altas distribución: #{resumen_plan[:inserciones_distribucion]}"
      puts "Altas saldo OI: #{resumen_plan[:inserciones_balance]}"
      puts "Bitácoras: #{resumen_plan[:detalles]}"
      puts "created_by / updated_by / requested_by: #{usuario}"
      puts "Advertencias: #{resumen_plan[:advertencias]}"
      plan[:advertencias].each { |advertencia| puts "  - #{identificar(advertencia)}: #{advertencia[:detalle]}" }
      puts "Descuadres internos ITHIC: #{resumen_plan[:descuadres_ithic]}"
      plan[:descuadres_ithic].each { |descuadre| puts "  - #{identificar(descuadre)}: #{descuadre[:detalle]}" }
      puts "SQL: #{ruta_sql}"
    end
  end
end

exit(MigracionAhorroAzteca::GeneradorSql.ejecutar(ARGV))
