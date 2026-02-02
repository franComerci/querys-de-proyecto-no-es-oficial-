


create or alter function hashArchivo(@rutaArch nvarchar(255))
returns varchar(64) as 
    begin
        declare @hash varchar(64);
        declare @nombArch nvarchar(255) = right(@rutaArch, charindex('\', reverse(@rutaArch)) - 1);
        set @nombArch = right(@rutaArch, CHARINDEX('\', reverse(@rutaArch)) - 1);
        set @hash = CONVERT(varchar(64), hashbytes('SHA2_256', @nombArch), 2);
        return @hash;
    end
    go


if OBJECT_ID('ArchivosProcesados','U') IS NULL
begin
    create table ArchivosProcesados (
        IdArchivo int identity(1,1) primary key,
        HashArchivo varchar(64) NOT NULL,
    );
    
end
go|

create or alter procedure sp_guardarhashsinduplicados
    @rutaarch nvarchar(255)
as
begin
    declare @hash varchar(64);
    declare @nombrearchivo nvarchar(255);
    declare @existe bit = 0;
    
    -- calcular hash
    set @hash = dbo.hasharchivo(@rutaarch);
    set @nombrearchivo = right(@rutaarch, charindex('\', reverse(@rutaarch)) - 1);
    
    -- verificar si el hash ya existe
    select @existe = count(1) 
    from archivosprocesados 
    where hasharchivo = @hash;
    
    if @existe = 0
    begin
        -- insertar nuevo registro
        insert into archivosprocesados (hasharchivo, nombrearchivo, rutacompleta)
        values (@hash, @nombrearchivo, @rutaarch);
        
        print 'nuevo hash guardado: ' + @hash + ' - archivo: ' + @nombrearchivo;
    end
    else
    begin
        print 'hash ya existe en tabla: ' + @hash + ' - archivo: ' + @nombrearchivo;
    end
end
go