#!/usr/bin/env ruby
# frozen_string_literal: true

require "fileutils"
require "optparse"
require "pathname"

require_relative "comun"

module MigracionAhorroAzteca
  module Comparador
    extend MigracionAhorroAzteca

    module_function

    def ejecutar(argv)
      opciones = parsear(argv)
      describir_conexion
      base = nil

      begin
        base = conexion
        datos = leer_registros(opciones[:archivo])
        puts "Archivo ITHIC: #{datos[:ruta]}"
        dsm = cargar_dsm(base, datos[:registros])
        plan = construir_plan(datos, dsm)
        resumen_plan = resumen(plan)

        imprimir_resumen(resumen_plan)
        imprimir_detalle(plan)

        rutas = escribir_reporte_planes(plan)
        puts "\nReportes:"
        puts "  - #{rutas[:md]}"
        puts "  - #{rutas[:csv]}"
        puts(resultado(resumen_plan))
        resumen_plan[:cuadra] ? 0 : 2
      rescue Ithic::ErrorIthic, PG::Error, OptionParser::ParseError, ErrorMigracion => e
        warn "\nERROR: #{e.message}"
        1
      ensure
        base&.cerrar
      end
    end

    def parsear(argv)
      opciones = { archivo: RUTA_ARCHIVO }
      parser = OptionParser.new do |opts|
        opts.banner = "Uso: bundle exec ruby scripts/migracion_ahorro_azteca/comparar_ahorro_azteca.rb [--archivo RUTA]"
        opts.on("-a", "--archivo RUTA", "Archivo ITHIC separado por |") { |ruta| opciones[:archivo] = ruta }
        opts.on("-h", "--help", "Muestra esta ayuda") do
          puts opts
          exit(0)
        end
      end
      parser.parse!(argv)

      raise ErrorMigracion, "Argumentos no reconocidos: #{argv.join(' ')}" unless argv.empty?

      opciones
    end

    def escribir_reporte_planes(plan)
      FileUtils.mkdir_p(DIR_REPORTES)
      sufijo = fecha_migracion
      ruta_md = File.join(DIR_REPORTES, "comparacion_ahorro_azteca-#{sufijo}.md")
      ruta_csv = File.join(DIR_REPORTES, "diferencias_ahorro_azteca-#{sufijo}.csv")
      escribir_reporte(plan, ruta_md, ruta_csv)
      { md: ruta_md, csv: ruta_csv }
    end

    def imprimir_resumen(resumen_plan)
      puts "Filas ITHIC: #{resumen_plan[:filas_archivo]} " \
           "(#{resumen_plan[:distribuciones_archivo]} distribuciones únicas, " \
           "#{resumen_plan[:distribuciones_duplicadas]} con filas duplicadas)"
      puts "Distribuciones DSM: #{resumen_plan[:distribuciones_dsm]}"
      puts "Actualizaciones distribución: #{resumen_plan[:actualizaciones_distribucion]} " \
           "(#{describir_campos(campos_distribucion(resumen_plan[:campos]))})"
      puts "Actualizaciones master: #{resumen_plan[:actualizaciones_maestro]} " \
           "(#{describir_campos(campos_maestro(resumen_plan[:campos]))})"
      puts "Actualizaciones saldo OI: #{resumen_plan[:actualizaciones_balance]} " \
           "(#{describir_campos(campos_balance(resumen_plan[:campos]))})"
      puts "Altas distribución: #{resumen_plan[:inserciones_distribucion]}"
      puts "Altas saldo OI: #{resumen_plan[:inserciones_balance]}"
      puts "Bitácoras a insertar: #{resumen_plan[:detalles]}"
      puts "Advertencias: #{resumen_plan[:advertencias]}"
      puts "Descuadres internos ITHIC: #{resumen_plan[:descuadres_ithic]}"
    end

    def imprimir_detalle(plan)
      unless plan[:inserciones_distribucion].empty?
        puts "\nDistribuciones faltantes en DSM:"
        plan[:inserciones_distribucion].each do |insercion|
          registro = insercion[:registro]
          puts "  #{registro[:distribution_ext]} | contrato #{registro[:contrato_ext]} | " \
               "monto #{formatear(registro[:amount])} | porcentaje #{formatear(registro[:percentage])}"
        end
      end

      unless plan[:actualizaciones_distribucion].empty?
        puts "\nDistribuciones con diferencias:"
        limite = 60
        ordenadas = plan[:actualizaciones_distribucion].sort_by do |actualizacion|
          [actualizacion[:cambios].key?(:amount) ? 0 : 1, orden_externo(actualizacion[:registro][:distribution_ext])]
        end
        ordenadas.first(limite).each do |actualizacion|
          registro = actualizacion[:registro]
          cambios = actualizacion[:cambios].map do |campo, cambio|
            "#{campo} ITHIC=#{formatear(cambio[:nuevo])} DSM=#{formatear(cambio[:anterior])}"
          end
          puts "  #{registro[:distribution_ext]} | contrato #{registro[:contrato_ext]} | #{cambios.join('; ')}"
        end
        restantes = plan[:actualizaciones_distribucion].size - limite
        puts "  ... y #{restantes} más (ver reporte CSV/Markdown)" if restantes.positive?
      end

      unless plan[:actualizaciones_maestro].empty?
        puts "\nMasters con diferencias:"
        plan[:actualizaciones_maestro].each do |actualizacion|
          registro = actualizacion[:registro]
          cambio = actualizacion[:cambio]
          puts "  #{registro[:master_ext]} | contrato #{registro[:contrato_ext]} | " \
               "REGLA=#{formatear(cambio[:nuevo])} DSM=#{formatear(cambio[:anterior])} " \
               "AMOUNT_MASTER_ARCHIVO=#{formatear(registro[:amount_master])}"
        end
      end

      unless plan[:actualizaciones_balance].empty?
        puts "\nSaldos OI con diferencias:"
        plan[:actualizaciones_balance].each do |actualizacion|
          registro = actualizacion[:registro]
          cambios = actualizacion[:cambios].map do |campo, cambio|
            "#{campo} ITHIC=#{formatear(cambio[:nuevo])} DSM=#{formatear(cambio[:anterior])}"
          end
          puts "  #{registro[:distribution_ext]} | saldo #{registro[:bal_ext]} | #{cambios.join('; ')}"
        end
      end

      unless plan[:descuadres_ithic].empty?
        puts "\nDescuadres internos del archivo ITHIC:"
        plan[:descuadres_ithic].each { |descuadre| puts "  #{identificar(descuadre)}: #{descuadre[:detalle]}" }
      end

      unless plan[:advertencias].empty?
        puts "\nAdvertencias:"
        plan[:advertencias].each { |advertencia| puts "  #{identificar(advertencia)}: #{advertencia[:detalle]}" }
      end
    end

    def resultado(resumen_plan)
      "\nResultado: #{etiqueta_resultado(resumen_plan)}"
    end
  end
end

exit(MigracionAhorroAzteca::Comparador.ejecutar(ARGV))
