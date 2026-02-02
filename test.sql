USE Com5600G07
GO

IF NOT EXISTS (SELECT * FROM sys.schemas WHERE name = 'test')
BEGIN
    EXEC('CREATE SCHEMA [test]')
END
GO


CREATE OR ALTER PROCEDURE test.GenerarConsorcioInicial
    @NombreConsorcio VARCHAR(40),
    @Direccion NVARCHAR(100),
    @CantPisos INT, -- Cantidad de pisos a generar
    @DeptosPorPiso INT, -- Unidades por piso
    @IdConsorcioGenerado INT OUTPUT
AS
BEGIN
    SET NOCOUNT ON;
    
    BEGIN TRY
        -- 1. Crear Consorcio
        -- Calculamos superficie total y cantidad UF aprox para el header
        DECLARE @TotalUF INT = @CantPisos * @DeptosPorPiso;
        DECLARE @SupTotal DECIMAL(10,2) = @TotalUF * 50.00; -- Promedio 50m2
        
        DECLARE @NewIdConsorcio INT;
        
        -- Ejecutamos SP del grupo (sp_agrConsorcio)
        -- Nota: MoraPrimerVto y MoraProxVto hardcodeados para el test
        EXEC @NewIdConsorcio = consorcio.sp_agrConsorcio 
             @NombreConsorcio, @Direccion, @SupTotal, @TotalUF, 5.00, 10.00;
             
        SET @IdConsorcioGenerado = @NewIdConsorcio;
        PRINT 'Consorcio creado ID: ' + CAST(@NewIdConsorcio AS VARCHAR);

        -- 2. Generar Unidades Funcionales y Personas
        DECLARE @pisoActual INT = 1;
        DECLARE @deptoActual INT = 1;
        DECLARE @letraDepto CHAR(1);
        DECLARE @IdUF INT;
        DECLARE @Coeficiente DECIMAL(5,2) = 100.00 / @TotalUF; -- Coeficiente equitativo
        
        -- Variables para Persona
        DECLARE @DNI VARCHAR(10);
        DECLARE @Nombre VARCHAR(30);
        DECLARE @Apellido VARCHAR(30);
        DECLARE @Email VARCHAR(40);
        DECLARE @CVU CHAR(22);
        
        WHILE @pisoActual <= @CantPisos
        BEGIN
            SET @deptoActual = 1;
            WHILE @deptoActual <= @DeptosPorPiso
            BEGIN
                -- Letra A, B, C...
                SET @letraDepto = CHAR(64 + @deptoActual);
                
                -- Ejecutar SP (so_agrUnidadFuncional)
                EXEC @IdUF = consorcio.so_agrUnidadFuncional 
                     @Piso = @pisoActual,
                     @Depto = @letraDepto,
                     @Superficie = 50.00,
                     @Coeficiente = @Coeficiente,
                     @IdConsorcio = @NewIdConsorcio;
                     
                -- 3. Crear Propietario para la UF
                SET @DNI = CAST((30000000 + @IdUF) AS VARCHAR(10));
                SET @Nombre = 'Propietario ' + CAST(@IdUF AS VARCHAR);
                SET @Apellido = 'Test';
                SET @Email = 'prop' + CAST(@IdUF AS VARCHAR) + '@mail.com';
                -- Generar CVU Ficticio de 22 nros
                SET @CVU = '00000000000000' + RIGHT('00000000' + CAST(@IdUF AS VARCHAR), 8);
                
                -- Ejecutar SP Persona
                EXEC consorcio.sp_agrPersona 
                     @DNI, @Nombre, @Apellido, @Email, '1155554444', @CVU, @IdUF;
                     
                -- Asignar Rol Propietario (sp_agrOcupacion)
                EXEC consorcio.sp_agrOcupacion 'Propietario', @IdUF, @DNI;
                
                -- 4. Aleatoriamente agregar Inquilino (30% de probabilidad)
                IF (RAND() > 0.7)
                BEGIN
                    SET @DNI = CAST((40000000 + @IdUF) AS VARCHAR(10));
                    SET @Nombre = 'Inquilino ' + CAST(@IdUF AS VARCHAR);
                    SET @Email = 'inq' + CAST(@IdUF AS VARCHAR) + '@mail.com';
                    
                    EXEC consorcio.sp_agrPersona 
                         @DNI, @Nombre, @Apellido, @Email, '1166667777', @CVU, @IdUF;
                         
                    EXEC consorcio.sp_agrOcupacion 'Inquilino', @IdUF, @DNI;
                END
                
                -- 5. Aleatoriamente agregar Cochera (50% prob) y Baulera (20% prob)
                IF (RAND() > 0.5)
                    EXEC consorcio.sp_agrCochera 12.50, @IdUF;
                    
                IF (RAND() > 0.8)
                    EXEC consorcio.sp_agrBaulera 2.00, @IdUF;

                SET @deptoActual = @deptoActual + 1;
            END
            SET @pisoActual = @pisoActual + 1;
        END

    END TRY
    BEGIN CATCH
        PRINT 'Error en GenerarConsorcioInicial: ' + ERROR_MESSAGE();
    END CATCH
