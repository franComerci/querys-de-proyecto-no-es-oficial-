CREATE OR ALTER PROCEDURE Pago.sp_importarPagosDesdeCSV
    @rutaArchivo NVARCHAR(255)
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        IF OBJECT_ID('tempdb..#PagosTemp') IS NOT NULL
            DROP TABLE #PagosTemp;

        -- Estructura que coincide con el archivo CSV
        CREATE TABLE #PagosTemp (
            IdPagoExt VARCHAR(50),
            FechaStr NVARCHAR(50),
            CVU_CBU NVARCHAR(50) NULL,
            ValorStr NVARCHAR(100)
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

        PRINT 'Pagos cargados desde el CSV: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        ALTER TABLE #PagosTemp 
        ADD ID INT IDENTITY(1,1),
            IdUF INT NULL,
            Importe DECIMAL(12,2) NULL,
            FechaProcesada DATE NULL,
            NroExpensa INT NULL;

        -- Conversión de fecha (formato d/m/aaaa)
        UPDATE #PagosTemp 
        SET FechaProcesada = TRY_CONVERT(DATE, FechaStr, 103)
        WHERE FechaStr IS NOT NULL;

        -- Conversión de valores con formato $
        UPDATE #PagosTemp 
        SET Importe = TRY_CAST(
            REPLACE(REPLACE(REPLACE(ValorStr, 
                '$', ''),        
                '.', ''),        
                ',', '.')        
            AS DECIMAL(12,2))
        WHERE ValorStr IS NOT NULL;

        -- Asignar IdUF basado en CVU_CBU
        UPDATE #PagosTemp
        SET IdUF = p.idUF
        FROM #PagosTemp pt
        INNER JOIN consorcio.Persona p ON pt.CVU_CBU = p.CVU
        WHERE pt.IdUF IS NULL;

        PRINT 'Unidades funcionales asignadas: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- Asignar expensas por mes del pago
        UPDATE pt
        SET NroExpensa = e.nroExpensa
        FROM #PagosTemp pt
        INNER JOIN expensas.Expensa e ON YEAR(e.fechaGeneracion) = YEAR(pt.FechaProcesada)
                                      AND MONTH(e.fechaGeneracion) = MONTH(pt.FechaProcesada)
        INNER JOIN expensas.Prorrateo pr ON e.nroExpensa = pr.NroExpensa AND pr.IdUF = pt.IdUF
        WHERE pt.NroExpensa IS NULL 
            AND pt.IdUF IS NOT NULL 
            AND pt.FechaProcesada IS NOT NULL;

        PRINT 'Números de expensa asignados por mes: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- **DEBUG: Ver qué está pasando**
        PRINT '=== DEBUG INFORMACIÓN ===';
        
        -- Verificar cuántos registros tienen todos los datos necesarios
        SELECT 
            'Estadísticas' as Tipo,
            COUNT(*) as TotalRegistros,
            SUM(CASE WHEN FechaProcesada IS NOT NULL THEN 1 ELSE 0 END) as ConFecha,
            SUM(CASE WHEN Importe IS NOT NULL AND Importe > 0 THEN 1 ELSE 0 END) as ConImporteValido,
            SUM(CASE WHEN IdUF IS NOT NULL THEN 1 ELSE 0 END) as ConIdUF,
            SUM(CASE WHEN NroExpensa IS NOT NULL THEN 1 ELSE 0 END) as ConNroExpensa,
            SUM(CASE WHEN FechaProcesada IS NOT NULL 
                      AND Importe IS NOT NULL AND Importe > 0 
                      AND IdUF IS NOT NULL 
                      AND NroExpensa IS NOT NULL THEN 1 ELSE 0 END) as RegistrosCompletos
        FROM #PagosTemp;

        -- Verificar si ya existen pagos en la base de datos para estos registros
        SELECT 
            'Duplicados en BD' as Tipo,
            COUNT(*) as DuplicadosExistentes
        FROM #PagosTemp pt
        WHERE EXISTS (
            SELECT 1 
            FROM Pago.Pago p
            WHERE p.Fecha = pt.FechaProcesada
                AND p.Importe = pt.Importe
                AND p.CuentaOrigen = pt.CVU_CBU
                AND p.IdUF = pt.IdUF
        );

        -- **INSERT CON VERIFICACIÓN DE DUPLICADOS**
        PRINT '=== INSERTANDO PAGOS ===';
        
        BEGIN TRANSACTION;

        -- Insertar SOLO si no existe ya en Pago.Pago
        INSERT INTO Pago.Pago (Fecha, Importe, CuentaOrigen, IdUF, NroExpensa)
        SELECT 
            pt.FechaProcesada,
            pt.Importe,
            pt.CVU_CBU,
            pt.IdUF,
            pt.NroExpensa
        FROM #PagosTemp pt
        WHERE pt.FechaProcesada IS NOT NULL 
            AND pt.Importe IS NOT NULL 
            AND pt.Importe > 0 
            AND pt.IdUF IS NOT NULL 
            AND pt.NroExpensa IS NOT NULL
            AND NOT EXISTS (
                SELECT 1 
                FROM Pago.Pago p
                WHERE p.Fecha = pt.FechaProcesada
                    AND p.Importe = pt.Importe
                    AND p.CuentaOrigen = pt.CVU_CBU
                    AND p.IdUF = pt.IdUF
            );

        DECLARE @PagosInsertados INT = @@ROWCOUNT;
        PRINT 'Pagos insertados: ' + CAST(@PagosInsertados AS VARCHAR(10));

        PRINT '=== ACTUALIZANDO PRORRATEOS (SIEMPRE) ===';
        
        -- **ACTUALIZAR PRORRATEOS SIEMPRE, INDEPENDIENTEMENTE DE SI HUBO NUEVOS PAGOS**
        
        -- Paso 1: Calcular total de pagos por expensa y UF (todos los pagos existentes)
        UPDATE pr
        SET 
            PagosRecibidos = (
                SELECT ISNULL(SUM(p.Importe), 0)
                FROM Pago.Pago p
                WHERE p.NroExpensa = pr.NroExpensa 
                    AND p.IdUF = pr.IdUF
                    AND p.Importe > 0
            ),
            Deuda = 
                (ISNULL(pr.ExpensaOrdinaria, 0) + 
                 ISNULL(pr.ExpensaExtraordinaria, 0) + 
                 ISNULL(pr.SaldoAnterior, 0) + 
                 ISNULL(pr.InteresMora, 0)) 
                - (
                    SELECT ISNULL(SUM(p.Importe), 0)
                    FROM Pago.Pago p
                    WHERE p.NroExpensa = pr.NroExpensa 
                        AND p.IdUF = pr.IdUF
                        AND p.Importe > 0
                )
        FROM expensas.Prorrateo pr
        WHERE EXISTS (
            SELECT 1 
            FROM Pago.Pago p 
            WHERE p.NroExpensa = pr.NroExpensa 
                AND p.IdUF = pr.IdUF
        );

        PRINT 'Prorrateos actualizados: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- **VERIFICAR EL RESULTADO DE LA ACTUALIZACIÓN**
        PRINT '=== VERIFICACIÓN DE ACTUALIZACIÓN ===';
        SELECT 
            'Prorrateos después de actualizar' as Tipo,
            COUNT(*) as TotalProrrateos,
            SUM(PagosRecibidos) as TotalPagosRecibidos,
            SUM(Deuda) as TotalDeuda
        FROM expensas.Prorrateo;

        COMMIT TRANSACTION;

        -- Verificar el resultado final
        SELECT 'Resumen final' as Tipo, 
               @PagosInsertados as PagosInsertados,
               (SELECT COUNT(*) FROM Pago.Pago) as TotalEnTablaPago,
               (SELECT COUNT(*) FROM expensas.Prorrateo WHERE PagosRecibidos > 0) as ProrrateosConPagos,
               (SELECT SUM(Deuda) FROM expensas.Prorrateo) as DeudaTotal;

        DROP TABLE #PagosTemp;

        PRINT 'Proceso completado.';

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 
            ROLLBACK TRANSACTION;
            
        PRINT 'ERROR: ' + ERROR_MESSAGE();
        
        IF OBJECT_ID('tempdb..#PagosTemp') IS NOT NULL 
            DROP TABLE #PagosTemp;
    END CATCH;
END;
GO