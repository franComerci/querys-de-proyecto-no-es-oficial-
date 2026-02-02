

IF OBJECT_ID('Pago.Pago','U') IS NULL
BEGIN
    CREATE TABLE Pago.Pago(
        IdPago INT IDENTITY(1,1) PRIMARY KEY,
        Fecha DATE NOT NULL,
        Importe DECIMAL(12,2) NOT NULL CHECK(Importe>=0),
        
        -- Columna de texto plano (para el "SP Viejo")
        CuentaOrigen CHAR(22) NOT NULL, 
        
        IdUF INT NOT NULL,
        NroExpensa INT NOT NULL,
        
        -- Columna para evitar duplicados (para AMBOS SPs)
        IdPagoExterno INT NULL,

        FOREIGN KEY (NroExpensa) REFERENCES expensas.Expensa(nroExpensa),
        FOREIGN KEY (IdUF) REFERENCES consorcio.UnidadFuncional(IdUF),
        
        -- Índice único para la nueva columna
        CONSTRAINT UQ_Pago_IdPagoExterno UNIQUE (IdPagoExterno)
    );
    PRINT 'Tabla Pago.Pago creada.';
END
ELSE
BEGIN
    PRINT 'La tabla Pago.Pago ya existe.';
END
GO


CREATE OR ALTER PROCEDURE Pago.sp_importarPagosDesdeCSV 
    @rutaArchivo NVARCHAR(255)
