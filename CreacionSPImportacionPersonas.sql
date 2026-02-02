CREATE OR ALTER PROCEDURE consorcio.importarPersonas
@rutaArch nvarchar(255)
as
BEGIN 
    SET NOCOUNT ON;
    declare @hashArch varchar(64);
    declare @nameArch nvarchar(255);
    declare @archProcesado int = 0;
    
    begin try

       --busco el hash del archivo
       set @hashArch = dbo.hashArchivo(@rutaArch);
       set @nameArch = right(@rutaArch, charindex('\', reverse(@rutaArch)) - 1);
       
       print 'iniciando importacion del archivo: ' + @nameArch;



        --creo una temp para la estructura del csv
        if object_id ('tempdb..#personasTemp') is not null
            drop table #personasTemp;

        create table #personasTemp (
            nombre nvarchar(50),
            apellido nvarchar(50),
            dni varchar(10),
            email nvarchar(100),
            tel varchar(15),
            CVU_CBU char(22),
            inquilino int
        );

       -- importo el csv y uso ; como separador de campo
      

       declare @sql nvarchar(max);
       set @sql = N'bulk insert #personasTemp from '''+@rutaArch + '''with (
       firstrow = 2, 
       fieldterminator = '';'',
       rowterminator = ''\n'', 
       codepage = ''65001'',
       tablock)';
       
       exec sp_executesql @sql;
       
       insert into consorcio.Persona(DNI, Nombre ,Apellido, Email, Telefono, CVU, IdUF)
       select 
            LTRIM(RTRIM(dni)),
            LTRIM(RTRIM(nombre)),
            LTRIM(RTRIM(apellido)),
            LTRIM(RTRIM(email)),
            LTRIM(RTRIM(tel)),
            LTRIM(RTRIM(CVU_CBU)), 
            1 --esto lo tengo que cambiar, tengo que encontrar la forma de ver que cada 
                --uno tenga su uf
        from #personasTemp
        
        --me quedaba con espacios, por eso uso ltrim y rtrim

        print 'termino la importacion, cantidad de registros: ' + cast(@@rowcount as varchar);
        drop table #personasTemp;

    end try
    
    begin catch
    
        print 'error';
    
        if OBJECT_ID('tempdb..#personasTemp') is not null
            drop table #personasTemp;
        throw;
     
     end catch
end 


IF OBJECT_ID('ArchivosProcesados','U') IS NULL
BEGIN
    CREATE TABLE ArchivosProcesados (
        IdArchivo INT IDENTITY(1,1) PRIMARY KEY,
        NombreArchivo NVARCHAR(255) NOT NULL,
        HashArchivo VARCHAR(64) NOT NULL,
        FechaProcesado DATETIME2 DEFAULT GETDATE(),
        TipoArchivo VARCHAR(50) NOT NULL,
        RegistrosProcesados INT DEFAULT 0,
        Usuario VARCHAR(50) DEFAULT SYSTEM_USER
    );
    
    PRINT 'Tabla ArchivosProcesados creada.';
END
GO


execute consorcio.importarPersonas @rutaArch = 'C:\Archivos_para_el_TP\inquilino-propietarios-datos.csv'

select * from consorcio.Persona



use Com5600G07
/*
CREATE OR ALTER PROCEDURE consorcio.importarPersonas
@rutaArch nvarchar(255)
as
BEGIN 
    SET NOCOUNT ON;
    declare @hashArch varchar(64);
    declare @nameArch nvarchar(255);
    declare @archProcesado int = 0;
    
    begin try

       --busco el hash del archivo
       set @hashArch = dbo.hashArchivo(@rutaArch);
       set @nameArch = right(@rutaArch, charindex('\', reverse(@rutaArch)) - 1);
       
       print 'iniciando importacion del archivo: ' + @nameArch;



        --creo una temp para la estructura del csv
        if object_id ('tempdb..#personasTemp') is not null
            drop table #personasTemp;

        create table #personasTemp (
            nombre nvarchar(50),
            apellido nvarchar(50),
            dni varchar(10),
            email nvarchar(100),
            tel varchar(15),
            CVU_CBU char(22),
            inquilino int
        );

       -- importo el csv y uso ; como separador de campo
      
       declare @sql nvarchar(max);
       set @sql = N'bulk insert #personasTemp from '''+@rutaArch + '''with (
       firstrow = 2, 
       fieldterminator = '';'',
       rowterminator = ''\n'', 
       codepage = ''65001'',
       tablock)';
       
       exec sp_executesql @sql;
       
       insert into consorcio.Persona(DNI, Nombre ,Apellido, Email, Telefono, CVU, IdUF)
       select 
            LTRIM(RTRIM(dni)),
            LTRIM(RTRIM(nombre)),
            LTRIM(RTRIM(apellido)),
            LTRIM(RTRIM(email)),
            LTRIM(RTRIM(tel)),
            LTRIM(RTRIM(CVU_CBU)), 
            --1 --esto lo tengo que cambiar, tengo que encontrar la forma de ver que cada 
                --uno tenga su uf
            
        from #personasTemp
        
        --me quedaba con espacios, por eso uso ltrim y rtrim

        print 'termino la importacion, cantidad de registros: ' + cast(@@rowcount as varchar);
        drop table #personasTemp;

    end try
    
    begin catch
    
        print 'error';
    
        if OBJECT_ID('tempdb..#personasTemp') is not null
            drop table #personasTemp;
        throw;
     
     end catch
end 


IF OBJECT_ID('ArchivosProcesados','U') IS NULL
BEGIN
    CREATE TABLE ArchivosProcesados (
        IdArchivo INT IDENTITY(1,1) PRIMARY KEY,
        NombreArchivo NVARCHAR(255) NOT NULL,
        HashArchivo VARCHAR(64) NOT NULL,
        FechaProcesado DATETIME2 DEFAULT GETDATE(),
        TipoArchivo VARCHAR(50) NOT NULL,
        RegistrosProcesados INT DEFAULT 0,
        Usuario VARCHAR(50) DEFAULT SYSTEM_USER
    );
    
    PRINT 'Tabla ArchivosProcesados creada.';
END
GO
*/

EXEC consorcio.importarPersonas
    @rutaArchPersonas = 'C:\Archivos_para_el_TP\Inquilino-propietarios-datos.csv',
    @rutaArchUFs = 'C:\Archivos_para_el_TP\Inquilino-propietarios-UF.csv';
select * from consorcio.Persona

truncate ta
truncate table consorcio.Persona


CREATE OR ALTER PROCEDURE consorcio.importarPersonas
    @rutaArchPersonas nvarchar(255),
    @rutaArchUFs nvarchar(255)
AS
BEGIN 
    SET NOCOUNT ON;

    -- 1. LIMPIAR tablas manualmente
    PRINT 'Limpiando tablas...';
    DELETE FROM consorcio.Ocupacion;
    DELETE FROM consorcio.Persona;
    
    -- Verificar limpieza
    DECLARE @countPersonas INT;
    SELECT @countPersonas = COUNT(*) FROM consorcio.Persona;
    PRINT 'Personas después de limpiar: ' + CAST(@countPersonas AS VARCHAR);

    -- 2. Tablas temporales
    PRINT 'Creando tablas temporales...';
    IF OBJECT_ID('tempdb..#personasTemp') IS NOT NULL DROP TABLE #personasTemp;
    IF OBJECT_ID('tempdb..#UFsConCVU') IS NOT NULL DROP TABLE #UFsConCVU;

    CREATE TABLE #personasTemp (
        nombre nvarchar(50),
        apellido nvarchar(50),
        dni varchar(10),
        email nvarchar(100),
        tel varchar(15),
        CVU_CBU char(22),
        inquilino int
    );

    CREATE TABLE #UFsConCVU (
        CVU_CBU char(22),
        [Nombre del consorcio] nvarchar(100),
        nroUnidadFuncional nvarchar(10),
        piso nvarchar(10),
        departamento nvarchar(10)
    );

    -- 3. Importar archivos
    PRINT '3. Importando archivos...';
    
    DECLARE @sql nvarchar(max) = N'
        BULK INSERT #personasTemp FROM ''' + @rutaArchPersonas + ''' WITH (
            FIRSTROW = 2, FIELDTERMINATOR = '';'', ROWTERMINATOR = ''\n'', 
            CODEPAGE = ''65001'', MAXERRORS = 1000
        )';
    EXEC sp_executesql @sql;
    
    SET @sql = N'
        BULK INSERT #UFsConCVU FROM ''' + @rutaArchUFs + ''' WITH (
            FIRSTROW = 2, FIELDTERMINATOR = ''|'', ROWTERMINATOR = ''\n'', 
            CODEPAGE = ''65001'', MAXERRORS = 1000
        )';
    EXEC sp_executesql @sql;

    -- 4. Limpiar datos temporales
    PRINT '4. Limpiando datos temporales...';
    DELETE FROM #personasTemp WHERE LTRIM(RTRIM(ISNULL(dni, ''))) = '';
    DELETE FROM #UFsConCVU WHERE LTRIM(RTRIM(ISNULL(CVU_CBU, ''))) = '';

    DECLARE @countTemp INT;
    SELECT @countTemp = COUNT(*) FROM #personasTemp;
    PRINT 'Personas en temporal: ' + CAST(@countTemp AS VARCHAR);

    -- 5. DEBUG DETALLADO
    PRINT '5. === DEBUG DETALLADO ===';
    
    -- Ver el primer DNI que intentará insertar
    DECLARE @primerDNI VARCHAR(10);
    SELECT TOP 1 @primerDNI = LTRIM(RTRIM(dni)) FROM #personasTemp;
    PRINT 'Primer DNI a insertar: ' + ISNULL(@primerDNI, 'NULL');
    
    -- Verificar si existe en Persona
    DECLARE @existe INT = 0;
    SELECT @existe = COUNT(*) FROM consorcio.Persona WHERE DNI = @primerDNI;
    PRINT '¿Existe en tabla Persona? ' + CAST(@existe AS VARCHAR);
    
    -- Verificar la tabla Persona completa
    DECLARE @totalPersonas INT;
    SELECT @totalPersonas = COUNT(*) FROM consorcio.Persona;
    PRINT 'Total registros en Persona: ' + CAST(@totalPersonas AS VARCHAR);
    
    -- Mostrar todos los DNIs en Persona (si hay)
    IF @totalPersonas > 0
    BEGIN
        PRINT '=== DNIs EN PERSONA ===';
        SELECT DNI FROM consorcio.Persona;
    END

    -- 6. Si hay duplicados, SALIR
    IF @existe > 0
    BEGIN
        PRINT ' ERROR: Se encontró duplicado. Saliendo...';
        DROP TABLE #personasTemp;
        DROP TABLE #UFsConCVU;
        RETURN;
    END

    -- 7. Solo si NO hay duplicados, INSERTAR
    PRINT '6. Insertando personas...';
    
    INSERT INTO consorcio.Persona(DNI, Nombre, Apellido, Email, Telefono, CVU, IdUF)
    SELECT 
        LTRIM(RTRIM(p.dni)),
        LTRIM(RTRIM(p.nombre)),
        LTRIM(RTRIM(p.apellido)),
        LTRIM(RTRIM(p.email)),
        LTRIM(RTRIM(p.tel)),
        LTRIM(RTRIM(p.CVU_CBU)),
        uf.IdUF
    FROM #personasTemp p
    INNER JOIN #UFsConCVU u ON p.CVU_CBU = u.CVU_CBU
    INNER JOIN consorcio.Consorcio c ON c.NombreConsorcio = LTRIM(RTRIM(u.[Nombre del consorcio]))
    INNER JOIN consorcio.UnidadFuncional uf ON uf.Piso = LTRIM(RTRIM(u.piso)) 
                                          AND uf.Depto = LTRIM(RTRIM(u.departamento))
                                          AND uf.IdConsorcio = c.IdConsorcio;

    PRINT 'Personas insertadas: ' + CAST(@@ROWCOUNT AS VARCHAR);

    -- 8. Limpiar
    DROP TABLE #personasTemp;
    DROP TABLE #UFsConCVU;
    
    PRINT 'Importación completada';
END
GO

