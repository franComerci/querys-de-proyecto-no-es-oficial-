CREATE OR ALTER PROCEDURE Pago.sp_importarPagosDesdeCSV
    @rutaArchivo NVARCHAR(255)
AS
BEGIN
    SET NOCOUNT ON;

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

        PRINT 'Pagos cargados desde el CSV: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        ALTER TABLE #PagosTemp 
        ADD ID INT IDENTITY(1,1),
            IdUF INT NULL,
            Importe DECIMAL(12,2) NULL,
            FechaProcesada DATE NULL,
            ValorLimpio NVARCHAR(100) NULL,
            NroExpensa INT NULL;

        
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

        
        UPDATE #PagosTemp
        SET IdUF = p.idUF
        FROM #PagosTemp pt
        INNER JOIN consorcio.Persona p ON pt.CVU_CBU = p.CVU
        WHERE pt.IdUF IS NULL;

        PRINT 'Unidades funcionales asignadas: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        
        UPDATE #PagosTemp
        SET NroExpensa = pr.NroExpensa
        FROM #PagosTemp pt
        INNER JOIN expensas.Prorrateo pr ON pt.IdUF = pr.IdUF
        INNER JOIN expensas.Expensa e ON pr.NroExpensa = e.nroExpensa
        WHERE pt.FechaProcesada BETWEEN e.fechaGeneracion AND 
              COALESCE(e.fechaVto2, DATEADD(DAY, 30, e.fechaGeneracion))
        AND pt.NroExpensa IS NULL;

        PRINT 'Números de expensa asignados por fecha: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        
        UPDATE #PagosTemp
        SET NroExpensa = (
            SELECT TOP 1 pr.NroExpensa
            FROM expensas.Prorrateo pr
            INNER JOIN expensas.Expensa e ON pr.NroExpensa = e.nroExpensa
            WHERE pr.IdUF = pt.IdUF
            ORDER BY e.fechaGeneracion DESC
        )
        FROM #PagosTemp pt
        WHERE pt.NroExpensa IS NULL AND pt.IdUF IS NOT NULL;

        PRINT 'Números de expensa asignados: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- Variables para recorrer la tabla temporal
        DECLARE @id INT = 1, @maxId INT;
        DECLARE 
            @IdPago INT,
            @Fecha DATE,
            @Importe DECIMAL(12,2),
            @CuentaOrigen CHAR(22),
            @IdUF INT,
            @NroExpensa INT,
            @IdPagoInsertado INT;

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

        
            IF @IdPago IS NOT NULL AND @Fecha IS NOT NULL AND @Importe IS NOT NULL 
               AND @Importe > 0 AND @IdUF IS NOT NULL AND @NroExpensa IS NOT NULL
            BEGIN
                BEGIN TRY
                    BEGIN TRANSACTION;

                    -- **CORRECCIÓN: OBTENER VALORES ACTUALES DEL PRORRATEO**
                    DECLARE @DeudaActual DECIMAL(12,2);
                    DECLARE @PagosActuales DECIMAL(12,2);
                    DECLARE @TotalExpensa DECIMAL(12,2);

                    -- Obtener los valores actuales del prorrateo
                    SELECT 
                        @PagosActuales = ISNULL(PagosRecibidos, 0),
                        @TotalExpensa = ISNULL(Total, 0),
                        @DeudaActual = ISNULL(Deuda, 0)
                    FROM expensas.Prorrateo 
                    WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF;

                    -- Si no existe el prorrateo, crear uno básico
                    IF @PagosActuales IS NULL
                    BEGIN
                        SET @PagosActuales = 0;
                        SET @TotalExpensa = @Importe; -- Asumir que el total es igual al pago
                        SET @DeudaActual = @Importe;
                        
                        -- Insertar registro en prorrateo si no existe
                        IF NOT EXISTS (SELECT 1 FROM expensas.Prorrateo WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF)
                        BEGIN
                            INSERT INTO expensas.Prorrateo (NroExpensa, IdUF, Total, PagosRecibidos, Deuda)
                            VALUES (@NroExpensa, @IdUF, @TotalExpensa, 0, @TotalExpensa);
                        END
                    END
                                      
                    -- Insertar el pago
                    INSERT INTO Pago.Pago (Fecha, Importe, CuentaOrigen, IdUF, NroExpensa)
                    VALUES (@Fecha, @Importe, @CuentaOrigen, @IdUF, @NroExpensa);

                    SET @IdPagoInsertado = SCOPE_IDENTITY();

                    -- **CORRECCIÓN: CALCULAR NUEVOS VALORES**
                    DECLARE @NuevosPagosRecibidos DECIMAL(12,2) = @PagosActuales + @Importe;
                    DECLARE @NuevaDeuda DECIMAL(12,2) = @TotalExpensa - @NuevosPagosRecibidos;

                    -- Actualizar el prorrateo con los valores calculados
                    UPDATE expensas.Prorrateo 
                    SET 
                        PagosRecibidos = @NuevosPagosRecibidos,
                        Deuda = @NuevaDeuda
                    WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF;

                    PRINT 'Pago procesado - ID: ' + CAST(@IdPagoInsertado AS VARCHAR(10)) + 
                          ' - Importe: $' + CAST(@Importe AS VARCHAR(20)) +
                          ' - Pagos anteriores: $' + CAST(@PagosActuales AS VARCHAR(20)) +
                          ' - Pagos nuevos: $' + CAST(@NuevosPagosRecibidos AS VARCHAR(20)) +
                          ' - Deuda nueva: $' + CAST(@NuevaDeuda AS VARCHAR(20)) +
                          ' - IdUF: ' + CAST(@IdUF AS VARCHAR(10)) +
                          ' - Expensa: ' + CAST(@NroExpensa AS VARCHAR(10));

                    COMMIT TRANSACTION;
                END TRY
                BEGIN CATCH
                    IF @@TRANCOUNT > 0 
                        ROLLBACK TRANSACTION;
                    
                    PRINT 'Error al procesar el id de pago ' + CAST(@IdPago AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
                END CATCH;
            END
            ELSE
            BEGIN
                PRINT 'Registro omitido - ' +
                      'IdPago: ' + ISNULL(CAST(@IdPago AS VARCHAR(10)), 'NULL') +
                      ', Fecha: ' + ISNULL(CONVERT(VARCHAR(10), @Fecha, 103), 'NULL') +
                      ', Importe: ' + ISNULL(CAST(@Importe AS VARCHAR(20)), 'NULL') +
                      ', IdUF: ' + ISNULL(CAST(@IdUF AS VARCHAR(10)), 'NULL') +
                      ', Expensa: ' + ISNULL(CAST(@NroExpensa AS VARCHAR(10)), 'NULL');
            END

            SET @id += 1;
        END;

        DROP TABLE #PagosTemp;
        PRINT 'Proceso completado.';

    END TRY
    BEGIN CATCH
        PRINT 'Error durante la importación: ' + ERROR_MESSAGE();
        
        IF OBJECT_ID('tempdb..#PagosTemp') IS NOT NULL 
            DROP TABLE #PagosTemp;
    END CATCH;
END;
GO