AS
BEGIN
    SET NOCOUNT ON;
    -- ... (Declaraciones de variables de log sin cambios) ...
    DECLARE @PagosCargadosCSV INT = 0, @PagosProcesadosExitosos INT = 0;
    DECLARE @PagosOmitidos INT = 0, @ErroresProcesamiento INT = 0;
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

        -- ... (BULK INSERT sin cambios) ...
        DECLARE @sql NVARCHAR(MAX);
        SET @sql = N'BULK INSERT #PagosTemp FROM ''' + @rutaArchivo + ''' WITH (FIRSTROW = 2, FIELDTERMINATOR = '','', ROWTERMINATOR = ''\n'', CODEPAGE = ''65001'', TABLOCK);';
        EXEC sp_executesql @sql;
        SET @PagosCargadosCSV = @@ROWCOUNT;
        PRINT 'Pagos cargados desde el CSV: ' + CAST(@PagosCargadosCSV AS VARCHAR(10));
        SET @MensajeLog = 'Pagos cargados desde CSV: ' + CAST(@PagosCargadosCSV AS VARCHAR(10)) + ' registros';
        EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_SIN_ENCRIPTAR', @Tipo = 'INFO', @Mensaje = @MensajeLog, @RutaArchivo = @rutaArchivo;


        -- ... (Limpieza y asignación de IdUF/NroExpensa sin cambios) ...
        ALTER TABLE #PagosTemp ADD ID INT IDENTITY(1,1), IdUF INT NULL, Importe DECIMAL(12,2) NULL, FechaProcesada DATE NULL, ValorLimpio NVARCHAR(100) NULL, NroExpensa INT NULL, Procesado BIT DEFAULT 0;
        UPDATE #PagosTemp SET ValorLimpio = REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(Valor, '$', ''), ' ', ''), '''', ''), '.', ''), ',', '.') WHERE Valor IS NOT NULL AND Valor != '';
        UPDATE #PagosTemp SET Importe = TRY_CAST(ValorLimpio AS DECIMAL(12,2)) WHERE ValorLimpio IS NOT NULL AND ValorLimpio != '';
        UPDATE #PagosTemp SET FechaProcesada = TRY_CONVERT(DATE, Fecha, 103) WHERE Fecha IS NOT NULL;
        
        -- ESTE UPDATE FUNCIONA PORQUE 'p.CVU' AÚN ES TEXTO
        UPDATE #PagosTemp SET IdUF = p.idUF FROM #PagosTemp pt INNER JOIN consorcio.Persona p ON pt.CVU_CBU = p.CVU WHERE pt.IdUF IS NULL;
        
        UPDATE #PagosTemp SET NroExpensa = (SELECT TOP 1 pr.NroExpensa FROM expensas.Prorrateo pr INNER JOIN expensas.Expensa e ON pr.NroExpensa = e.nroExpensa WHERE pr.IdUF = pt.IdUF AND pr.Deuda > 0 AND e.fechaGeneracion <= pt.FechaProcesada ORDER BY e.fechaGeneracion ASC) FROM #PagosTemp pt WHERE pt.NroExpensa IS NULL AND pt.IdUF IS NOT NULL;
        UPDATE #PagosTemp SET NroExpensa = (SELECT TOP 1 pr.NroExpensa FROM expensas.Prorrateo pr INNER JOIN expensas.Expensa e ON pr.NroExpensa = e.nroExpensa WHERE pr.IdUF = pt.IdUF AND pt.FechaProcesada BETWEEN e.fechaGeneracion AND COALESCE(e.fechaVto2, DATEADD(DAY, 30, e.fechaGeneracion)) ORDER BY e.fechaGeneracion DESC) FROM #PagosTemp pt WHERE pt.NroExpensa IS NULL AND pt.IdUF IS NOT NULL;
        UPDATE #PagosTemp SET Procesado = 0 WHERE NroExpensa IS NOT NULL AND IdUF IS NOT NULL AND NOT EXISTS ( SELECT 1 FROM expensas.Prorrateo WHERE NroExpensa = #PagosTemp.NroExpensa AND IdUF = #PagosTemp.IdUF );

        -- Variables para recorrer la tabla temporal
        DECLARE @id INT = 1, @maxId INT;
        DECLARE @IdPago INT, @Fecha DATE, @Importe DECIMAL(12,2), @CuentaOrigen CHAR(22), @IdUF INT, @NroExpensa INT, @IdPagoInsertado INT;
        SELECT @maxId = MAX(ID) FROM #PagosTemp;
        PRINT 'Procesando ' + CAST(@maxId AS VARCHAR(10)) + ' registros';

        WHILE @id <= @maxId
        BEGIN
            SELECT
                @IdPago = IdPago,
                @Fecha = FechaProcesada,
                @Importe = Importe,
                @CuentaOrigen = CVU_CBU,
                @IdUF = IdUF,
                @NroExpensa = NroExpensa
            FROM #PagosTemp WHERE ID = @id;

            -- Verificar prorrateo Y TAMBIÉN QUE NO SEA DUPLICADO
            IF @IdPago IS NOT NULL AND @Fecha IS NOT NULL AND @Importe IS NOT NULL 
                AND @Importe > 0 AND @IdUF IS NOT NULL AND @NroExpensa IS NOT NULL
                AND EXISTS (SELECT 1 FROM expensas.Prorrateo 
                            WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF)
                
                -- ==== COMIENZA LA MODIFICACIÓN ====
                AND NOT EXISTS (SELECT 1 FROM Pago.Pago p
                                WHERE p.IdPagoExterno = @IdPago)
                -- ==== FIN DE LA MODIFICACIÓN ====

            BEGIN
                BEGIN TRY
                    BEGIN TRANSACTION;
                    -- ... (Obtener valores de Prorrateo sin cambios) ...
                    DECLARE @DeudaActual DECIMAL(12,2), @PagosActuales DECIMAL(12,2), @TotalExpensa DECIMAL(12,2), @SaldoAnterior DECIMAL(12,2), @InteresMora DECIMAL(12,2), @ExpensaOrdinaria DECIMAL(12,2), @ExpensaExtraordinaria DECIMAL(12,2);
                    SELECT @PagosActuales = ISNULL(PagosRecibidos, 0), @TotalExpensa = ISNULL(Total, 0), @DeudaActual = ISNULL(Deuda, 0), @SaldoAnterior = ISNULL(SaldoAnterior, 0), @InteresMora = ISNULL(InteresMora, 0), @ExpensaOrdinaria = ISNULL(ExpensaOrdinaria, 0), @ExpensaExtraordinaria = ISNULL(ExpensaExtraordinaria, 0) FROM expensas.Prorrateo WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF;

                    -- ==== COMIENZA LA MODIFICACIÓN ====
                    -- Insertar el pago (SIN encriptar) Y AÑADIR IdPagoExterno
                    INSERT INTO Pago.Pago (Fecha, Importe, CuentaOrigen, IdUF, NroExpensa, IdPagoExterno)
                    VALUES (@Fecha, @Importe, @CuentaOrigen, @IdUF, @NroExpensa, @IdPago);
                    -- ==== FIN DE LA MODIFICACIÓN ====

                    SET @IdPagoInsertado = SCOPE_IDENTITY();
                    SET @PagosProcesadosExitosos = @PagosProcesadosExitosos + 1;

                    -- ... (Cálculo y actualización de Prorrateo sin cambios) ...
                    DECLARE @NuevosPagosRecibidos DECIMAL(12,2) = @PagosActuales + @Importe;
                    DECLARE @TotalReal DECIMAL(12,2) = @ExpensaOrdinaria + @ExpensaExtraordinaria + @SaldoAnterior + @InteresMora;
                    IF @NuevosPagosRecibidos > @TotalReal BEGIN SET @NuevosPagosRecibidos = @TotalReal; END
                    DECLARE @NuevaDeuda DECIMAL(12,2) = @TotalReal - @NuevosPagosRecibidos;
                    IF @NuevaDeuda < 0 BEGIN SET @NuevaDeuda = 0; END
                    UPDATE expensas.Prorrateo SET PagosRecibidos = @NuevosPagosRecibidos, Deuda = @NuevaDeuda WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF;
                    UPDATE #PagosTemp SET Procesado = 1 WHERE ID = @id;

                    PRINT 'Pago (SIN ENCRIPTAR) procesado - ID: ' + CAST(@IdPagoInsertado AS VARCHAR(10)) + ' (Externo: ' + CAST(@IdPago AS VARCHAR(10)) + ')';
                    COMMIT TRANSACTION;
                END TRY
                BEGIN CATCH
                    -- ... (CATCH sin cambios) ...
                    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
                    SET @ErroresProcesamiento = @ErroresProcesamiento + 1;
                    PRINT 'Error al procesar el id de pago ' + CAST(@IdPago AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
                    DECLARE @MensajeErrorDetalle NVARCHAR(1000) = 'Error procesando pago ID ' + CAST(@IdPago AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
                    EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_SIN_ENCRIPTAR', @Tipo = 'ERROR', @Mensaje = @MensajeErrorDetalle, @RutaArchivo = @rutaArchivo;
                END CATCH;
            END
            ELSE
            BEGIN
                SET @PagosOmitidos = @PagosOmitidos + 1;            
            END
            SET @id += 1;
        END;

        -- ... (Actualización de saldos posteriores sin cambios) ...
        PRINT 'Actualizando saldos anteriores después de procesar pagos...';
        DECLARE @ExpensasAfectadas TABLE (NroExpensa INT);
        INSERT INTO @ExpensasAfectadas (NroExpensa) SELECT DISTINCT NroExpensa FROM #PagosTemp WHERE Procesado = 1 AND NroExpensa IS NOT NULL;
        DECLARE @ExpensaActual INT;
        DECLARE cursorExpensas CURSOR FOR SELECT NroExpensa FROM @ExpensasAfectadas;
        OPEN cursorExpensas;
        FETCH NEXT FROM cursorExpensas INTO @ExpensaActual;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            PRINT 'Actualizando saldos e intereses para expensa: ' + CAST(@ExpensaActual AS VARCHAR(10));
            EXEC expensas.Sp_ActualizarSaldosAnteriores @NroExpensa = @ExpensaActual, @CalcularIntereses = 1;
            FETCH NEXT FROM cursorExpensas INTO @ExpensaActual;
        END
        CLOSE cursorExpensas;
        DEALLOCATE cursorExpensas;

        DROP TABLE #PagosTemp;
        
        -- ... (Logs finales sin cambios, solo actualicé el nombre del SP) ...
        SET @MensajeLog = 'Importación (SIN ENCRIPTAR) completada. ' + 'Total CSV: ' + CAST(@PagosCargadosCSV AS VARCHAR(10)) + ', ' + 'Procesados exitosos: ' + CAST(@PagosProcesadosExitosos AS VARCHAR(10)) + ', ' + 'Pagos omitidos: ' + CAST(@PagosOmitidos AS VARCHAR(10)) + ', ' + 'Errores procesamiento: ' + CAST(@ErroresProcesamiento AS VARCHAR(10));
        EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_SIN_ENCRIPTAR', @Tipo = 'INFO', @Mensaje = @MensajeLog, @RutaArchivo = @rutaArchivo;
        IF @ErroresProcesamiento > 0 BEGIN SET @MensajeLog = 'Se produjeron ' + CAST(@ErroresProcesamiento AS VARCHAR(10)) + ' errores'; EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_SIN_ENCRIPTAR', @Tipo = 'ERROR', @Mensaje = @MensajeLog, @RutaArchivo = @rutaArchivo; END
        IF @PagosOmitidos > 0 BEGIN SET @MensajeLog = 'Se omitieron ' + CAST(@PagosOmitidos AS VARCHAR(10)) + ' pagos por datos incompletos o duplicados'; EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_SIN_ENCRIPTAR', @Tipo = 'WARN', @Mensaje = @MensajeLog, @RutaArchivo = @rutaArchivo; END

        PRINT 'Proceso (SIN ENCRIPTAR) completado.';

    END TRY
    BEGIN CATCH
        -- ... (CATCH final sin cambios) ...
        DECLARE @MensajeError NVARCHAR(4000) = 'Error durante la importación: ' + ERROR_MESSAGE();
        EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_SIN_ENCRIPTAR', @Tipo = 'ERROR', @Mensaje = @MensajeError, @RutaArchivo = @rutaArchivo;
        PRINT @MensajeError;
        IF OBJECT_ID('tempdb..#PagosTemp') IS NOT NULL DROP TABLE #PagosTemp;
    END CATCH;
END;
GO

-------------------------------------------------------------------------------


CREATE OR ALTER PROCEDURE Pago.sp_importarPagosDesdeCSV_CON_ENCRIPTACION
    @rutaArchivo NVARCHAR(255)
AS
BEGIN
    SET NOCOUNT ON;
    -- ... (Declaraciones de variables de log sin cambios) ...
    DECLARE @PagosCargadosCSV INT = 0, @PagosProcesadosExitosos INT = 0;
    DECLARE @PagosOmitidos INT = 0, @ErroresProcesamiento INT = 0;
    DECLARE @MensajeLog NVARCHAR(1000);

    BEGIN TRY
        IF OBJECT_ID('tempdb..#PagosTemp') IS NOT NULL
            DROP TABLE #PagosTemp;

        -- 1. La tabla temporal SÍ lee el IdPago del CSV
        CREATE TABLE #PagosTemp (
            IdPago INT,
            Fecha NVARCHAR(50),
            CVU_CBU NVARCHAR(50) NULL, 
            Valor NVARCHAR(100)
        );

        -- ... (BULK INSERT sin cambios) ...
        DECLARE @sql NVARCHAR(MAX);
        SET @sql = N'BULK INSERT #PagosTemp FROM ''' + @rutaArchivo + ''' WITH (FIRSTROW = 2, FIELDTERMINATOR = '','', ROWTERMINATOR = ''\n'', CODEPAGE = ''65001'', TABLOCK);';
        EXEC sp_executesql @sql;
        SET @PagosCargadosCSV = @@ROWCOUNT;
        PRINT 'Pagos cargados desde el CSV: ' + CAST(@PagosCargadosCSV AS VARCHAR(10));
        SET @MensajeLog = 'Pagos cargados desde CSV: ' + CAST(@PagosCargadosCSV AS VARCHAR(10)) + ' registros';
        EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_CON_ENCRIPTACION', @Tipo = 'INFO', @Mensaje = @MensajeLog, @RutaArchivo = @rutaArchivo;


        -- Columnas de procesamiento
        ALTER TABLE #PagosTemp 
        ADD ID INT IDENTITY(1,1),
            IdUF INT NULL,
            Importe DECIMAL(12,2) NULL,
            FechaProcesada DATE NULL,
            ValorLimpio NVARCHAR(100) NULL,
            NroExpensa INT NULL,
            Procesado BIT DEFAULT 0,
            CVU_Limpio CHAR(22) NULL;

        -- Limpieza (incluye el CVU limpio)
        UPDATE #PagosTemp 
        SET 
            ValorLimpio = REPLACE(REPLACE(REPLACE(REPLACE(REPLACE(Valor, '$', ''), ' ', ''), '''', ''), '.', ''), ',', '.'),
            CVU_Limpio = LTRIM(RTRIM(CVU_CBU))
        WHERE Valor IS NOT NULL OR CVU_CBU IS NOT NULL;

        UPDATE #PagosTemp SET Importe = TRY_CAST(ValorLimpio AS DECIMAL(12,2)) WHERE ValorLimpio IS NOT NULL AND ValorLimpio != '';
        UPDATE #PagosTemp SET FechaProcesada = TRY_CONVERT(DATE, Fecha, 103) WHERE Fecha IS NOT NULL;

        -- 2. Asignar IdUF usando HASH (Funciona con BD encriptada)
        UPDATE #PagosTemp
        SET IdUF = p.idUF
        FROM #PagosTemp pt
        INNER JOIN consorcio.Persona p 
            ON p.CVU_Hash = HASHBYTES('SHA2_256', pt.CVU_Limpio) -- Usa HASH
        WHERE pt.IdUF IS NULL
          AND pt.CVU_Limpio IS NOT NULL;
        
        -- ... (Lógica de asignación de NroExpensa no cambia) ...
        UPDATE #PagosTemp SET NroExpensa = (SELECT TOP 1 pr.NroExpensa FROM expensas.Prorrateo pr INNER JOIN expensas.Expensa e ON pr.NroExpensa = e.nroExpensa WHERE pr.IdUF = pt.IdUF AND pr.Deuda > 0 AND e.fechaGeneracion <= pt.FechaProcesada ORDER BY e.fechaGeneracion ASC) FROM #PagosTemp pt WHERE pt.NroExpensa IS NULL AND pt.IdUF IS NOT NULL;
        UPDATE #PagosTemp SET NroExpensa = (SELECT TOP 1 pr.NroExpensa FROM expensas.Prorrateo pr INNER JOIN expensas.Expensa e ON pr.NroExpensa = e.nroExpensa WHERE pr.IdUF = pt.IdUF AND pt.FechaProcesada BETWEEN e.fechaGeneracion AND COALESCE(e.fechaVto2, DATEADD(DAY, 30, e.fechaGeneracion)) ORDER BY e.fechaGeneracion DESC) FROM #PagosTemp pt WHERE pt.NroExpensa IS NULL AND pt.IdUF IS NOT NULL;
        UPDATE #PagosTemp SET Procesado = 0 WHERE NroExpensa IS NOT NULL AND IdUF IS NOT NULL AND NOT EXISTS (SELECT 1 FROM expensas.Prorrateo WHERE NroExpensa = #PagosTemp.NroExpensa AND IdUF = #PagosTemp.IdUF);

        -- Variables para el bucle
        DECLARE @id INT = 1, @maxId INT;
        DECLARE @IdPago INT, @Fecha DATE, @Importe DECIMAL(12,2), @CuentaOrigen CHAR(22), @IdUF INT, @NroExpensa INT, @IdPagoInsertado INT;
        SELECT @maxId = MAX(ID) FROM #PagosTemp;

        WHILE @id <= @maxId
        BEGIN
            SELECT
                @IdPago = IdPago,
                @Fecha = FechaProcesada,
                @Importe = Importe,
                @CuentaOrigen = CVU_Limpio,
                @IdUF = IdUF,
                @NroExpensa = NroExpensa
            FROM #PagosTemp WHERE ID = @id;

            -- Validación principal
            IF @IdPago IS NOT NULL AND @Fecha IS NOT NULL AND @Importe IS NOT NULL 
                AND @Importe > 0 AND @IdUF IS NOT NULL AND @NroExpensa IS NOT NULL
                AND @CuentaOrigen IS NOT NULL
                AND EXISTS (SELECT 1 FROM expensas.Prorrateo 
                            WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF)
                
                -- 3. LA VALIDACIÓN DE DUPLICADOS (CLAVE):
                AND NOT EXISTS (SELECT 1 FROM Pago.Pago p
                                WHERE p.IdPagoExterno = @IdPago)
            BEGIN
                BEGIN TRY
                    BEGIN TRANSACTION;
                    -- ... (Lógica de Prorrateo sin cambios) ...
                    DECLARE @DeudaActual DECIMAL(12,2), @PagosActuales DECIMAL(12,2), @TotalExpensa DECIMAL(12,2), @SaldoAnterior DECIMAL(12,2), @InteresMora DECIMAL(12,2), @ExpensaOrdinaria DECIMAL(12,2), @ExpensaExtraordinaria DECIMAL(12,2);
                    SELECT @PagosActuales = ISNULL(PagosRecibidos, 0), @TotalExpensa = ISNULL(Total, 0), @DeudaActual = ISNULL(Deuda, 0), @SaldoAnterior = ISNULL(SaldoAnterior, 0), @InteresMora = ISNULL(InteresMora, 0), @ExpensaOrdinaria = ISNULL(ExpensaOrdinaria, 0), @ExpensaExtraordinaria = ISNULL(ExpensaExtraordinaria, 0) FROM expensas.Prorrateo WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF;

                    -- 4. INSERT CORREGIDO (CON ENCRIPTACIÓN, HASH Y ID EXTERNO)
                    INSERT INTO Pago.Pago (
                        Fecha, Importe, IdUF, NroExpensa,
                        CuentaOrigen,        -- Columna Encriptada
                        CuentaOrigen_Hash,   -- Columna Hash
                        IdPagoExterno        -- Columna para Id del CSV
                    )
                    VALUES (
                        @Fecha, @Importe, @IdUF, @NroExpensa,
                        seguridad.EncryptData(@CuentaOrigen), -- Encriptamos
                        HASHBYTES('SHA2_256', @CuentaOrigen), -- Hasheamos
                        @IdPago                               -- Guardamos el Id del CSV
                    );

                    SET @IdPagoInsertado = SCOPE_IDENTITY();
                    SET @PagosProcesadosExitosos = @PagosProcesadosExitosos + 1;

                    -- ... (Lógica de actualización de Prorrateo sin cambios) ...
                    DECLARE @NuevosPagosRecibidos DECIMAL(12,2) = @PagosActuales + @Importe;
                    DECLARE @TotalReal DECIMAL(12,2) = @ExpensaOrdinaria + @ExpensaExtraordinaria + @SaldoAnterior + @InteresMora;
                    IF @NuevosPagosRecibidos > @TotalReal BEGIN SET @NuevosPagosRecibidos = @TotalReal; END
                    DECLARE @NuevaDeuda DECIMAL(12,2) = @TotalReal - @NuevosPagosRecibidos;
                    IF @NuevaDeuda < 0 BEGIN SET @NuevaDeuda = 0; END
                    UPDATE expensas.Prorrateo SET PagosRecibidos = @NuevosPagosRecibidos, Deuda = @NuevaDeuda WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF;
                    UPDATE #PagosTemp SET Procesado = 1 WHERE ID = @id;

                    PRINT 'Pago (CON ENCRIPTACIÓN) procesado - ID: ' + CAST(@IdPagoInsertado AS VARCHAR(10)) + ' (Externo: ' + CAST(@IdPago AS VARCHAR(10)) + ')';
                    COMMIT TRANSACTION;
                END TRY
                BEGIN CATCH
                    -- ... (CATCH sin cambios) ...
                    IF @@TRANCOUNT > 0 ROLLBACK TRANSACTION;
                    SET @ErroresProcesamiento = @ErroresProcesamiento + 1;
                    PRINT 'Error al procesar el id de pago ' + ISNULL(CAST(@IdPago AS VARCHAR(10)), 'N/A') + ': ' + ERROR_MESSAGE();
                    DECLARE @MensajeErrorDetalle NVARCHAR(1000) = 'Error procesando pago ID ' + ISNULL(CAST(@IdPago AS VARCHAR(10)), 'N/A') + ': ' + ERROR_MESSAGE();
                    EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_CON_ENCRIPTACION', @Tipo = 'ERROR', @Mensaje = @MensajeErrorDetalle, @RutaArchivo = @rutaArchivo;
                END CATCH;
            END
            ELSE
            BEGIN
                SET @PagosOmitidos = @PagosOmitidos + 1;
            END
            SET @id += 1;
        END;

        -- ... (Actualización de saldos posteriores sin cambios) ...
        PRINT 'Actualizando saldos anteriores después de procesar pagos...';
        DECLARE @ExpensasAfectadas TABLE (NroExpensa INT);
        INSERT INTO @ExpensasAfectadas (NroExpensa) SELECT DISTINCT NroExpensa FROM #PagosTemp WHERE Procesado = 1 AND NroExpensa IS NOT NULL;
        DECLARE @ExpensaActual INT;
        DECLARE cursorExpensas CURSOR FOR SELECT NroExpensa FROM @ExpensasAfectadas;
        OPEN cursorExpensas;
        FETCH NEXT FROM cursorExpensas INTO @ExpensaActual;
        WHILE @@FETCH_STATUS = 0
        BEGIN
            PRINT 'Actualizando saldos e intereses para expensa: ' + CAST(@ExpensaActual AS VARCHAR(10));
            EXEC expensas.Sp_ActualizarSaldosAnteriores @NroExpensa = @ExpensaActual, @CalcularIntereses = 1;
            FETCH NEXT FROM cursorExpensas INTO @ExpensaActual;
        END
        CLOSE cursorExpensas;
        DEALLOCATE cursorExpensas;

        DROP TABLE #PagosTemp;
        
        -- ... (Logs finales sin cambios, solo actualicé el nombre del SP) ...
        SET @MensajeLog = 'Importación (CON ENCRIPTACIÓN) completada. ' + 'Total CSV: ' + CAST(@PagosCargadosCSV AS VARCHAR(10)) + ', ' + 'Procesados exitosos: ' + CAST(@PagosProcesadosExitosos AS VARCHAR(10)) + ', ' + 'Pagos omitidos: ' + CAST(@PagosOmitidos AS VARCHAR(10)) + ', ' + 'Errores procesamiento: ' + CAST(@ErroresProcesamiento AS VARCHAR(10));
        EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_CON_ENCRIPTACION', @Tipo = 'INFO', @Mensaje = @MensajeLog, @RutaArchivo = @rutaArchivo;
        IF @ErroresProcesamiento > 0 BEGIN SET @MensajeLog = 'Se produjeron ' + CAST(@ErroresProcesamiento AS VARCHAR(10)) + ' errores'; EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_CON_ENCRIPTACION', @Tipo = 'ERROR', @Mensaje = @MensajeLog, @RutaArchivo = @rutaArchivo; END
        IF @PagosOmitidos > 0 BEGIN SET @MensajeLog = 'Se omitieron ' + CAST(@PagosOmitidos AS VARCHAR(10)) + ' pagos por datos incompletos o duplicados'; EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_CON_ENCRIPTACION', @Tipo = 'WARN', @Mensaje = @MensajeLog, @RutaArchivo = @rutaArchivo; END

        PRINT 'Proceso (CON ENCRIPTACIÓN) completado.';

    END TRY
    BEGIN CATCH
        -- ... (CATCH final sin cambios) ...
        DECLARE @MensajeError NVARCHAR(4000) = 'Error durante la importación: ' + ERROR_MESSAGE();
        EXEC report.Sp_LogReporte @SP = 'Pago.sp_importarPagosDesdeCSV_CON_ENCRIPTACION', @Tipo = 'ERROR', @Mensaje = @MensajeError, @RutaArchivo = @rutaArchivo;
        PRINT @MensajeError;
        IF OBJECT_ID('tempdb..#PagosTemp') IS NOT NULL DROP TABLE #PagosTemp;
    END CATCH;
END;
GO
