
--a llenar
IF OBJECT_ID('expensas.Prorrateo','U') IS NULL
BEGIN
        CREATE TABLE expensas.Prorrateo(
        IdProrrateo INT IDENTITY(1,1),
        NroExpensa INT NOT NULL,
        IdUF INT NOT NULL,
        porcentaje DECIMAL(12,2),
        SaldoAnterior DECIMAL(12,2) NOT NULL CHECK (SaldoAnterior >= 0),
        PagosRecibidos DECIMAL(12,2) NOT NULL CHECK (PagosRecibidos >= 0),
        InteresMora DECIMAL(12,2) NOT NULL CHECK (InteresMora >= 0),
        ExpensaOrdinaria DECIMAL(12,2) CHECK (ExpensaOrdinaria >= 0),
        ExpensaExtraordinaria DECIMAL(12,2) CHECK (ExpensaExtraordinaria >= 0),
        Total DECIMAL(12,2) CHECK (Total >= 0),
        Deuda DECIMAL(12,2) CHECK (Deuda >= 0),
        PRIMARY KEY (NroExpensa, IdUF),
        FOREIGN KEY (NroExpensa) REFERENCES expensas.Expensa2(nroExpensa),
        FOREIGN KEY (IdUF) REFERENCES consorcio.UnidadFuncional(IdUF)
    );
END


CREATE TABLE expensas.Expensa2 (
    nroExpensa INT NOT NULL IDENTITY(1,1) PRIMARY KEY,
    idConsorcio INT NOT NULL,
    fechaGeneracion DATE NOT NULL,
    fechaVto1 DATE,
    fechaVto2 DATE,
    montoTotal DECIMAL(10,2),
    CONSTRAINT FK_Expensa_Consorcio FOREIGN KEY (idConsorcio) REFERENCES consorcio.Consorcio (IdConsorcio)
);
go

CREATE TABLE gastos.Gasto2 (
    idGasto INT NOT NULL IDENTITY(1,1) PRIMARY KEY,
    nroExpensa INT NOT NULL,
    idConsorcio INT NOT NULL,
    tipo VARCHAR(16) CHECK (tipo IN ('Ordinario','Extraordinario')),
    descripcion VARCHAR(200),
    fechaEmision DATE DEFAULT GETDATE(),
    importe DECIMAL(10,2) DEFAULT 0,
    CONSTRAINT FK_Gasto_Consorcio
        FOREIGN KEY (idConsorcio) REFERENCES consorcio.Consorcio (IdConsorcio),
    CONSTRAINT FK_Gasto_Expensa
        FOREIGN KEY (nroExpensa) REFERENCES expensas.Expensa2 (nroExpensa)
);
go

CREATE TABLE gastos.Gasto_Ordinario2 (
    idGasto INT NOT NULL PRIMARY KEY,
    nombreProveedor VARCHAR(100),
    categoria VARCHAR(35),
    nroFactura VARCHAR(50),
    CONSTRAINT FK_Ordinario_Gasto
        FOREIGN KEY (idGasto) REFERENCES gastos.Gasto2 (idGasto)
);
go

CREATE TABLE gastos.Gasto_Extraordinario2 (
    idGasto INT NOT NULL PRIMARY KEY,
    cuotaActual TINYINT,
    cantCuotas TINYINT,
    CONSTRAINT FK_Extraordinario_Gasto2
        FOREIGN KEY (idGasto) REFERENCES gastos.Gasto2 (idGasto)
);
go

IF OBJECT_ID('consorcio.UnidadFuncional','U') IS NULL
BEGIN
    CREATE TABLE consorcio.UnidadFuncional(
        IdUF INT IDENTITY(1,1) PRIMARY KEY,
        Piso NVARCHAR(10) NOT NULL,
        Depto NVARCHAR(10) NOT NULL,
        Superficie DECIMAL(6,2) NOT NULL CHECK(Superficie>0),
        Coeficiente DECIMAL(5,2) NOT NULL CHECK(Coeficiente>0 AND Coeficiente<=100),
        IdConsorcio INT NOT NULL,
        FOREIGN KEY(IdConsorcio) REFERENCES consorcio.Consorcio(IdConsorcio)
    );
END

IF OBJECT_ID('consorcio.Persona','U') IS NULL 
BEGIN
    CREATE TABLE consorcio.Persona(
        DNI VARCHAR(10) PRIMARY KEY,
        Nombre VARCHAR(30) NOT NULL,
        Apellido VARCHAR(30) NOT NULL,
        Email VARCHAR(40),
        Telefono VARCHAR(15),
        CVU CHAR(22), 
        idUF int,
        FOREIGN KEY(idUF) REFERENCES consorcio.UnidadFuncional(IdUF)
    );
