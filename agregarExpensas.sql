USE Com5600G07
GO

-- Aseguramos que exista el esquema test
IF NOT EXISTS (SELECT * FROM sys.schemas WHERE name = 'test') EXEC('CREATE SCHEMA [test]')
GO

CREATE OR ALTER PROCEDURE test.GenerarMovimientosMensuales
    @IdConsorcio INT,
    @FechaGeneracion DATE -- Fecha de generación de la expensa (ej: '2025-11-01')
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- Verificar si el consorcio existe antes de intentar nada
        IF NOT EXISTS (SELECT 1 FROM consorcio.Consorcio WHERE IdConsorcio = @IdConsorcio)
        BEGIN
            PRINT 'El Consorcio ID ' + CAST(@IdConsorcio AS VARCHAR) + ' no existe. Saltando...';
            RETURN;
        END

        -- Fechas de vencimiento
        DECLARE @Vto1 DATE = DATEADD(day, 10, @FechaGeneracion);
        DECLARE @Vto2 DATE = DATEADD(day, 20, @FechaGeneracion);
        
        -- 1. Crear la Expensa (Cabecera)
        DECLARE @NroExpensa INT;
        
        EXEC @NroExpensa = expensas.sp_agrExpensa 
             @idConsorcio = @IdConsorcio,
             @fechaGeneracion = @FechaGeneracion,
             @fechaVto1 = @Vto1,
             @fechaVto2 = @Vto2,
             @montoTotal = 0; -- Se actualizará luego
             
        PRINT '>> Generando datos para Consorcio ' + CAST(@IdConsorcio AS VARCHAR) + ' | Expensa Nro: ' + CAST(@NroExpensa AS VARCHAR);

        -- 2. Generar Gastos Aleatorios
        DECLARE @IdGasto INT;
        DECLARE @TotalGastos DECIMAL(12,2) = 0;
        DECLARE @MontoGasto DECIMAL(10,2);
        
        -- Gasto Luz
        SET @MontoGasto = 40000 + (RAND() * 20000);
        EXEC @IdGasto = gastos.sp_agrGasto @NroExpensa, @IdConsorcio, 'Ordinario', 'Factura Luz', @FechaGeneracion, @MontoGasto;
        EXEC gastos.sp_agrGastoOrdinario @IdGasto, 'Proveedor Energia', 'Servicios', 'A-0001-1111';
        SET @TotalGastos = @TotalGastos + @MontoGasto;

        -- Gasto Limpieza / Mantenimiento
        SET @MontoGasto = 100000 + (RAND() * 50000);
        EXEC @IdGasto = gastos.sp_agrGasto @NroExpensa, @IdConsorcio, 'Ordinario', 'Abono Mantenimiento', @FechaGeneracion, @MontoGasto;
        EXEC gastos.sp_agrGastoOrdinario @IdGasto, 'Mantenimiento SRL', 'Mantenimiento', 'B-0002-2222';
        SET @TotalGastos = @TotalGastos + @MontoGasto;
        
        -- Gasto Extraordinario (A veces)
        IF (RAND() > 0.5) -- 50% de probabilidad
        BEGIN
            SET @MontoGasto = 150000.00;
            EXEC @IdGasto = gastos.sp_agrGasto @NroExpensa, @IdConsorcio, 'Extraordinario', 'Reparacion Bomba Agua', @FechaGeneracion, @MontoGasto;
            EXEC gastos.sp_agrGastoExtraordinario @IdGasto, 1, 6; 
            SET @TotalGastos = @TotalGastos + @MontoGasto;
        END

        -- Actualizar monto expensa
        UPDATE expensas.Expensa SET montoTotal = @TotalGastos WHERE nroExpensa = @NroExpensa;

        -- 3. Generar Prorrateos y Pagos (Solo si hay UFs cargadas)
        DECLARE @IdUF INT;
        DECLARE @Coef DECIMAL(5,2);
        DECLARE @MontoPagar DECIMAL(12,2);
        DECLARE @UFsEncontradas INT = 0;
        
        DECLARE cursor_uf CURSOR FOR 
            SELECT IdUF, Coeficiente 
            FROM consorcio.UnidadFuncional 
            WHERE IdConsorcio = @IdConsorcio;

        OPEN cursor_uf;
        FETCH NEXT FROM cursor_uf INTO @IdUF, @Coef;

        WHILE @@FETCH_STATUS = 0
        BEGIN
            SET @UFsEncontradas = @UFsEncontradas + 1;
            
            -- Calculo cuota
            SET @MontoPagar = (@TotalGastos * @Coef) / 100.00;

            -- Insertar Prorrateo
            EXEC expensas.sp_agrProrrateo 
                 @Porcentaje = @Coef, @NroExpensa = @NroExpensa, @IdUF = @IdUF,
                 @SaldoAnterior = 0, @PagosRecibidos = 0, @InteresMora = 0,
                 @ExpensaOrdinaria = @MontoPagar, @ExpensaExtraordinaria = 0,
                 @Total = @MontoPagar, @Deuda = @MontoPagar;

            -- 4. Generar Pago Simulado (80% prob de pago)
            IF (RAND() > 0.2) 
            BEGIN
                -- Generar cuenta origen ficticia basada en el ID de UF para cumplir el check de 22 caracteres
                DECLARE @CuentaOrigen CHAR(22) = '00000000000000' + RIGHT('00000000' + CAST(@IdUF AS VARCHAR), 8);
                
                -- Insertar Pago
                EXEC Pago.sp_agrPago 
                     @Fecha = @FechaGeneracion, 
                     @Importe = @MontoPagar, -- Paga el total
                     @CuentaOrigen = @CuentaOrigen, 
                     @IdUF = @IdUF, 
                     @NroExpensa = @NroExpensa;
                     
                -- Actualizar deuda en Prorrateo (manual)
                UPDATE expensas.Prorrateo 
                SET PagosRecibidos = PagosRecibidos + @MontoPagar, Deuda = 0
                WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF;
            END

            FETCH NEXT FROM cursor_uf INTO @IdUF, @Coef;
        END

        CLOSE cursor_uf;
        DEALLOCATE cursor_uf;
        
        IF @UFsEncontradas = 0
            PRINT '   ADVERTENCIA: El Consorcio ' + CAST(@IdConsorcio AS VARCHAR) + ' no tiene UFs. Se generó expensa pero no liquidaciones.';

    END TRY
    BEGIN CATCH
        PRINT 'Error procesando Consorcio ' + CAST(@IdConsorcio AS VARCHAR) + ': ' + ERROR_MESSAGE();
        IF CURSOR_STATUS('global','cursor_uf') >= -1 DEALLOCATE cursor_uf;
    END CATCH
