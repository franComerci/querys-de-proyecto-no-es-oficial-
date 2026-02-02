CREATE OR ALTER PROCEDURE expensas.Sp_ActualizarHistoricoProrrateo
    @ListaExpensas NVARCHAR(MAX)  -- Recibe lista de expensas separadas por coma
AS
BEGIN
    SET NOCOUNT ON;
    
    PRINT 'Actualizando histórico para ' + @ListaExpensas + ' expensas';
    
    BEGIN TRY
        -- Insertar o actualizar histórico para todas las expensas de la lista
        MERGE INTO HistoricoProrrateo AS target
        USING (
            SELECT 
                p.IdUF,
                e.fechaGeneracion as Mes,
                p.Total as TotalFinal,
                ISNULL(p.PagosRecibidos, 0) as TotalPago,
                (SELECT TOP 1 per.CVU FROM consorcio.Persona per WHERE per.idUF = p.IdUF) as CVU,
                e.idConsorcio as IDConsorcio
            FROM expensas.Prorrateo p
            INNER JOIN expensas.Expensa2 e ON p.NroExpensa = e.nroExpensa
            WHERE p.NroExpensa IN (
                SELECT value FROM STRING_SPLIT(@ListaExpensas, ',')
            )
        ) AS source
        ON target.IDuF = source.IdUF AND target.Mes = source.Mes
        WHEN MATCHED THEN
            UPDATE SET 
                TotalFinal = source.TotalFinal,
                TotalPago = source.TotalPago,
                CVU = source.CVU
        WHEN NOT MATCHED THEN
            INSERT (IDuF, Mes, TotalFinal, TotalPago, CVU, IDConsorcio)
            VALUES (source.IdUF, source.Mes, source.TotalFinal, source.TotalPago, source.CVU, source.IDConsorcio);
        
        PRINT 'Histórico actualizado para ' + CAST(@@ROWCOUNT AS VARCHAR(10)) + ' registros';
        
    END TRY
    BEGIN CATCH
        PRINT 'Error actualizando histórico: ' + ERROR_MESSAGE();
        THROW;
    END CATCH
END
GO

CREATE OR ALTER PROCEDURE expensas.Sp_CalcularSaldosAnteriores
    @ListaExpensas NVARCHAR(MAX)  -- Recibe lista de expensas separadas por coma
AS
BEGIN
    SET NOCOUNT ON;
    
    PRINT 'Calculando saldos anteriores para ' + @ListaExpensas + ' expensas';
    
    BEGIN TRY
        -- Tabla temporal para las expensas a procesar
        IF OBJECT_ID('tempdb..#ExpensasProcesar') IS NOT NULL DROP TABLE #ExpensasProcesar;
        CREATE TABLE #ExpensasProcesar (
            NroExpensa INT,
            FechaExpensa DATE
        );
        
        -- Insertar expensas a procesar
        INSERT INTO #ExpensasProcesar (NroExpensa, FechaExpensa)
        SELECT e.nroExpensa, e.fechaGeneracion
        FROM expensas.Expensa2 e
        WHERE e.nroExpensa IN (
            SELECT value FROM STRING_SPLIT(@ListaExpensas, ',')
        );
        
        -- Calcular SaldoAnterior desde histórico usando operaciones por conjuntos
        UPDATE p
        SET SaldoAnterior = ISNULL(hp_anterior.SaldoAnterior, 0)
        FROM expensas.Prorrateo p
        INNER JOIN #ExpensasProcesar ep ON p.NroExpensa = ep.NroExpensa
        OUTER APPLY (
            SELECT TOP 1 (hp.TotalFinal - hp.TotalPago) as SaldoAnterior
            FROM HistoricoProrrateo hp
            INNER JOIN expensas.Expensa2 e_ant ON e_ant.fechaGeneracion = hp.Mes
            WHERE hp.IDuF = p.IdUF
              AND e_ant.fechaGeneracion < ep.FechaExpensa
              AND (hp.TotalFinal - hp.TotalPago) > 0
            ORDER BY e_ant.fechaGeneracion DESC
        ) hp_anterior;
        
        PRINT 'Saldos anteriores calculados: ' + CAST(@@ROWCOUNT AS VARCHAR(10));
        
        -- Calcular InteresMora (2% mensual sobre saldo anterior)
        UPDATE expensas.Prorrateo
        SET InteresMora = SaldoAnterior * 0.02
        WHERE NroExpensa IN (SELECT NroExpensa FROM #ExpensasProcesar)
          AND SaldoAnterior > 0;
        
        PRINT 'Intereses mora calculados: ' + CAST(@@ROWCOUNT AS VARCHAR(10));
        
        -- Recalcular Total y Deuda con los nuevos campos
        UPDATE expensas.Prorrateo
        SET 
            Total = ISNULL(ExpensaOrdinaria, 0) + ISNULL(ExpensaExtraordinaria, 0) 
                   + ISNULL(InteresMora, 0) + ISNULL(SaldoAnterior, 0),
            Deuda = ISNULL(ExpensaOrdinaria, 0) + ISNULL(ExpensaExtraordinaria, 0) 
                   + ISNULL(InteresMora, 0) + ISNULL(SaldoAnterior, 0) 
                   - ISNULL(PagosRecibidos, 0)
        WHERE NroExpensa IN (SELECT NroExpensa FROM #ExpensasProcesar);
        
        PRINT 'Totales y deudas recalculados: ' + CAST(@@ROWCOUNT AS VARCHAR(10));
        
        DROP TABLE #ExpensasProcesar;
        
    END TRY
    BEGIN CATCH
        PRINT 'Error calculando saldos anteriores: ' + ERROR_MESSAGE();
        IF OBJECT_ID('tempdb..#ExpensasProcesar') IS NOT NULL 
            DROP TABLE #ExpensasProcesar;
        THROW;
    END CATCH
END
GO