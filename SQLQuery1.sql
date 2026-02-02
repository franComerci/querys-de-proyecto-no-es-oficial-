CREATE OR ALTER PROCEDURE gastos.Sp_CargarGastosDesdeJson
    @JsonContent NVARCHAR(MAX),
    @Anio INT,
    @DiaVto1 INT, 
    @DiaVto2 INT,
    @RutaExcelProveedores NVARCHAR(500)
AS
BEGIN
    SET NOCOUNT ON;
    
    PRINT 'Carga desde excel y json';    
    BEGIN TRY
        PRINT 'Cargando proveedores desde excel';
        
        IF OBJECT_ID('tempdb..#ProveedoresTemp') IS NOT NULL DROP TABLE #ProveedoresTemp;
        CREATE TABLE #ProveedoresTemp (
            idConsorcio INT,
            categoria NVARCHAR(100),
            proveedor NVARCHAR(100),
            descripcion NVARCHAR(200),
            nroCuenta NVARCHAR(50)
        );
        
        DECLARE @SqlProveedores NVARCHAR(MAX);
        
        SET @SqlProveedores = 
        'INSERT INTO #ProveedoresTemp (categoria, proveedor, descripcion, nroCuenta, idConsorcio) ' +
        'SELECT ' +
        '    LTRIM(RTRIM(F1)), ' +
        '    LTRIM(RTRIM(F2)), ' +
        '    LTRIM(RTRIM(F3)), ' +
        '    LTRIM(RTRIM(F4)), ' +
        '    c.IdConsorcio ' +
        'FROM OPENROWSET( ' +
        '    ''Microsoft.ACE.OLEDB.16.0'', ' +
        '    ''Excel 12.0;Database=' + @RutaExcelProveedores + ';HDR=NO'', ' +
        '    ''SELECT * FROM [Proveedores$B2:E100]'' ' +
        ') excel ' +
        'INNER JOIN consorcio.Consorcio c ON c.NombreConsorcio = LTRIM(RTRIM(excel.F4)) ' +
        'WHERE LTRIM(RTRIM(F1)) IS NOT NULL ' +
        '  AND LTRIM(RTRIM(F4)) IS NOT NULL';
        
        EXEC sp_executesql @SqlProveedores;
        
        DECLARE @ProveedoresCargados INT = @@ROWCOUNT;
        PRINT 'Proveedores cargados: ' + CAST(@ProveedoresCargados AS VARCHAR);

        -- Log de carga de proveedores
        DECLARE @MensajeProveedores NVARCHAR(500);
        SET @MensajeProveedores = 'Proveedores cargados desde Excel: ' + CAST(@ProveedoresCargados AS VARCHAR(10)) + ' registros';
        
        EXEC report.Sp_LogReporte
            @SP = 'gastos.Sp_CargarGastosDesdeJson',
            @Tipo = 'INFO',
            @Mensaje = @MensajeProveedores,
            @RutaArchivo = @RutaExcelProveedores;
        

        PRINT 'Procesando json';
        
        -- staging 
        IF OBJECT_ID('tempdb..#stg_gasto') IS NOT NULL DROP TABLE #stg_gasto;
        CREATE TABLE #stg_gasto (
            consorcio NVARCHAR(200),
            mes_raw NVARCHAR(50),
            mes TINYINT,
            categoria NVARCHAR(100),
            importe_raw NVARCHAR(100),
            importe DECIMAL(18,2)
        );

        -- Insertar datos del Json
        INSERT INTO #stg_gasto (consorcio, mes_raw, categoria, importe_raw)
        SELECT 
            LTRIM(RTRIM(JSON_VALUE([value], '$."Nombre del consorcio"'))) as consorcio,
            LTRIM(RTRIM(JSON_VALUE([value], '$."Mes"'))) as mes_raw,
            v.categoria,
            v.importe_raw
        FROM OPENJSON(@JsonContent)
        CROSS APPLY (VALUES
            ('BANCARIOS', JSON_VALUE([value], '$."BANCARIOS"')),
            ('LIMPIEZA', JSON_VALUE([value], '$."LIMPIEZA"')),
            ('ADMINISTRACION', JSON_VALUE([value], '$."ADMINISTRACION"')),
            ('SEGUROS', JSON_VALUE([value], '$."SEGUROS"')),
            ('GASTOS GENERALES', JSON_VALUE([value], '$."GASTOS GENERALES"')),
            ('SERVICIOS PUBLICOS-AGUA', JSON_VALUE([value], '$."SERVICIOS PUBLICOS-Agua"')),
            ('SERVICIOS PUBLICOS-LUZ', JSON_VALUE([value], '$."SERVICIOS PUBLICOS-Luz"'))
        ) v(categoria, importe_raw)
        WHERE JSON_VALUE([value], '$."Nombre del consorcio"') IS NOT NULL;

 
        UPDATE #stg_gasto SET
            mes = CASE LOWER(mes_raw)
                WHEN 'enero' THEN 1 WHEN 'febrero' THEN 2 WHEN 'marzo' THEN 3
                WHEN 'abril' THEN 4 WHEN 'mayo' THEN 5 WHEN 'junio' THEN 6
                WHEN 'julio' THEN 7 WHEN 'agosto' THEN 8 WHEN 'septiembre' THEN 9
                WHEN 'octubre' THEN 10 WHEN 'noviembre' THEN 11 WHEN 'diciembre' THEN 12
                ELSE NULL
            END,
            importe = CASE 
                WHEN importe_raw IS NULL OR importe_raw = '' THEN 0
                ELSE TRY_CAST(REPLACE(REPLACE(REPLACE(importe_raw, '.', ''), ',', '.'), ' ', '') AS DECIMAL(18,2))
            END;

        PRINT 'Registros en staging JSON: ' + CAST(@@ROWCOUNT AS VARCHAR);
        
        --Veo si los consorcios del json coinciden
        IF EXISTS (
            SELECT DISTINCT s.consorcio 
            FROM #stg_gasto s 
            WHERE NOT EXISTS (
                SELECT 1 FROM consorcio.Consorcio c WHERE c.NombreConsorcio = s.consorcio
            )
        )
        BEGIN
            DECLARE @ConsorciosFaltantes NVARCHAR(1000);
            
            SELECT @ConsorciosFaltantes = ISNULL(STRING_AGG(consorcio, ', '), 'Ninguno identificado')
            FROM (SELECT DISTINCT consorcio FROM #stg_gasto s 
                  WHERE NOT EXISTS (SELECT 1 FROM consorcio.Consorcio c WHERE c.NombreConsorcio = s.consorcio)) f;
            
            DECLARE @MensajeErrorConsorcios NVARCHAR(2000);
            SET @MensajeErrorConsorcios = 'Los siguientes consorcios no existen en la base de datos: ' + @ConsorciosFaltantes;
            
            -- Log de error de consorcios faltantes
            EXEC report.Sp_LogReporte
                @SP = 'gastos.Sp_CargarGastosDesdeJson',
                @Tipo = 'ERROR',
                @Mensaje = @MensajeErrorConsorcios,
                @RutaArchivo = @RutaExcelProveedores;
            
            RAISERROR(@MensajeErrorConsorcios, 16, 1);
            RETURN;
        END

        -- Temp consorcios
        IF OBJECT_ID('tempdb..#cons') IS NOT NULL DROP TABLE #cons;
        SELECT DISTINCT c.IdConsorcio, s.consorcio
        INTO #cons
        FROM #stg_gasto s
        INNER JOIN consorcio.Consorcio c ON c.NombreConsorcio = s.consorcio;

        PRINT 'Consorcios a procesar: ' + CAST(@@ROWCOUNT AS VARCHAR);

        -- Totales por consorcio y mes
        IF OBJECT_ID('tempdb..#totales') IS NOT NULL DROP TABLE #totales;
        SELECT 
            c.IdConsorcio,
            s.mes,
            SUM(s.importe) as total,
            DATEFROMPARTS(@Anio, s.mes, 1) as fechaBase,
            EOMONTH(DATEFROMPARTS(@Anio, s.mes, 1)) as finMes
        INTO #totales
        FROM #stg_gasto s
        INNER JOIN #cons c ON c.consorcio = s.consorcio
        WHERE s.importe > 0 AND s.mes BETWEEN 1 AND 12
        GROUP BY c.IdConsorcio, s.mes;

        PRINT 'Totales calculados: ' + CAST(@@ROWCOUNT AS VARCHAR);

        -- Crear expensas
        DECLARE @ExpensasCreadas INT = 0;
        
        INSERT INTO expensas.Expensa (idConsorcio, fechaGeneracion, fechaVto1, fechaVto2, montoTotal)
        SELECT 
            t.IdConsorcio,
            t.fechaBase as fechaGeneracion,
            CASE WHEN @DiaVto1 <= DAY(t.finMes) 
                THEN DATEFROMPARTS(@Anio, t.mes, @DiaVto1)
                ELSE t.finMes END as fechaVto1,
            CASE WHEN @DiaVto2 <= DAY(t.finMes) 
                THEN DATEFROMPARTS(@Anio, t.mes, @DiaVto2)
                ELSE t.finMes END as fechaVto2,
            CASE 
                WHEN t.total > 99999999.99 THEN 99999999.99
                WHEN t.total < -99999999.99 THEN -99999999.99
                ELSE t.total
            END as montoTotal
        FROM #totales t
        WHERE NOT EXISTS (
            SELECT 1 FROM expensas.Expensa e 
            WHERE e.idConsorcio = t.IdConsorcio 
            AND YEAR(e.fechaGeneracion) = @Anio 
            AND MONTH(e.fechaGeneracion) = t.mes
        );

        SET @ExpensasCreadas = @@ROWCOUNT;

        PRINT 'Expensas creadas: ' + CAST(@ExpensasCreadas AS VARCHAR(10));

        -- Log de creación de expensas
        DECLARE @MensajeExpensas NVARCHAR(500);
        IF @ExpensasCreadas > 0
        BEGIN
            SET @MensajeExpensas = 'Expensas creadas exitosamente: ' + CAST(@ExpensasCreadas AS VARCHAR(10)) + ' registros';
            
            EXEC report.Sp_LogReporte
                @SP = 'gastos.Sp_CargarGastosDesdeJson',
                @Tipo = 'INFO',
                @Mensaje = @MensajeExpensas,
                @RutaArchivo = @RutaExcelProveedores;
        END
        ELSE
        BEGIN
            SET @MensajeExpensas = 'No se crearon nuevas expensas';
            
            EXEC report.Sp_LogReporte
                @SP = 'gastos.Sp_CargarGastosDesdeJson',
                @Tipo = 'INFO',
                @Mensaje = @MensajeExpensas,
                @RutaArchivo = @RutaExcelProveedores;
        END


        -- Tabla temporal para expensas que necesitan prorrateo
        IF OBJECT_ID('tempdb..#ExpensasSinProrrateo') IS NOT NULL DROP TABLE #ExpensasSinProrrateo;
        SELECT 
            e.nroExpensa,
            e.idConsorcio,
            e.montoTotal,
            t.mes
        INTO #ExpensasSinProrrateo
        FROM expensas.Expensa e
        INNER JOIN #totales t ON e.idConsorcio = t.IdConsorcio 
            AND YEAR(e.fechaGeneracion) = @Anio 
            AND MONTH(e.fechaGeneracion) = t.mes
        WHERE NOT EXISTS (
            SELECT 1 FROM expensas.Prorrateo p WHERE p.NroExpensa = e.nroExpensa
        );

        PRINT 'Expensas a procesar en prorrateo:' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- Calcular superficie total por consorcio
        IF OBJECT_ID('tempdb..#SuperficieConsorcio') IS NOT NULL DROP TABLE #SuperficieConsorcio;
        SELECT 
            uf.idConsorcio,
            SUM(uf.Superficie) as SuperficieTotal
        INTO #SuperficieConsorcio
        FROM consorcio.UnidadFuncional uf
        WHERE uf.idConsorcio IN (SELECT DISTINCT idConsorcio FROM #ExpensasSinProrrateo)
        GROUP BY uf.idConsorcio;

        PRINT 'Generando prorrateos iniciales...';

        -- Insertar prorrateos base (sin saldo anterior ni intereses inicialmente)
        INSERT INTO expensas.Prorrateo (
            NroExpensa, 
            IdUF, 
            Porcentaje, 
            SaldoAnterior,
            PagosRecibidos,
            InteresMora,
            ExpensaOrdinaria, 
            ExpensaExtraordinaria,
            Total, 
            Deuda
        )
        SELECT 
            esp.nroExpensa,
            uf.IdUF,
            CASE 
                WHEN sc.SuperficieTotal > 0 THEN (uf.Superficie / sc.SuperficieTotal) * 100
                ELSE 100  -- Si no hay superficie, dividir igualmente (caso extremo)
            END as Porcentaje,
            0 as SaldoAnterior, -- Se calculará después
            0 as PagosRecibidos,
            0 as InteresMora,   -- Se calculará después
            esp.montoTotal * (uf.Superficie / NULLIF(sc.SuperficieTotal, 0)) as ExpensaOrdinaria,
            0 as ExpensaExtraordinaria,
            esp.montoTotal * (uf.Superficie / NULLIF(sc.SuperficieTotal, 0)) as Total,
            esp.montoTotal * (uf.Superficie / NULLIF(sc.SuperficieTotal, 0)) as Deuda
        FROM #ExpensasSinProrrateo esp
        INNER JOIN consorcio.UnidadFuncional uf ON esp.idConsorcio = uf.idConsorcio
        INNER JOIN #SuperficieConsorcio sc ON uf.idConsorcio = sc.idConsorcio
        WHERE sc.SuperficieTotal > 0;

        DECLARE @ProrrateosGenerados INT = @@ROWCOUNT;
        PRINT 'Prorrateos base generados: ' + CAST(@ProrrateosGenerados AS VARCHAR(10));


        PRINT 'Calculando saldos anteriores e intereses para expensas creadas...';
        
        -- Tabla temporal para expensas recién creadas
        IF OBJECT_ID('tempdb..#ExpensasRecienCreadas') IS NOT NULL DROP TABLE #ExpensasRecienCreadas;
        SELECT e.nroExpensa, e.idConsorcio, t.mes
        INTO #ExpensasRecienCreadas
        FROM expensas.Expensa e
        INNER JOIN #totales t ON e.idConsorcio = t.IdConsorcio 
            AND YEAR(e.fechaGeneracion) = @Anio 
            AND MONTH(e.fechaGeneracion) = t.mes;
        
        -- Actualizar saldos anteriores Y calcular intereses automáticamente para todas las expensas
        UPDATE expensas.Prorrateo
        SET 
            SaldoAnterior = calc.SaldoAnterior,
            InteresMora = calc.InteresMora,
            Total = calc.NuevoTotal,
            Deuda = calc.NuevaDeuda
        FROM expensas.Prorrateo p
        INNER JOIN (
            SELECT 
                p.NroExpensa,
                p.IdUF,
                ISNULL(prev.Deuda, 0) as SaldoAnterior,
                CASE 
                    WHEN ISNULL(prev.Deuda, 0) > 0 
                    THEN ISNULL(prev.Deuda, 0) * 0.05 -- 5% de interés
                    ELSE 0 
                END as InteresMora,
                p.ExpensaOrdinaria + p.ExpensaExtraordinaria + ISNULL(prev.Deuda, 0) + 
                    CASE 
                        WHEN ISNULL(prev.Deuda, 0) > 0 
                        THEN ISNULL(prev.Deuda, 0) * 0.05 
                        ELSE 0 
                    END as NuevoTotal,
                p.ExpensaOrdinaria + p.ExpensaExtraordinaria + ISNULL(prev.Deuda, 0) + 
                    CASE 
                        WHEN ISNULL(prev.Deuda, 0) > 0 
                        THEN ISNULL(prev.Deuda, 0) * 0.05 
                        ELSE 0 
                    END as NuevaDeuda
            FROM expensas.Prorrateo p
            LEFT JOIN expensas.Prorrateo prev ON prev.IdUF = p.IdUF 
                AND prev.NroExpensa = (
                    SELECT MAX(NroExpensa) 
                    FROM expensas.Expensa e2 
                    WHERE e2.idConsorcio = (SELECT idConsorcio FROM expensas.Expensa WHERE nroExpensa = p.NroExpensa)
                    AND e2.nroExpensa < p.NroExpensa
                )
            WHERE p.NroExpensa IN (SELECT nroExpensa FROM #ExpensasRecienCreadas)
        ) calc ON p.NroExpensa = calc.NroExpensa AND p.IdUF = calc.IdUF;

        PRINT 'Saldos anteriores e intereses calculados para todas las expensas';

        -- Limpiar temporales
        DROP TABLE #SuperficieConsorcio;
        DROP TABLE #ExpensasSinProrrateo;
       
        IF OBJECT_ID('tempdb..#exp') IS NOT NULL DROP TABLE #exp;
        SELECT 
            c.IdConsorcio,
            s.mes,
            e.nroExpensa
        INTO #exp
        FROM #stg_gasto s
        INNER JOIN #cons c ON c.consorcio = s.consorcio
        INNER JOIN expensas.Expensa e ON e.idConsorcio = c.IdConsorcio
            AND YEAR(e.fechaGeneracion) = @Anio 
            AND MONTH(e.fechaGeneracion) = s.mes;

        PRINT 'Expensas encontradas: ' + CAST(@@ROWCOUNT AS VARCHAR);

        PRINT 'Insertando gastos';
        
        -- Insertar gastos
        DECLARE @GastosInsertados INT = 0;
        
        INSERT INTO gastos.Gasto (nroExpensa, idConsorcio, tipo, descripcion, fechaEmision, importe)
        SELECT 
            e.nroExpensa,
            c.IdConsorcio,
            CASE WHEN s.categoria = 'GASTOS GENERALES' THEN 'Extraordinario' ELSE 'Ordinario' END as tipo,
            s.categoria + ' - ' + s.mes_raw as descripcion,
            DATEFROMPARTS(@Anio, s.mes, 1) as fechaEmision,
            CASE 
                WHEN s.importe > 99999999.99 THEN 99999999.99
                WHEN s.importe < -99999999.99 THEN -99999999.99
                ELSE s.importe
            END as importe
        FROM #stg_gasto s
        INNER JOIN #cons c ON c.consorcio = s.consorcio
        INNER JOIN #exp e ON e.IdConsorcio = c.IdConsorcio AND e.mes = s.mes
        WHERE s.importe > 0;

        SET @GastosInsertados = @@ROWCOUNT;

        PRINT 'Gastos insertados: ' + CAST(@GastosInsertados AS VARCHAR(10));

        -- Log de gastos insertados
        DECLARE @MensajeGastos NVARCHAR(500);
        IF @GastosInsertados > 0
        BEGIN
            SET @MensajeGastos = 'Gastos insertados exitosamente: ' + CAST(@GastosInsertados AS VARCHAR(10)) + ' registros';
            
            EXEC report.Sp_LogReporte
                @SP = 'gastos.Sp_CargarGastosDesdeJson',
                @Tipo = 'INFO',
                @Mensaje = @MensajeGastos,
                @RutaArchivo = @RutaExcelProveedores;
        END
        ELSE
        BEGIN
            SET @MensajeGastos = 'No se insertaron gastos (posiblemente no hay importes válidos)';
            
            EXEC report.Sp_LogReporte
                @SP = 'gastos.Sp_CargarGastosDesdeJson',
                @Tipo = 'WARN',
                @Mensaje = @MensajeGastos,
                @RutaArchivo = @RutaExcelProveedores;
        END

        PRINT 'Asignando proveedores';
        
        DECLARE @GastosOrdinariosAsignados INT = 0;
        
        INSERT INTO gastos.Gasto_Ordinario (idGasto, nombreProveedor, categoria, nroFactura)
        SELECT 
            g.idGasto,
            p.proveedor as nombreProveedor,
            p.categoria,
            'FAC-' + CAST(g.idGasto as VARCHAR(20)) as nroFactura
        FROM gastos.Gasto g
        INNER JOIN #ProveedoresTemp p ON p.idConsorcio = g.idConsorcio
            AND (
                (g.descripcion LIKE '%BANCARIOS%' AND p.categoria = 'GASTOS BANCARIOS') OR
                (g.descripcion LIKE '%ADMINISTRACION%' AND p.categoria = 'GASTOS DE ADMINISTRACION') OR
                (g.descripcion LIKE '%SEGUROS%' AND p.categoria = 'SEGUROS') OR
                (g.descripcion LIKE '%LIMPIEZA%' AND p.categoria = 'GASTOS DE LIMPIEZA') OR
                (g.descripcion LIKE '%AGUA%' AND p.categoria = 'SERVICIOS PUBLICOS' AND p.proveedor = 'AYSA') OR
                (g.descripcion LIKE '%LUZ%' AND p.categoria = 'SERVICIOS PUBLICOS' AND p.proveedor = 'EDENOR')
            )
        WHERE g.tipo = 'Ordinario'
            AND NOT EXISTS (SELECT 1 FROM gastos.Gasto_Ordinario o WHERE o.idGasto = g.idGasto);

        SET @GastosOrdinariosAsignados = @@ROWCOUNT;

        PRINT 'Gastos ordinarios con proveedores: ' + CAST(@GastosOrdinariosAsignados AS VARCHAR(10));

        -- Log de gastos ordinarios asignados
        IF @GastosOrdinariosAsignados > 0
        BEGIN
            DECLARE @MensajeOrdinarios NVARCHAR(500);
            SET @MensajeOrdinarios = 'Gastos ordinarios asignados con proveedores: ' + CAST(@GastosOrdinariosAsignados AS VARCHAR(10)) + ' registros';
            
            EXEC report.Sp_LogReporte
                @SP = 'gastos.Sp_CargarGastosDesdeJson',
                @Tipo = 'INFO',
                @Mensaje = @MensajeOrdinarios,
                @RutaArchivo = @RutaExcelProveedores;
        END

        --gastos extraordinarios
        DECLARE @GastosExtraordinariosAsignados INT = 0;
        
        INSERT INTO gastos.Gasto_Extraordinario (idGasto, cuotaActual, cantCuotas)
        SELECT 
            g.idGasto,
            1 as cuotaActual,
            1 as cantCuotas
        FROM gastos.Gasto g
        WHERE g.tipo = 'Extraordinario'
            AND NOT EXISTS (SELECT 1 FROM gastos.Gasto_Extraordinario e WHERE e.idGasto = g.idGasto);
        
        SET @GastosExtraordinariosAsignados = @@ROWCOUNT;
        
        PRINT 'Gastos extraordinarios: ' + CAST(@GastosExtraordinariosAsignados AS VARCHAR(10));

        -- Log de gastos extraordinarios asignados
        IF @GastosExtraordinariosAsignados > 0
        BEGIN
            DECLARE @MensajeExtraordinarios NVARCHAR(500);
            SET @MensajeExtraordinarios = 'Gastos extraordinarios asignados: ' + CAST(@GastosExtraordinariosAsignados AS VARCHAR(10)) + ' registros';
            
            EXEC report.Sp_LogReporte
                @SP = 'gastos.Sp_CargarGastosDesdeJson',
                @Tipo = 'INFO',
                @Mensaje = @MensajeExtraordinarios,
                @RutaArchivo = @RutaExcelProveedores;
        END

        -- totales de gastos por expensa
        IF OBJECT_ID('tempdb..#GastosPorExpensa') IS NOT NULL DROP TABLE #GastosPorExpensa;
        SELECT 
            nroExpensa,
            SUM(CASE WHEN tipo = 'Ordinario' THEN importe ELSE 0 END) as TotalOrdinario,
            SUM(CASE WHEN tipo = 'Extraordinario' THEN importe ELSE 0 END) as TotalExtraordinario,
            SUM(importe) as TotalGeneral
        INTO #GastosPorExpensa
        FROM gastos.Gasto
        WHERE nroExpensa IN (SELECT DISTINCT nroExpensa FROM #exp)
        GROUP BY nroExpensa;

        -- Actualizar prorrateo con gastos reales
        DECLARE @ProrrateosActualizados INT = 0;
        
        UPDATE p
        SET 
            ExpensaOrdinaria = ISNULL(gpe.TotalOrdinario, 0) * (p.Porcentaje / 100),
            ExpensaExtraordinaria = ISNULL(gpe.TotalExtraordinario, 0) * (p.Porcentaje / 100),
            Total = ISNULL(gpe.TotalGeneral, 0) * (p.Porcentaje / 100),
            Deuda = ISNULL(gpe.TotalGeneral, 0) * (p.Porcentaje / 100)
        FROM expensas.Prorrateo p
        INNER JOIN #GastosPorExpensa gpe ON p.NroExpensa = gpe.nroExpensa
        WHERE p.NroExpensa IN (SELECT DISTINCT nroExpensa FROM #exp);

        SET @ProrrateosActualizados = @@ROWCOUNT;

        PRINT 'Prorrateos actualizados con gastos reales: ' + CAST(@ProrrateosActualizados AS VARCHAR(10));

        -- Recalcular saldos anteriores e intereses con los gastos actualizados
        UPDATE expensas.Prorrateo
        SET 
            SaldoAnterior = calc.SaldoAnterior,
            InteresMora = calc.InteresMora,
            Total = calc.NuevoTotal,
            Deuda = calc.NuevaDeuda
        FROM expensas.Prorrateo p
        INNER JOIN (
            SELECT 
                p.NroExpensa,
                p.IdUF,
                ISNULL(prev.Deuda, 0) as SaldoAnterior,
                CASE 
                    WHEN ISNULL(prev.Deuda, 0) > 0 
                    THEN ISNULL(prev.Deuda, 0) * 0.05 -- 5% de interés
                    ELSE 0 
                END as InteresMora,
                p.ExpensaOrdinaria + p.ExpensaExtraordinaria + ISNULL(prev.Deuda, 0) + 
                    CASE 
                        WHEN ISNULL(prev.Deuda, 0) > 0 
                        THEN ISNULL(prev.Deuda, 0) * 0.05 
                        ELSE 0 
                    END as NuevoTotal,
                p.ExpensaOrdinaria + p.ExpensaExtraordinaria + ISNULL(prev.Deuda, 0) + 
                    CASE 
                        WHEN ISNULL(prev.Deuda, 0) > 0 
                        THEN ISNULL(prev.Deuda, 0) * 0.05 
                        ELSE 0 
                    END as NuevaDeuda
            FROM expensas.Prorrateo p
            LEFT JOIN expensas.Prorrateo prev ON prev.IdUF = p.IdUF 
                AND prev.NroExpensa = (
                    SELECT MAX(NroExpensa) 
                    FROM expensas.Expensa e2 
                    WHERE e2.idConsorcio = (SELECT idConsorcio FROM expensas.Expensa WHERE nroExpensa = p.NroExpensa)
                    AND e2.nroExpensa < p.NroExpensa
                )
            WHERE p.NroExpensa IN (SELECT nroExpensa FROM #ExpensasRecienCreadas)
        ) calc ON p.NroExpensa = calc.NroExpensa AND p.IdUF = calc.IdUF;

        PRINT 'Saldos e intereses recalculados después de actualizar gastos';

        -- Log de prorrateos actualizados
        IF @ProrrateosActualizados > 0
        BEGIN
            DECLARE @MensajeProrrateosActualizados NVARCHAR(500);
            SET @MensajeProrrateosActualizados = 'Prorrateos actualizados con gastos reales: ' + CAST(@ProrrateosActualizados AS VARCHAR(10)) + ' registros';
            
            EXEC report.Sp_LogReporte
                @SP = 'gastos.Sp_CargarGastosDesdeJson',
                @Tipo = 'INFO',
                @Mensaje = @MensajeProrrateosActualizados,
                @RutaArchivo = @RutaExcelProveedores;
        END

        -- Log de resumen final exitoso
        DECLARE @MensajeResumen NVARCHAR(1000);
        SET @MensajeResumen = 'Carga completada exitosamente. ' +
            'Expensas: ' + CAST(@ExpensasCreadas AS VARCHAR(10)) + ', ' +
            'Gastos: ' + CAST(@GastosInsertados AS VARCHAR(10)) + ', ' +
            'Prorrateos: ' + CAST(@ProrrateosGenerados AS VARCHAR(10)) + ', ' +
            'Gastos Ordinarios: ' + CAST(@GastosOrdinariosAsignados AS VARCHAR(10)) + ', ' +
            'Gastos Extraordinarios: ' + CAST(@GastosExtraordinariosAsignados AS VARCHAR(10));

        EXEC report.Sp_LogReporte
            @SP = 'gastos.Sp_CargarGastosDesdeJson',
            @Tipo = 'INFO',
            @Mensaje = @MensajeResumen,
            @RutaArchivo = @RutaExcelProveedores;

        -- Limpiar temporales
        DROP TABLE #GastosPorExpensa;
        DROP TABLE #exp;
        DROP TABLE #totales;
        DROP TABLE #cons;
        DROP TABLE #stg_gasto;
        DROP TABLE #ProveedoresTemp;
        DROP TABLE #ExpensasRecienCreadas;
        
    END TRY
    BEGIN CATCH
        DECLARE @MensajeErrorFinal NVARCHAR(4000);
        SET @MensajeErrorFinal = 'ERROR durante la carga: ' + ERROR_MESSAGE();
        
        -- Log de error final
        EXEC report.Sp_LogReporte
            @SP = 'gastos.Sp_CargarGastosDesdeJson',
            @Tipo = 'ERROR',
            @Mensaje = @MensajeErrorFinal,
            @RutaArchivo = @RutaExcelProveedores;
            
        PRINT @MensajeErrorFinal;
        THROW;
    END CATCH
END
GO





CREATE OR ALTER PROCEDURE Pago.sp_importarPagosDesdeCSV
    @rutaArchivo NVARCHAR(255)
AS
BEGIN
    SET NOCOUNT ON;

    -- Variables para logs
    DECLARE @PagosCargadosCSV INT = 0;
    DECLARE @PagosProcesadosExitosos INT = 0;
    DECLARE @PagosOmitidos INT = 0;
    DECLARE @ErroresProcesamiento INT = 0;
    DECLARE @MensajeLog NVARCHAR(1000);

    BEGIN TRY
        IF OBJECT_ID('tempdb..#PagosTemp') IS NOT NULL
            DROP TABLE #PagosTemp;

        CREATE TABLE #PagosTemp (
            IdPago INT,
            Fecha NVARCHAR(50),
            CVU_CBU NVARCHAR(50) NULL,
            Valor NVARCHAR(100)
        );

        DECLARE @sql NVARCHAR(MAX);
        SET @sql = N'
        BULK INSERT #PagosTemp
        FROM ''' + @rutaArchivo + '''
        WITH (
            FIRSTROW = 2,
            FIELDTERMINATOR = '','',
            ROWTERMINATOR = ''\n'',
            CODEPAGE = ''65001'',
            TABLOCK
        );';
        
        EXEC sp_executesql @sql;

        SET @PagosCargadosCSV = @@ROWCOUNT;
        PRINT 'Pagos cargados desde el CSV: ' + CAST(@PagosCargadosCSV AS VARCHAR(10));

        -- Log de carga desde CSV
        SET @MensajeLog = 'Pagos cargados desde CSV: ' + CAST(@PagosCargadosCSV AS VARCHAR(10)) + ' registros';
        EXEC report.Sp_LogReporte
            @SP = 'Pago.sp_importarPagosDesdeCSV',
            @Tipo = 'INFO',
            @Mensaje = @MensajeLog,
            @RutaArchivo = @rutaArchivo;

        ALTER TABLE #PagosTemp 
        ADD ID INT IDENTITY(1,1),
            IdUF INT NULL,
            Importe DECIMAL(12,2) NULL,
            FechaProcesada DATE NULL,
            ValorLimpio NVARCHAR(100) NULL,
            NroExpensa INT NULL,
            Procesado BIT DEFAULT 0;


        -- Limpiar y convertir valores
        UPDATE #PagosTemp 
        SET ValorLimpio = REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(Valor, 
                '$', ''),        
                ' ', ''),        
                '''', ''),       
                '.', ''),        
                ',', '.')
        WHERE Valor IS NOT NULL AND Valor != '';

        PRINT 'Valores limpiados: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        UPDATE #PagosTemp 
        SET Importe = TRY_CAST(ValorLimpio AS DECIMAL(12,2))
        WHERE ValorLimpio IS NOT NULL AND ValorLimpio != '';

        PRINT 'Importes convertidos: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        UPDATE #PagosTemp 
        SET FechaProcesada = TRY_CONVERT(DATE, Fecha, 103)
        WHERE Fecha IS NOT NULL;

        -- Asignar IdUF basado en CVU_CBU
        UPDATE #PagosTemp
        SET IdUF = p.idUF
        FROM #PagosTemp pt
        INNER JOIN consorcio.Persona p ON pt.CVU_CBU = p.CVU
        WHERE pt.IdUF IS NULL;

        PRINT 'Unidades funcionales asignadas: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- Buscar expensas pendientes de pago para la UF
        UPDATE #PagosTemp
        SET NroExpensa = (
            SELECT TOP 1 pr.NroExpensa
            FROM expensas.Prorrateo pr
            INNER JOIN expensas.Expensa e ON pr.NroExpensa = e.nroExpensa
            WHERE pr.IdUF = pt.IdUF
                AND pr.Deuda > 0  -- Solo expensas con deuda pendiente
                AND e.fechaGeneracion <= pt.FechaProcesada  -- Expensas generadas antes del pago
            ORDER BY e.fechaGeneracion ASC  -- Pagar la más antigua primero
        )
        FROM #PagosTemp pt
        WHERE pt.NroExpensa IS NULL AND pt.IdUF IS NOT NULL;

        PRINT 'Números de expensa asignados por deuda pendiente: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- Si no se encontró por deuda, buscar por fecha
        UPDATE #PagosTemp
        SET NroExpensa = (
            SELECT TOP 1 pr.NroExpensa
            FROM expensas.Prorrateo pr
            INNER JOIN expensas.Expensa e ON pr.NroExpensa = e.nroExpensa
            WHERE pr.IdUF = pt.IdUF
                AND pt.FechaProcesada BETWEEN e.fechaGeneracion AND 
                    COALESCE(e.fechaVto2, DATEADD(DAY, 30, e.fechaGeneracion))
            ORDER BY e.fechaGeneracion DESC
        )
        FROM #PagosTemp pt
        WHERE pt.NroExpensa IS NULL AND pt.IdUF IS NOT NULL;

        PRINT 'Números de expensa asignados por fecha: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- Marcar como no procesados los registros sin prorrateo existente
        UPDATE #PagosTemp
        SET Procesado = 0
        WHERE NroExpensa IS NOT NULL AND IdUF IS NOT NULL
            AND NOT EXISTS (
                SELECT 1 FROM expensas.Prorrateo 
                WHERE NroExpensa = #PagosTemp.NroExpensa 
                AND IdUF = #PagosTemp.IdUF
            );

        -- Procesar pagos válidos en una sola operación
        PRINT 'Procesando pagos válidos...';

        BEGIN TRANSACTION;

        -- Insertar pagos válidos
        INSERT INTO Pago.Pago (Fecha, Importe, CuentaOrigen, IdUF, NroExpensa)
        SELECT 
            FechaProcesada,
            Importe,
            CVU_CBU,
            IdUF,
            NroExpensa
        FROM #PagosTemp
        WHERE IdPago IS NOT NULL 
            AND FechaProcesada IS NOT NULL 
            AND Importe IS NOT NULL 
            AND Importe > 0 
            AND IdUF IS NOT NULL 
            AND NroExpensa IS NOT NULL
            AND EXISTS (
                SELECT 1 FROM expensas.Prorrateo 
                WHERE NroExpensa = #PagosTemp.NroExpensa 
                AND IdUF = #PagosTemp.IdUF
            );

        SET @PagosProcesadosExitosos = @@ROWCOUNT;

        -- Actualizar prorrateos con los nuevos pagos
        UPDATE pr
        SET 
            PagosRecibidos = ISNULL(pr.PagosRecibidos, 0) + pagos.TotalPagado,
            Deuda = CASE 
                WHEN (pr.Total - (ISNULL(pr.PagosRecibidos, 0) + pagos.TotalPagado)) < 0 THEN 0
                ELSE pr.Total - (ISNULL(pr.PagosRecibidos, 0) + pagos.TotalPagado)
            END
        FROM expensas.Prorrateo pr
        INNER JOIN (
            SELECT 
                p.NroExpensa,
                p.IdUF,
                SUM(p.Importe) as TotalPagado
            FROM Pago.Pago p
            INNER JOIN #PagosTemp pt ON p.Fecha = pt.FechaProcesada 
                AND p.Importe = pt.Importe 
                AND p.IdUF = pt.IdUF
            WHERE pt.Procesado = 0  -- Solo los recién insertados
            GROUP BY p.NroExpensa, p.IdUF
        ) pagos ON pr.NroExpensa = pagos.NroExpensa AND pr.IdUF = pagos.IdUF;

        -- Marcar como procesados
        UPDATE #PagosTemp
        SET Procesado = 1
        WHERE ID IN (
            SELECT pt.ID
            FROM #PagosTemp pt
            INNER JOIN Pago.Pago p ON p.Fecha = pt.FechaProcesada 
                AND p.Importe = pt.Importe 
                AND p.IdUF = pt.IdUF
            WHERE pt.Procesado = 0
        );

        COMMIT TRANSACTION;

        PRINT 'Pagos procesados exitosamente: ' + CAST(@PagosProcesadosExitosos AS VARCHAR(10));

        -- Calcular pagos omitidos
        SELECT @PagosOmitidos = COUNT(*)
        FROM #PagosTemp
        WHERE Procesado = 0;

        -- Actualizar saldos anteriores después de procesar pagos usando enfoque basado en conjuntos
        PRINT 'Actualizando saldos anteriores después de procesar pagos...';

        -- Actualizar saldos anteriores e intereses para todas las expensas afectadas
        UPDATE expensas.Prorrateo
        SET 
            SaldoAnterior = calc.SaldoAnterior,
            InteresMora = calc.InteresMora,
            Total = calc.NuevoTotal,
            Deuda = calc.NuevaDeuda
        FROM expensas.Prorrateo p
        INNER JOIN (
            SELECT 
                p.NroExpensa,
                p.IdUF,
                ISNULL(prev.Deuda, 0) as SaldoAnterior,
                CASE 
                    WHEN ISNULL(prev.Deuda, 0) > 0 
                    THEN ISNULL(prev.Deuda, 0) * 0.05 -- 5% de interés
                    ELSE 0 
                END as InteresMora,
                p.ExpensaOrdinaria + p.ExpensaExtraordinaria + ISNULL(prev.Deuda, 0) + 
                    CASE 
                        WHEN ISNULL(prev.Deuda, 0) > 0 
                        THEN ISNULL(prev.Deuda, 0) * 0.05 
                        ELSE 0 
                    END as NuevoTotal,
                p.ExpensaOrdinaria + p.ExpensaExtraordinaria + ISNULL(prev.Deuda, 0) + 
                    CASE 
                        WHEN ISNULL(prev.Deuda, 0) > 0 
                        THEN ISNULL(prev.Deuda, 0) * 0.05 
                        ELSE 0 
                    END - ISNULL(p.PagosRecibidos, 0) as NuevaDeuda
            FROM expensas.Prorrateo p
            LEFT JOIN expensas.Prorrateo prev ON prev.IdUF = p.IdUF 
                AND prev.NroExpensa = (
                    SELECT MAX(NroExpensa) 
                    FROM expensas.Expensa e2 
                    WHERE e2.idConsorcio = (SELECT idConsorcio FROM expensas.Expensa WHERE nroExpensa = p.NroExpensa)
                    AND e2.nroExpensa < p.NroExpensa
                )
            WHERE p.NroExpensa IN (SELECT DISTINCT NroExpensa FROM #PagosTemp WHERE Procesado = 1)
        ) calc ON p.NroExpensa = calc.NroExpensa AND p.IdUF = calc.IdUF;

        PRINT 'Saldos anteriores e intereses actualizados para todas las expensas afectadas';

        DROP TABLE #PagosTemp;
        
        -- Log de resumen final
        SET @MensajeLog = 'Importación de pagos completada. ' +
            'Total CSV: ' + CAST(@PagosCargadosCSV AS VARCHAR(10)) + ', ' +
            'Procesados exitosos: ' + CAST(@PagosProcesadosExitosos AS VARCHAR(10)) + ', ' +
            'Pagos omitidos: ' + CAST(@PagosOmitidos AS VARCHAR(10)) + ', ' +
            'Errores procesamiento: ' + CAST(@ErroresProcesamiento AS VARCHAR(10));
        
        EXEC report.Sp_LogReporte
            @SP = 'Pago.sp_importarPagosDesdeCSV',
            @Tipo = 'INFO',
            @Mensaje = @MensajeLog,
            @RutaArchivo = @rutaArchivo;

        -- Log de pagos omitidos si los hay
        IF @PagosOmitidos > 0
        BEGIN
            SET @MensajeLog = 'Se omitieron ' + CAST(@PagosOmitidos AS VARCHAR(10)) + ' pagos por datos incompletos o inválidos';
            EXEC report.Sp_LogReporte
                @SP = 'Pago.sp_importarPagosDesdeCSV',
                @Tipo = 'WARN',
                @Mensaje = @MensajeLog,
                @RutaArchivo = @rutaArchivo;
        END

        PRINT 'Proceso completado.';

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 
            ROLLBACK TRANSACTION;
            
        DECLARE @MensajeError NVARCHAR(4000) = 'Error durante la importación: ' + ERROR_MESSAGE();
        
        -- Log de error general
        EXEC report.Sp_LogReporte
            @SP = 'Pago.sp_importarPagosDesdeCSV',
            @Tipo = 'ERROR',
            @Mensaje = @MensajeError,
            @RutaArchivo = @rutaArchivo;
        
        PRINT @MensajeError;
        
        IF OBJECT_ID('tempdb..#PagosTemp') IS NOT NULL 
            DROP TABLE #PagosTemp;
    END CATCH;
END;
GO