END
GO


CREATE OR ALTER PROCEDURE test.GenerarMovimientosMensuales
    @IdConsorcio INT,
    @FechaGeneracion DATE -- Fecha de generación de la expensa
AS
BEGIN
    SET NOCOUNT ON;
    BEGIN TRY
        -- Fechas de vencimiento calculadas
        DECLARE @Vto1 DATE = DATEADD(day, 10, @FechaGeneracion);
        DECLARE @Vto2 DATE = DATEADD(day, 20, @FechaGeneracion);
        
        -- 1. Crear la Expensa (Cabecera)
        -- Inicialmente con monto 0, luego calcularemos
        DECLARE @NroExpensa INT;
        
        EXEC @NroExpensa = expensas.sp_agrExpensa 
             @idConsorcio = @IdConsorcio,
             @fechaGeneracion = @FechaGeneracion,
             @fechaVto1 = @Vto1,
             @fechaVto2 = @Vto2,
             @montoTotal = 0; -- Se actualizará implícitamente con los gastos
             
        PRINT 'Expensa generada Nro: ' + CAST(@NroExpensa AS VARCHAR);

        -- 2. Generar Gastos Ordinarios (Luz, Agua, Limpieza)
        DECLARE @IdGasto INT;
        DECLARE @TotalGastos DECIMAL(12,2) = 0;
        DECLARE @MontoGasto DECIMAL(10,2);
        
        -- Gasto Luz
        SET @MontoGasto = 50000 + (RAND() * 10000);
        EXEC @IdGasto = gastos.sp_agrGasto @NroExpensa, @IdConsorcio, 'Ordinario', 'Factura Luz Edesur', @FechaGeneracion, @MontoGasto;
        EXEC gastos.sp_agrGastoOrdinario @IdGasto, 'Edesur', 'Servicios', 'A-0001-12345678';
        SET @TotalGastos = @TotalGastos + @MontoGasto;

        -- Gasto Limpieza
        SET @MontoGasto = 150000.00;
        EXEC @IdGasto = gastos.sp_agrGasto @NroExpensa, @IdConsorcio, 'Ordinario', 'Servicio Limpieza Mensual', @FechaGeneracion, @MontoGasto;
        EXEC gastos.sp_agrGastoOrdinario @IdGasto, 'Clean S.A.', 'Mantenimiento', 'B-0002-98765432';
        SET @TotalGastos = @TotalGastos + @MontoGasto;
        
        -- Gasto Extraordinario (Aleatorio)
        IF (RAND() > 0.7)
        BEGIN
            SET @MontoGasto = 200000.00;
            EXEC @IdGasto = gastos.sp_agrGasto @NroExpensa, @IdConsorcio, 'Extraordinario', 'Reparación Ascensor', @FechaGeneracion, @MontoGasto;
            EXEC gastos.sp_agrGastoExtraordinario @IdGasto, 1, 3; -- Cuota 1 de 3
            SET @TotalGastos = @TotalGastos + @MontoGasto;
        END

        -- Actualizar el monto total en la tabla Expensa (aunque el SP original solo hace insert, hacemos update manual para consistencia)
        UPDATE expensas.Expensa SET montoTotal = @TotalGastos WHERE nroExpensa = @NroExpensa;

        -- 3. Generar Prorrateos para cada UF del Consorcio
        -- Cursor para recorrer las UFs de este consorcio
        DECLARE @IdUF INT;
        DECLARE @Coef DECIMAL(5,2);
        DECLARE @MontoPagar DECIMAL(12,2);
        
        DECLARE cursor_uf CURSOR FOR 
            SELECT IdUF, Coeficiente 
            FROM consorcio.UnidadFuncional 
            WHERE IdConsorcio = @IdConsorcio;

        OPEN cursor_uf;
        FETCH NEXT FROM cursor_uf INTO @IdUF, @Coef;

        WHILE @@FETCH_STATUS = 0
        BEGIN
            -- Calculo simple: Gasto Total * Coeficiente / 100
            SET @MontoPagar = (@TotalGastos * @Coef) / 100.00;

            -- Insertar Prorrateo
            -- Asumimos SaldoAnterior=0 e Interes=0 para simplificar el test
            EXEC expensas.sp_agrProrrateo 
                 @Porcentaje = @Coef,
                 @NroExpensa = @NroExpensa,
                 @IdUF = @IdUF,
                 @SaldoAnterior = 0,
                 @PagosRecibidos = 0,
                 @InteresMora = 0,
                 @ExpensaOrdinaria = @MontoPagar, -- Simplificado
                 @ExpensaExtraordinaria = 0,
                 @Total = @MontoPagar,
                 @Deuda = @MontoPagar;

            -- 4. Generar Pagos (Aleatorio: algunos pagan total, otros parcial, otros nada)
            DECLARE @RandPago FLOAT = RAND();
            DECLARE @ImportePago DECIMAL(12,2) = 0;
            DECLARE @CuentaOrigen CHAR(22) = '00000000000000' + RIGHT('00000000' + CAST(@IdUF AS VARCHAR), 8);

            IF (@RandPago > 0.2) -- 80% paga algo
            BEGIN
                IF (@RandPago > 0.3) 
                    SET @ImportePago = @MontoPagar; -- Paga Total
                ELSE 
                    SET @ImportePago = @MontoPagar / 2; -- Paga Parcial

                -- Registrar Pago
                EXEC Pago.sp_agrPago 
                     @Fecha = @FechaGeneracion, 
                     @Importe = @ImportePago, 
                     @CuentaOrigen = @CuentaOrigen, 
                     @IdUF = @IdUF, 
                     @NroExpensa = @NroExpensa;
                     
                -- Actualizar 'PagosRecibidos' y 'Deuda' en Prorrateo (Manual, ya que sp_agrPago no parece actualizar prorrateo en el script provisto)
                UPDATE expensas.Prorrateo 
                SET PagosRecibidos = PagosRecibidos + @ImportePago,
                    Deuda = Deuda - @ImportePago
                WHERE NroExpensa = @NroExpensa AND IdUF = @IdUF;
            END

            FETCH NEXT FROM cursor_uf INTO @IdUF, @Coef;
        END

        CLOSE cursor_uf;
        DEALLOCATE cursor_uf;
        
        PRINT 'Movimientos generados exitosamente para Expensa ' + CAST(@NroExpensa AS VARCHAR);

    END TRY
    BEGIN CATCH
        PRINT 'Error en GenerarMovimientosMensuales: ' + ERROR_MESSAGE();
        IF CURSOR_STATUS('global','cursor_uf') >= -1
        BEGIN
            DEALLOCATE cursor_uf;
        END
    END CATCH
