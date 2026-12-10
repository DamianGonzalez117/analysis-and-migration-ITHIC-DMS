#!/usr/bin/env ruby
# frozen_string_literal: true

require_relative "comun"

module MigracionMarcas
  module Actualizador
    extend MigracionMarcas

    module_function

    def ejecutar(argv)
      opciones = parsear_opciones(argv, "actualizar_marcas.rb", accion: "Marcas y SubMarcas Actualizacion")
      cargar_env!
      describir_conexion
      base = nil
      begin
        base = conexion
        subsidiaria = subsidiaria_archivo(base)
        puts "Subsidiaria del archivo: #{subsidiaria[:numero]} #{subsidiaria[:nombre]} (#{subsidiaria[:id]})"
        comparacion = comparar(marcas, dsm(base, subsidiaria[:id]))
        imprimir_comparacion(comparacion)

        if subsidiaria_nacional?(subsidiaria)
          if comparacion[:faltan].empty?
            puts "\nNo hay external_id faltantes. Nada por actualizar."
            return 0
          end

          sentencias = sentencias_update(base, subsidiaria_id: subsidiaria[:id])
          imprimir_sentencias(sentencias)
        else
          plan = sentencias_update_subsidiaria(base, subsidiaria)
          imprimir_plan_actualizacion(plan)
          sentencias = plan[:sentencias]
          imprimir_sentencias(sentencias) unless sentencias.empty?
        end

        if sentencias.empty?
          puts "\nNo hay actualizaciones por generar."
          return 0
        end

        escribir_sql(opciones[:sql], sentencias, subsidiaria) if opciones[:sql]

        if opciones[:ejecutar]
          aplicar(base, sentencias)
          puts "\nActualización aplicada."
          ok = verificar(base, subsidiaria[:id])
          puts(ok ? "\nCUADRA: los datos coinciden." : "\nNO CUADRA: revisar el resultado.")
          ok ? 0 : 1
        else
          puts "\nSimulación: no se ejecutó nada. Usa --ejecutar para aplicar."
          0
        end
      rescue Ithic::ErrorIthic, PG::Error, ErrorMigracion => e
        warn "\nERROR: #{e.message}"
        warn "Si usas --ejecutar, el usuario de .env debe tener permisos de escritura."
        1
      ensure
        base&.cerrar
      end
    end

    def imprimir_plan_actualizacion(plan)
      puts "\nSub_brands existentes: #{plan[:actualizables]}"
      puts "Sub_brands que no existen en core.sub_brands (requieren alta con customer_brands.txt/sub_brands.txt): #{plan[:sin_sub_brand].size}"
      unless plan[:sin_sub_brand].empty?
        externos = plan[:sin_sub_brand].map { |fila| fila["EXTERNAL_ID"] }
        muestra = externos.first(20).join(", ")
        muestra += ", ..." if externos.size > 20
        puts "  external_id: #{muestra}"
      end

      unless plan[:conflictos].empty?
        puts "Conflictos de external_id (no se actualizan): #{plan[:conflictos].size}"
        plan[:conflictos].first(20).each do |conflicto|
          puts "  #{conflicto[:fila]['EXTERNAL_ID']}: ya lo usa sub_brand #{conflicto[:conflicto]['SUB_BRAND_ID']}"
        end
      end

      puts "Sentencias: #{plan[:sentencias].size}"
      puts "updated_by: #{usuario_migracion}"
    end
  end
end

exit(MigracionMarcas::Actualizador.ejecutar(ARGV))
