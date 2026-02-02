CREATE OR ALTER PROCEDURE Pago.sp_importarPagosDesdeCSV
    @rutaArchivo NVARCHAR(255)
AS
BEGIN
    SET NOCOUNT ON;

    -- Variables para logs
    DECLARE @PagosCargadosCSV INT = 0;
    DECLARE @PagosProcesadosExitosos INT = 0;
    DECLARE @PagosOmitidos INT = 0;
    DECLARE @PagosDuplicados INT = 0;
    DECLARE @ErroresProcesamiento INT = 0;
    DECLARE @MensajeLog NVARCHAR(1000);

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
            NroExpensa INT NULL,
            Procesado BIT DEFAULT 0,
            EsDuplicado BIT DEFAULT 0;  -- NUEVA COLUMNA PARA DETECTAR DUPLICADOS

        -- Conversión de fecha (formato d/m/aaaa)
        PRINT 'Convirtiendo fechas formato d/m/aaaa...';
        UPDATE #PagosTemp 
        SET FechaProcesada = TRY_CONVERT(DATE, FechaStr, 103)
        WHERE FechaStr IS NOT NULL;

        -- Conversión de valores con formato $
        PRINT 'Convirtiendo valores con formato $...';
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
        PRINT 'Asignando expensas por mes del pago...';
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

        -- **DETECCIÓN DE DUPLICADOS - PARTE CLAVE**
        PRINT 'Identificando pagos duplicados...';
        
        -- Marcar duplicados dentro del mismo archivo
        UPDATE pt
        SET EsDuplicado = 1
        FROM #PagosTemp pt
        WHERE ID > (
            SELECT MIN(ID) 
            FROM #PagosTemp pt2 
            WHERE pt2.FechaProcesada = pt.FechaProcesada
                AND pt2.Importe = pt.Importe
                AND pt2.CVU_CBU = pt.CVU_CBU
                AND pt2.IdUF = pt.IdUF
        );

        -- Marcar duplicados con pagos existentes en la base de datos
        UPDATE pt
        SET EsDuplicado = 1
        FROM #PagosTemp pt
        WHERE EXISTS (
            SELECT 1 
            FROM Pago.Pago p
            WHERE p.Fecha = pt.FechaProcesada
                AND p.Importe = pt.Importe
                AND p.CuentaOrigen = pt.CVU_CBU
                AND p.IdUF = pt.IdUF
        );

        SET @PagosDuplicados = (SELECT COUNT(*) FROM #PagosTemp WHERE EsDuplicado = 1);
        PRINT 'Pagos duplicados identificados: ' + CAST(@PagosDuplicados AS VARCHAR(10));

        -- DEBUG: Ver estadísticas
        DECLARE @RegistrosValidos INT, @RegistrosDuplicados INT;
        SELECT @RegistrosValidos = COUNT(*)
        FROM #PagosTemp
        WHERE FechaProcesada IS NOT NULL 
            AND Importe IS NOT NULL 
            AND Importe > 0 
            AND IdUF IS NOT NULL 
            AND NroExpensa IS NOT NULL
            AND EsDuplicado = 0;

        SELECT @RegistrosDuplicados = COUNT(*)
        FROM #PagosTemp
        WHERE EsDuplicado = 1;

        PRINT 'Registros válidos para inserción: ' + CAST(@RegistrosValidos AS VARCHAR(10));
        PRINT 'Registros duplicados omitidos: ' + CAST(@RegistrosDuplicados AS VARCHAR(10));

        -- Procesar SOLO pagos NO duplicados
        PRINT 'Procesando pagos válidos y NO duplicados...';

        BEGIN TRANSACTION;

        -- Insertar SOLO pagos NO duplicados
        INSERT INTO Pago.Pago (Fecha, Importe, CuentaOrigen, IdUF, NroExpensa)
        SELECT 
            FechaProcesada,
            Importe,
            CVU_CBU,
            IdUF,
            NroExpensa
        FROM #PagosTemp
        WHERE FechaProcesada IS NOT NULL 
            AND Importe IS NOT NULL 
            AND Importe > 0 
            AND IdUF IS NOT NULL 
            AND NroExpensa IS NOT NULL
            AND EsDuplicado = 0;  -- FILTRO CLAVE: solo no duplicados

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
                AND p.NroExpensa = pt.NroExpensa
            WHERE pt.EsDuplicado = 0
            GROUP BY p.NroExpensa, p.IdUF
        ) pagos ON pr.NroExpensa = pagos.NroExpensa AND pr.IdUF = pagos.IdUF;

        COMMIT TRANSACTION;

        PRINT 'Pagos procesados exitosamente: ' + CAST(@PagosProcesadosExitosos AS VARCHAR(10));
        PRINT 'Pagos duplicados omitidos: ' + CAST(@PagosDuplicados AS VARCHAR(10));

        -- Calcular pagos omitidos
        SELECT @PagosOmitidos = COUNT(*)
        FROM #PagosTemp
        WHERE (FechaProcesada IS NULL OR Importe IS NULL OR IdUF IS NULL OR NroExpensa IS NULL)
            OR EsDuplicado = 1;

        -- Log de resumen final
        SET @MensajeLog = 'Importación de pagos completada. ' +
            'Total CSV: ' + CAST(@PagosCargadosCSV AS VARCHAR(10)) + ', ' +
            'Procesados exitosos: ' + CAST(@PagosProcesadosExitosos AS VARCHAR(10)) + ', ' +
            'Duplicados omitidos: ' + CAST(@PagosDuplicados AS VARCHAR(10)) + ', ' +
            'Pagos omitidos por otros motivos: ' + CAST(@PagosOmitidos AS VARCHAR(10));
        
        EXEC report.Sp_LogReporte
            @SP = 'Pago.sp_importarPagosDesdeCSV',
            @Tipo = 'INFO',
            @Mensaje = @MensajeLog,
            @RutaArchivo = @rutaArchivo;

        DROP TABLE #PagosTemp;

        PRINT 'Proceso completado.';

    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0 
            ROLLBACK TRANSACTION;
            
        DECLARE @MensajeError NVARCHAR(4000) = 'Error durante la importación: ' + ERROR_MESSAGE();
        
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

alter table consorcio.persona add column telefono int not null