END
GO

-------------------------------------------------
--		    EJECUCION DE DATOS DE PRUEBA       --
-------------------------------------------------

DECLARE @IdConsorcio1 INT;

-- 1. Generar un Edificio "Torres del Sol" con 5 pisos, 4 deptos por piso
EXEC test.GenerarConsorcioInicial 
    @NombreConsorcio = 'Torres del Sol', 
    @Direccion = 'Av. Siempreviva 742', 
    @CantPisos = 5, 
    @DeptosPorPiso = 4,
    @IdConsorcioGenerado = @IdConsorcio1 OUTPUT;

-- 2. Generar movimientos para el mes actual sobre ese consorcio
-- Se crean expensas, gastos de luz/limpieza y pagos de los propietarios
EXEC test.GenerarMovimientosMensuales 
    @IdConsorcio = @IdConsorcio1, 
    @FechaGeneracion = '2025-11-01';

-- Verificación de datos
PRINT '--- VERIFICACION ---'
SELECT TOP 5 * FROM consorcio.Consorcio ORDER BY IdConsorcio DESC;
SELECT TOP 5 * FROM consorcio.UnidadFuncional WHERE IdConsorcio = @IdConsorcio1;
SELECT TOP 5 * FROM consorcio.Persona;
SELECT * FROM expensas.Expensa WHERE idConsorcio = @IdConsorcio1;
SELECT TOP 5 * FROM gastos.Gasto;
SELECT TOP 5 * FROM expensas.Prorrateo;
SELECT TOP 5 * FROM Pago.Pago;
GO