END
    
IF OBJECT_ID('consorcio.Ocupacion','U') IS NULL
BEGIN 
    CREATE TABLE consorcio.Ocupacion(
        Id_Ocupacion INT IDENTITY(1,1) PRIMARY KEY,
        Rol CHAR(11) NOT NULL CHECK (Rol IN ('Propietario','Inquilino')),
        IdUF INT NOT NULL,
        DNI VARCHAR(10) NOT NULL,
        FOREIGN KEY(IdUF) REFERENCES consorcio.UnidadFuncional(IdUF),
        FOREIGN KEY(DNI) REFERENCES consorcio.Persona(DNI),
    );
END
IF OBJECT_ID('Pago.Pago','U') IS NULL
BEGIN
    CREATE TABLE Pago.Pago(
        IdPago INT IDENTITY(1,1) PRIMARY KEY,
        Fecha DATE NOT NULL,
        Importe DECIMAL(12,2) NOT NULL CHECK(Importe>=0),
        CuentaOrigen CHAR(22) NOT NULL,
        IdUF INT NOT NULL,
        nroExpensa int not null default 1,
        FOREIGN KEY(IdUF) REFERENCES consorcio.UnidadFuncional(IdUF),
        FOREIGN KEY (nroExpensa) REFERENCES expensas.Expensa2(nroExpensa)
    );
END
GO



CREATE OR ALTER PROCEDURE expensas.GenerarProrrateoCompleto
    @NroExpensa INT,
    @FechaPago DATE = NULL
