CREATE OR ALTER PROCEDURE Pago.sp_agrPago
    @Fecha DATE,
    @Importe DECIMAL(12,2),
    @CuentaOrigen CHAR(22),
    @IdUF INT,
    @idExpensa INT  
AS
BEGIN
    BEGIN TRY
        SET NOCOUNT ON;
        DECLARE @IdPago INT;

        -- Validar que no exista un pago igual
        SELECT @IdPago = IdPago
        FROM Pago.Pago
        WHERE Fecha = @Fecha 
          AND Importe = @Importe
          AND IdUF = @IdUF
          AND idExpensa = @idExpensa;

        IF @IdPago IS NOT NULL
        BEGIN
            PRINT('Ya existe un pago con los mismos datos.');
            RETURN @IdPago;
        END

        -- Validar fecha
        IF @Fecha IS NULL
        BEGIN
            PRINT('La fecha del pago no puede estar vacia.');
            RAISERROR('.',16,1);
        END

        -- Validar importe
        IF @Importe IS NULL OR @Importe < 0
        BEGIN
            PRINT('El importe debe ser un valor mayor o igual a 0.');
            RAISERROR('.',16,1);
        END

        -- Validar cuentas
        IF @CuentaOrigen IS NULL OR LTRIM(RTRIM(@CuentaOrigen)) = '' OR LEN(@CuentaOrigen) != 22
        BEGIN
            PRINT('La cuenta de origen no es valida (debe tener 22 caracteres).');
            RAISERROR('.',16,1);
        END
        SET @CuentaOrigen = TRIM(@CuentaOrigen);

        -- Validar existencia de la unidad funcional
        IF NOT EXISTS (SELECT 1 FROM consorcio.UnidadFuncional WHERE IdUF = @IdUF)
        BEGIN
            PRINT('La unidad funcional indicada no existe.');
            RAISERROR('.',16,1);
        END

        -- Validar existencia de la expensa
        IF NOT EXISTS (SELECT 1 FROM expensas.Expensa2 WHERE nroExpensa = @idExpensa)
        BEGIN
            PRINT('La expensa indicada no existe.');
            RAISERROR('.',16,1);
        END

        -- Validar coherencia entre UF y expensa
        IF NOT EXISTS (
            SELECT 1 
            FROM expensas.Expensa2 e
            INNER JOIN consorcio.UnidadFuncional uf ON e.idConsorcio = uf.idConsorcio
            WHERE e.nroExpensa = @idExpensa 
              AND uf.IdUF = @IdUF
        )
        BEGIN
            PRINT('La unidad funcional no pertenece al consorcio de la expensa indicada.');
            RAISERROR('.',16,1);
        END

    END TRY
    BEGIN CATCH
        IF ERROR_SEVERITY() > 10
        BEGIN
            RAISERROR('Algo salio mal en el registro del pago.',16,1);
            RETURN;
        END
    END CATCH

    -- Insercion del registro
    INSERT INTO Pago.Pago (Fecha, Importe, CuentaOrigen, IdUF, idExpensa)
    VALUES (@Fecha, @Importe, @CuentaOrigen, @IdUF, @idExpensa);

    SET @IdPago = SCOPE_IDENTITY();

    RETURN @IdPago;
END
GO

CREATE OR ALTER PROCEDURE Pago.sp_importarPagosDesdeCSV
    @rutaArchivo NVARCHAR(255)