END
GO
SET NOCOUNT ON;

---------------------------------------------------------
-- 1. DEFINICION DE CONSORCIOS Y MESES A GENERAR
---------------------------------------------------------

-- Tabla de Consorcios
DECLARE @MisConsorcios TABLE (Id INT);
INSERT INTO @MisConsorcios (Id) VALUES (1), (2), (3), (4), (6);

-- Tabla de Fechas a Generar (Julio a Noviembre)
DECLARE @FechasGeneracion TABLE (Fecha DATE);
INSERT INTO @FechasGeneracion (Fecha) VALUES 
('2025-07-01'), -- Julio
('2025-08-01'), -- Agosto
('2025-09-01'), -- Septiembre
('2025-10-01'), -- Octubre
('2025-11-01'); -- Noviembre (Mes actual, válido porque hoy es 24)

---------------------------------------------------------
-- 2. PROCESO DE GENERACION
---------------------------------------------------------
DECLARE @IdConsorcio INT;
DECLARE @FechaActual DATE;
DECLARE @ExisteExpensa INT;

-- Cursor para recorrer cada Consorcio
DECLARE cursor_cons CURSOR FOR SELECT Id FROM @MisConsorcios;

OPEN cursor_cons;
FETCH NEXT FROM cursor_cons INTO @IdConsorcio;

WHILE @@FETCH_STATUS = 0
BEGIN
    PRINT '==================================================';
    PRINT 'Procesando Consorcio ID: ' + CAST(@IdConsorcio AS VARCHAR);

    -- Cursor anidado para recorrer cada Mes
    DECLARE cursor_mes CURSOR FOR SELECT Fecha FROM @FechasGeneracion;
    OPEN cursor_mes;
    FETCH NEXT FROM cursor_mes INTO @FechaActual;

    WHILE @@FETCH_STATUS = 0
    BEGIN
        -- Validar si ya existe una expensa para este mes/año y este consorcio
        -- para evitar duplicados si corres el script varias veces.
        SELECT @ExisteExpensa = nroExpensa 
        FROM expensas.Expensa 
        WHERE idConsorcio = @IdConsorcio 
          AND MONTH(fechaGeneracion) = MONTH(@FechaActual) 
          AND YEAR(fechaGeneracion) = YEAR(@FechaActual);

        IF @ExisteExpensa IS NOT NULL
        BEGIN
            PRINT '   [SALTAR] Ya existen datos para el mes ' + CAST(MONTH(@FechaActual) AS VARCHAR) + '/' + CAST(YEAR(@FechaActual) AS VARCHAR);
        END
        ELSE
        BEGIN
            PRINT '   [GENERAR] Creando movimientos para ' + CAST(@FechaActual AS VARCHAR) + '...';
            
            -- Ejecutar el generador
            EXEC test.GenerarMovimientosMensuales 
                @IdConsorcio = @IdConsorcio, 
                @FechaGeneracion = @FechaActual;
        END

        FETCH NEXT FROM cursor_mes INTO @FechaActual;
    END

    CLOSE cursor_mes;
    DEALLOCATE cursor_mes;

    FETCH NEXT FROM cursor_cons INTO @IdConsorcio;
END

CLOSE cursor_cons;
DEALLOCATE cursor_cons;

PRINT '==================================================';
PRINT 'PROCESO FINALIZADO - DATOS COMPLETOS HASTA NOV 2025';
PRINT '==================================================';
GO
select * from expensas.Expensa
select * from pago.Pago