AS
BEGIN
    SET NOCOUNT ON;

    BEGIN TRY
        BEGIN TRANSACTION;

        -- Limpiar prorrateos existentes
        DELETE FROM expensas.Prorrateo WHERE NroExpensa = @NroExpensa;

        -- Calcular totales por tipo de gasto (USANDO DISTINCT o GROUP BY)
        DECLARE @TotalOrdinarios DECIMAL(12,2), @TotalExtraordinarios DECIMAL(12,2);
        
        -- OPCIÓN A: Usar DISTINCT para evitar duplicados
        SELECT @TotalOrdinarios = ISNULL(SUM(DISTINCT importe), 0) 
        FROM gastos.Gasto2 
        WHERE nroExpensa = @NroExpensa AND tipo = 'Ordinario';
        
        SELECT @TotalExtraordinarios = ISNULL(SUM(DISTINCT importe), 0) 
        FROM gastos.Gasto2 
        WHERE nroExpensa = @NroExpensa AND tipo = 'Extraordinario';

        -- OPCIÓN B: Agrupar por descripción (más precisa)
        /*
        SELECT @TotalOrdinarios = ISNULL(SUM(importe_unico), 0)
        FROM (
            SELECT DISTINCT descripcion, importe as importe_unico
            FROM gastos.Gasto2 
            WHERE nroExpensa = @NroExpensa AND tipo = 'Ordinario'
        ) as gastos_unicos;

        SELECT @TotalExtraordinarios = ISNULL(SUM(importe_unico), 0)
        FROM (
            SELECT DISTINCT descripcion, importe as importe_unico
            FROM gastos.Gasto2 
            WHERE nroExpensa = @NroExpensa AND tipo = 'Extraordinario'
        ) as gastos_unicos;
        */

        PRINT 'Totales corregidos:';
        PRINT '- Ordinarios: $' + CAST(@TotalOrdinarios AS VARCHAR);
        PRINT '- Extraordinarios: $' + CAST(@TotalExtraordinarios AS VARCHAR);

        -- Obtener consorcio y fechas
        DECLARE @IdConsorcio INT;
        SELECT @IdConsorcio = idConsorcio FROM expensas.Expensa2 WHERE nroExpensa = @NroExpensa;

        DECLARE @FechaVto1 DATE, @FechaVto2 DATE;
        SELECT @FechaVto1 = fechaVto1, @FechaVto2 = fechaVto2
        FROM expensas.Expensa2 
        WHERE nroExpensa = @NroExpensa;

        -- Calcular porcentaje de interés
        DECLARE @PorcentajeInteres DECIMAL(5,2) = 0;
        IF @FechaPago IS NOT NULL
        BEGIN
            SET @PorcentajeInteres = CASE 
                WHEN @FechaPago > @FechaVto2 THEN 5.00
                WHEN @FechaPago > @FechaVto1 THEN 2.00
                ELSE 0.00 
            END;
        END

        -- Insertar prorrateo CORREGIDO
        INSERT INTO expensas.Prorrateo (
            NroExpensa, IdUF, porcentaje, SaldoAnterior, PagosRecibidos, InteresMora,
            ExpensaOrdinaria, ExpensaExtraordinaria, Total, Deuda
        )
        SELECT 
            @NroExpensa,
            uf.IdUF,
            uf.Coeficiente,
            ISNULL((SELECT TOP 1 Deuda FROM expensas.Prorrateo p2 
                   WHERE p2.IdUF = uf.IdUF AND p2.NroExpensa < @NroExpensa
                   ORDER BY p2.NroExpensa DESC), 0),
            ISNULL((SELECT SUM(Importe) FROM Pago.Pago p 
                   WHERE p.IdUF = uf.IdUF AND p.NroExpensa = @NroExpensa), 0),
            CASE WHEN @PorcentajeInteres > 0 THEN 
                (ROUND((@TotalOrdinarios * uf.Coeficiente / 100), 2) + 
                 ROUND((@TotalExtraordinarios * uf.Coeficiente / 100), 2)) * (@PorcentajeInteres / 100)
            ELSE 0 END,
            ROUND((@TotalOrdinarios * uf.Coeficiente / 100), 2),
            ROUND((@TotalExtraordinarios * uf.Coeficiente / 100), 2),
            ROUND((@TotalOrdinarios * uf.Coeficiente / 100), 2) + 
            ROUND((@TotalExtraordinarios * uf.Coeficiente / 100), 2),
            ISNULL((SELECT TOP 1 Deuda FROM expensas.Prorrateo p2 
                   WHERE p2.IdUF = uf.IdUF AND p2.NroExpensa < @NroExpensa
                   ORDER BY p2.NroExpensa DESC), 0) +
            ROUND((@TotalOrdinarios * uf.Coeficiente / 100), 2) + 
            ROUND((@TotalExtraordinarios * uf.Coeficiente / 100), 2) -
            ISNULL((SELECT SUM(Importe) FROM Pago.Pago p 
                   WHERE p.IdUF = uf.IdUF AND p.NroExpensa = @NroExpensa), 0) +
            CASE WHEN @PorcentajeInteres > 0 THEN 
                (ROUND((@TotalOrdinarios * uf.Coeficiente / 100), 2) + 
                 ROUND((@TotalExtraordinarios * uf.Coeficiente / 100), 2)) * (@PorcentajeInteres / 100)
            ELSE 0 END
        FROM consorcio.UnidadFuncional uf
        WHERE uf.IdConsorcio = @IdConsorcio;

        PRINT 'Prorrateo corregido generado: ' + CAST(@@ROWCOUNT AS VARCHAR) + ' registros';

        COMMIT TRANSACTION;
    END TRY
    BEGIN CATCH
        IF @@TRANCOUNT > 0
            ROLLBACK TRANSACTION;
        DECLARE @ErrorMessage NVARCHAR(4000) = ERROR_MESSAGE();
        RAISERROR(@ErrorMessage, 16, 1);
    END CATCH;
END;
GO

select * from expensas.Prorrateo
select * from expensas.expensa2

EXEC expensas.GenerarProrrateoCompleto 37, '2024-11-12';


    SELECT 
    NroExpensa,
    COUNT(*) as CantidadPagos,
    SUM(Importe) as TotalRecaudado
FROM Pago.Pago 
GROUP BY NroExpensa
ORDER BY NroExpensa;

SELECT 
    p.IdPago,
    p.Fecha,
    p.Importe,
    p.IdUF,
    p.NroExpensa,
    uf.Piso,
    uf.Depto
FROM Pago.Pago p
INNER JOIN consorcio.UnidadFuncional uf ON p.IdUF = uf.IdUF
WHERE p.NroExpensa = 46;


-- Primero ver los gastos únicos reales
SELECT 
    tipo,
    descripcion,
    COUNT(*) as VecesRepetido,
    AVG(importe) as ImportePromedio
FROM gastos.Gasto2 
WHERE nroExpensa = 37
GROUP BY tipo, descripcion
ORDER BY tipo, descripcion;

-- Luego ejecutar el procedure corregido
EXEC expensas.GenerarProrrateoCompleto 37;

-- Ver resultados
SELECT 
    NroExpensa,
    IdUF,
    ExpensaOrdinaria,
    ExpensaExtraordinaria, 
    Total,
    PagosRecibidos,
    Deuda
FROM expensas.Prorrateo 
WHERE NroExpensa = 37;