AS
BEGIN
    SET NOCOUNT ON;
    PRINT 'Iniciando importación de pagos desde: ' + @rutaArchivo;

    BEGIN TRY
        IF OBJECT_ID('tempdb..#PagosTemp') IS NOT NULL
            DROP TABLE #PagosTemp;

        -- Crear tabla temporal
        CREATE TABLE #PagosTemp (
            IdPago INT,
            Fecha NVARCHAR(50),
            CVU_CBU NVARCHAR(50) NULL,
            Valor NVARCHAR(100)
        );

        -- Cargar los datos del CSV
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
        
        PRINT 'Ejecutando BULK INSERT...';
        EXEC sp_executesql @sql;

        PRINT 'Pagos cargados desde el CSV: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- Agregar columnas para el procesamiento
        ALTER TABLE #PagosTemp 
        ADD ID INT IDENTITY(1,1),
            IdUF INT NULL,
            Importe DECIMAL(12,2) NULL,
            FechaProcesada DATE NULL,
            ValorLimpio NVARCHAR(100) NULL,
            idExpensa INT NULL;

        -- LIMPIAR EL VALOR
        UPDATE #PagosTemp 
        SET ValorLimpio = REPLACE(REPLACE(REPLACE(REPLACE(Valor, '$', ''), ' ', ''), ',', '.'), '''', '')
        WHERE Valor IS NOT NULL AND Valor != '';

        -- CONVERTIR IMPORTE
        UPDATE #PagosTemp 
        SET Importe = TRY_CAST(ValorLimpio AS DECIMAL(12,2))
        WHERE ValorLimpio IS NOT NULL AND ValorLimpio != '';

        PRINT 'Importes convertidos: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- Convertir fecha a DATE
        UPDATE #PagosTemp 
        SET FechaProcesada = TRY_CONVERT(DATE, Fecha, 103) -- formato dd/mm/yyyy
        WHERE Fecha IS NOT NULL;

        PRINT 'Fechas convertidas: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- ASIGNAR IdUF - DIRECTAMENTE DESDE Persona (que tiene idUF)
        UPDATE #PagosTemp
        SET IdUF = p.idUF
        FROM #PagosTemp pt
        INNER JOIN consorcio.Persona p ON pt.CVU_CBU = p.CVU
        WHERE pt.IdUF IS NULL;

        PRINT 'Unidades funcionales asignadas: ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- ASIGNAR idExpensa - CORREGIDO (BUSCAR POR MES Y AÑO EXACTO)
        PRINT '--- ASIGNANDO EXPENSAS ---';
        
        -- Primera asignación: buscar expensas del mismo mes y año exacto
        UPDATE #PagosTemp
        SET idExpensa = e.nroExpensa
        FROM #PagosTemp pt
        INNER JOIN consorcio.UnidadFuncional uf ON pt.IdUF = uf.IdUF
        INNER JOIN expensas.Expensa2 e ON uf.idConsorcio = e.idConsorcio
        WHERE YEAR(pt.FechaProcesada) = YEAR(e.fechaGeneracion)
          AND MONTH(pt.FechaProcesada) = MONTH(e.fechaGeneracion)
          AND pt.idExpensa IS NULL;

        PRINT 'Expensas asignadas (mes exacto): ' + CAST(@@ROWCOUNT AS VARCHAR(10));

        -- Si aún hay registros sin expensa, mostrar qué fechas no coinciden
        IF EXISTS (SELECT 1 FROM #PagosTemp WHERE idExpensa IS NULL AND FechaProcesada IS NOT NULL)
        BEGIN
            PRINT '--- FECHAS SIN EXPENSA ASIGNADA ---';
            SELECT DISTINCT FechaProcesada, COUNT(*) as Cantidad
            FROM #PagosTemp 
            WHERE idExpensa IS NULL AND FechaProcesada IS NOT NULL
            GROUP BY FechaProcesada
            ORDER BY FechaProcesada;
        END

        -- VERIFICAR DATOS ANTES DE PROCESAR
        PRINT '=== VERIFICACION DE DATOS ===';
        
        DECLARE @TotalRegistros INT,
                @ConIdPago INT,
                @ConFecha INT,
                @ConImporte INT,
                @ConIdUF INT,
                @ConExpensa INT;

        SELECT 
            @TotalRegistros = COUNT(*),
            @ConIdPago = SUM(CASE WHEN IdPago IS NOT NULL THEN 1 ELSE 0 END),
            @ConFecha = SUM(CASE WHEN FechaProcesada IS NOT NULL THEN 1 ELSE 0 END),
            @ConImporte = SUM(CASE WHEN Importe IS NOT NULL AND Importe > 0 THEN 1 ELSE 0 END),
            @ConIdUF = SUM(CASE WHEN IdUF IS NOT NULL THEN 1 ELSE 0 END),
            @ConExpensa = SUM(CASE WHEN idExpensa IS NOT NULL THEN 1 ELSE 0 END)
        FROM #PagosTemp;

        PRINT 'Total registros: ' + CAST(@TotalRegistros AS VARCHAR(10));
        PRINT 'Con IdPago: ' + CAST(@ConIdPago AS VARCHAR(10));
        PRINT 'Con Fecha: ' + CAST(@ConFecha AS VARCHAR(10));
        PRINT 'Con Importe válido: ' + CAST(@ConImporte AS VARCHAR(10));
        PRINT 'Con IdUF: ' + CAST(@ConIdUF AS VARCHAR(10));
        PRINT 'Con Expensa: ' + CAST(@ConExpensa AS VARCHAR(10));

        -- MOSTRAR ALGUNOS EJEMPLOS DE DATOS PROCESADOS
        PRINT '=== EJEMPLOS DE DATOS PROCESADOS ===';
        SELECT TOP 5 
            IdPago, 
            FechaProcesada, 
            Importe, 
            IdUF, 
            idExpensa,
            CVU_CBU
        FROM #PagosTemp 
        WHERE idExpensa IS NOT NULL;

        -- Variables para recorrer la tabla temporal
        DECLARE @id INT = 1, @maxId INT;
        DECLARE 
            @IdPago INT,
            @Fecha DATE,
            @Importe DECIMAL(12,2),
            @CuentaOrigen CHAR(22),
            @IdUF INT,
            @idExpensa INT;

        SELECT @maxId = MAX(ID) FROM #PagosTemp;

        PRINT 'Procesando ' + CAST(@maxId AS VARCHAR(10)) + ' registros...';

        WHILE @id <= @maxId
        BEGIN
            SELECT
                @IdPago = IdPago,
                @Fecha = FechaProcesada,
                @Importe = Importe,
                @CuentaOrigen = CVU_CBU,
                @IdUF = IdUF,
                @idExpensa = idExpensa
            FROM #PagosTemp WHERE ID = @id;

            -- Solo procesar registros válidos
            IF @IdPago IS NOT NULL 
               AND @Fecha IS NOT NULL 
               AND @Importe IS NOT NULL 
               AND @Importe > 0 
               AND @IdUF IS NOT NULL 
               AND @idExpensa IS NOT NULL
               AND @CuentaOrigen IS NOT NULL
            BEGIN
                -- Asegurar que la cuenta tenga 22 caracteres
                IF LEN(@CuentaOrigen) > 22
                    SET @CuentaOrigen = LEFT(@CuentaOrigen, 22);
                ELSE IF LEN(@CuentaOrigen) < 22
                    SET @CuentaOrigen = @CuentaOrigen + REPLICATE('0', 22 - LEN(@CuentaOrigen));

                -- Llamar al SP que valida e inserta
                BEGIN TRY
                    DECLARE @Resultado INT;
                    EXEC @Resultado = Pago.sp_agrPago 
                        @Fecha = @Fecha,
                        @Importe = @Importe,
                        @CuentaOrigen = @CuentaOrigen,
                        @IdUF = @IdUF,
                        @idExpensa = @idExpensa;

                    IF @Resultado > 0
                        PRINT 'Pago insertado - ID: ' + CAST(@IdPago AS VARCHAR(10)) + 
                              ' - Fecha: ' + CONVERT(VARCHAR(10), @Fecha, 103) + 
                              ' - Importe: $' + CAST(@Importe AS VARCHAR(20)) +
                              ' - IdUF: ' + CAST(@IdUF AS VARCHAR(10)) +
                              ' - Expensa: ' + CAST(@idExpensa AS VARCHAR(10));
                    ELSE
                        PRINT 'Pago duplicado - ID: ' + CAST(@IdPago AS VARCHAR(10));
                END TRY
                BEGIN CATCH
                    PRINT ' Error al insertar pago ID ' + CAST(@IdPago AS VARCHAR(10)) + ': ' + ERROR_MESSAGE();
                END CATCH;
            END
            ELSE
            BEGIN
                PRINT 'Registro omitido - ID: ' + CAST(@id AS VARCHAR(10)) +
                      ', IdPago: ' + ISNULL(CAST(@IdPago AS VARCHAR(10)), 'NULL') +
                      ', Fecha: ' + ISNULL(CONVERT(VARCHAR(10), @Fecha, 103), 'NULL') +
                      ', Importe: ' + ISNULL(CAST(@Importe AS VARCHAR(20)), 'NULL') +
                      ', IdUF: ' + ISNULL(CAST(@IdUF AS VARCHAR(10)), 'NULL') +
                      ', Expensa: ' + ISNULL(CAST(@idExpensa AS VARCHAR(10)), 'NULL');
            END

            SET @id += 1;
        END;

        -- Estadisticas finales
        DECLARE @registrosProcesados INT, @registrosOmitidos INT;
        
        SELECT @registrosProcesados = COUNT(*) FROM #PagosTemp 
        WHERE IdPago IS NOT NULL 
          AND FechaProcesada IS NOT NULL 
          AND Importe IS NOT NULL 
          AND Importe > 0 
          AND IdUF IS NOT NULL 
          AND idExpensa IS NOT NULL;
          
        SET @registrosOmitidos = @TotalRegistros - @registrosProcesados;

        PRINT '=== RESUMEN DE IMPORTACION ===';
        PRINT 'Total de registros en CSV: ' + CAST(@TotalRegistros AS VARCHAR(10));
        PRINT 'Registros procesados exitosamente: ' + CAST(@registrosProcesados AS VARCHAR(10));
        PRINT 'Registros omitidos: ' + CAST(@registrosOmitidos AS VARCHAR(10));

        DROP TABLE #PagosTemp;

    END TRY
    BEGIN CATCH
        PRINT 'Error durante la importacion: ' + ERROR_MESSAGE();
        PRINT 'Detalle del error: ' + CAST(ERROR_LINE() AS VARCHAR(10));
        
        IF OBJECT_ID('tempdb..#PagosTemp') IS NOT NULL 
            DROP TABLE #PagosTemp;
    END CATCH;
END;
GO

exec pago.sp_importarPagos @rutaArchivo = 'C:\Archivos_para_el_TP\pagos_consorcios.csv'

select * from pago.Pago

select * from expensas.expensa2

select * from Consorcio.UnidadFuncional