/* =====================================================================
   01_criar_blops_paralelo.sql
   Cria o banco do sistema paralelo (DW local) na instância
   BLOPSSERVER\SQLLEGALFIN (SQL Server 2025 Express Advanced, 50 GB/banco).

   Como rodar: SSMS conectado em BLOPSSERVER\SQLLEGALFIN, banco master,
   F5 no script inteiro. Pode rodar de novo sem problema: só cria o que
   ainda não existe e não apaga nada.

   NÃO rodar em BLOPSSERVER\SQLBLOPSSERVER (blops-raspagem local da Central)
   nem no Azure.

   Sem senhas neste script. Acesso por autenticação do Windows.
   ===================================================================== */

SET NOCOUNT ON;
GO

-- Trava de segurança: se não for a instância SQLLEGALFIN, nada abaixo executa.
IF ISNULL(CAST(SERVERPROPERTY('InstanceName') AS nvarchar(128)), N'') <> N'SQLLEGALFIN'
BEGIN
    RAISERROR(N'Instância errada: %s. Conecte em BLOPSSERVER\SQLLEGALFIN. Nada foi executado.', 16, 1, @@SERVERNAME);
    SET NOEXEC ON;
END
GO

/* ---------------------------------------------------------------------
   1. Banco
   Collation igual à padrão do Azure SQL (SQL_Latin1_General_CP1_CI_AS),
   para os textos compararem do mesmo jeito que em produção.
   Arquivos vão para as pastas padrão da instância.
   --------------------------------------------------------------------- */
IF DB_ID(N'blops_paralelo') IS NULL
BEGIN
    CREATE DATABASE [blops_paralelo] COLLATE SQL_Latin1_General_CP1_CI_AS;
    PRINT N'Banco blops_paralelo criado.';
END
ELSE
    PRINT N'Banco blops_paralelo já existia.';
GO

ALTER DATABASE [blops_paralelo] SET RECOVERY SIMPLE;          -- recarga diária, sem backup de log
ALTER DATABASE [blops_paralelo] SET AUTO_CLOSE OFF;           -- Express às vezes liga por padrão
ALTER DATABASE [blops_paralelo] SET AUTO_SHRINK OFF;
ALTER DATABASE [blops_paralelo] SET PAGE_VERIFY CHECKSUM;
GO
-- Igual ao padrão do Azure SQL: leitura do Painel não trava a carga.
ALTER DATABASE [blops_paralelo] SET READ_COMMITTED_SNAPSHOT ON WITH ROLLBACK IMMEDIATE;
GO

-- Crescimento em MB (evita crescimento em % em banco grande).
DECLARE @sql nvarchar(max) = N'';
SELECT @sql += N'ALTER DATABASE [blops_paralelo] MODIFY FILE (NAME = N''' + name + N''', FILEGROWTH = '
             + CASE type WHEN 0 THEN N'256MB' ELSE N'128MB' END + N');' + CHAR(10)
FROM sys.master_files
WHERE database_id = DB_ID(N'blops_paralelo') AND type IN (0, 1);
EXEC (@sql);
GO

USE [blops_paralelo];
GO

/* ---------------------------------------------------------------------
   2. Schemas (camadas)
   bronze     cópia das 24 tabelas (22 do blops-raspagem + 2 do banco de Leads)
   entrada    base da Auditoria (criada pelo Everaldo) e CPJ
   datajud    fila e retorno da API pública do DataJud
   silver     resumos por conta/processo
   gold       DW_Auditoria_Financeira
   comparacao tarefas geradas pelo paralelo (NÃO vão para os robôs)
   controle   log das execuções, versões do Change Tracking, cadastro das tabelas
   --------------------------------------------------------------------- */
DECLARE @s sysname;
DECLARE c CURSOR LOCAL FAST_FORWARD FOR
    SELECT v FROM (VALUES (N'bronze'),(N'entrada'),(N'datajud'),(N'silver'),
                          (N'gold'),(N'comparacao'),(N'controle')) x(v);
OPEN c; FETCH NEXT FROM c INTO @s;
WHILE @@FETCH_STATUS = 0
BEGIN
    IF SCHEMA_ID(@s) IS NULL
    BEGIN
        EXEC (N'CREATE SCHEMA ' + @s + N' AUTHORIZATION dbo;');
        PRINT N'Schema ' + @s + N' criado.';
    END
    FETCH NEXT FROM c INTO @s;
END
CLOSE c; DEALLOCATE c;
GO

/* ---------------------------------------------------------------------
   3. controle.TabelaOrigem — o que o bronze copia e como
   Mesmas 24 tabelas e mesmo modo de carga do bronze_raspagem do Databricks
   (LOGICA_DW_E_TAREFAS.md, seção 1).
   ChavePK das tabelas incrementais: preencher com a PK que o script 02
   mostrar (coluna chave_pk), equivalente ao TABLE_PK do Databricks.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'controle.TabelaOrigem', N'U') IS NULL
CREATE TABLE controle.TabelaOrigem (
    NomeBronze      sysname       NOT NULL CONSTRAINT PK_controle_TabelaOrigem PRIMARY KEY,
    Origem          varchar(20)   NOT NULL CONSTRAINT CK_TabelaOrigem_Origem CHECK (Origem IN ('raspagem','leads')),
    NomeOrigem      sysname       NOT NULL,   -- nome da tabela no Azure
    ModoCarga       varchar(20)   NOT NULL CONSTRAINT CK_TabelaOrigem_Modo CHECK (ModoCarga IN ('COMPLETA','INCREMENTAL_CT')),
    ChavePK         nvarchar(400) NULL,       -- colunas da chave, separadas por vírgula
    Ativa           bit           NOT NULL CONSTRAINT DF_TabelaOrigem_Ativa DEFAULT (1),
    Observacao      nvarchar(400) NULL
);
GO

MERGE controle.TabelaOrigem AS d
USING (VALUES
 (N'DadosRetDepJudBB',                     'raspagem', N'BLOPS_DadosRetDepJudBB',                     'COMPLETA',       NULL,  NULL),
 (N'DadosRetDepJudContinuacaoBB',          'raspagem', N'BLOPS_DadosRetDepJudContinuacaoBB',          'COMPLETA',       NULL,  NULL),
 (N'DadosRetLevDepJudCEF',                 'raspagem', N'BLOPS_DadosRetLevDepJudCEF',                 'COMPLETA',       NULL,  NULL),
 (N'DataveniaAndamentos',                  'raspagem', N'BLOPS_DataveniaAndamentos',                  'INCREMENTAL_CT', NULL,  N'No Databricks falha todo dia (Invalid object name). Mantida para espelhar; o erro só vai para o log.'),
 (N'DataveniaArquivoLote',                 'raspagem', N'BLOPS_DataveniaArquivoLote',                 'COMPLETA',       NULL,  NULL),
 (N'DataveniaCapa',                        'raspagem', N'BLOPS_DataveniaCapa',                        'COMPLETA',       NULL,  NULL),
 (N'DataveniaLake',                        'raspagem', N'BLOPS_DataveniaLake',                        'INCREMENTAL_CT', NULL,  NULL),
 (N'DataveniaPartes',                      'raspagem', N'BLOPS_DataveniaPartes',                      'COMPLETA',       NULL,  NULL),
 (N'Guia_CEF_AgenciaOperacao',             'raspagem', N'BLOPS_Guia_CEF_AgenciaOperacao',             'COMPLETA',       NULL,  NULL),
 (N'Guia_CEF_Cod_Identificador',           'raspagem', N'BLOPS_Guia_CEF_Cod_Identificador',           'INCREMENTAL_CT', NULL,  NULL),
 (N'Guia_CEF_Dados',                       'raspagem', N'BLOPS_Guia_CEF_Dados',                       'COMPLETA',       NULL,  NULL),
 (N'Guia_CEF_Motivo_Deposito',             'raspagem', N'BLOPS_Guia_CEF_Motivo_Deposito',             'COMPLETA',       NULL,  NULL),
 (N'PautaDados',                           'raspagem', N'BLOPS_PautaDados',                           'COMPLETA',       NULL,  NULL),
 (N'RoboCadastroConsultaDepJudBB',         'raspagem', N'BLOPS_RoboCadastroConsultaDepJudBB',         'COMPLETA',       NULL,  NULL),
 (N'RoboCadastroConsultaDepJudCEF',        'raspagem', N'BLOPS_RoboCadastroConsultaDepJudCEF',        'COMPLETA',       NULL,  NULL),
 (N'RoboCadastroContaDepEmContinuacao',    'raspagem', N'BLOPS_RoboCadastroContaDepEmContinuacao',    'COMPLETA',       NULL,  NULL),
 (N'RoboTarefaConsultaDepJudBB',           'raspagem', N'BLOPS_RoboTarefaConsultaDepJudBB',           'COMPLETA',       NULL,  NULL),
 (N'RoboTarefaConsultaDepJudBB_hist',      'raspagem', N'BLOPS_RoboTarefaConsultaDepJudBB_hist',      'INCREMENTAL_CT', NULL,  NULL),
 (N'RoboTarefaConsultaLevDepJudCEF',       'raspagem', N'BLOPS_RoboTarefaConsultaLevDepJudCEF',       'COMPLETA',       NULL,  NULL),
 (N'RoboTarefaConsultaResgateDepJudBB_TED','raspagem', N'BLOPS_RoboTarefaConsultaResgateDepJudBB_TED','COMPLETA',       NULL,  NULL),
 (N'RoboTarefaContaDepEmContinuacao',      'raspagem', N'BLOPS_RoboTarefaContaDepEmContinuacao',      'COMPLETA',       NULL,  NULL),
 (N'RoboTarefaPautaDados',                 'raspagem', N'BLOPS_RoboTarefaPautaDados',                 'COMPLETA',       NULL,  NULL),
 (N'ProcessoDatajud',                      'leads',    N'ProcessoDatajud',                            'INCREMENTAL_CT', N'Id', N'Banco de Leads (dbo).'),
 (N'MovimentoDatajud',                     'leads',    N'MovimentoDatajud',                           'INCREMENTAL_CT', N'Id', N'Banco de Leads (dbo).')
) AS o (NomeBronze, Origem, NomeOrigem, ModoCarga, ChavePK, Observacao)
ON d.NomeBronze = o.NomeBronze
WHEN NOT MATCHED THEN
    INSERT (NomeBronze, Origem, NomeOrigem, ModoCarga, ChavePK, Observacao)
    VALUES (o.NomeBronze, o.Origem, o.NomeOrigem, o.ModoCarga, o.ChavePK, o.Observacao);
GO

/* ---------------------------------------------------------------------
   4. controle.ChangeTracking — última versão lida (SYNC_ID do Databricks)
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'controle.ChangeTracking', N'U') IS NULL
CREATE TABLE controle.ChangeTracking (
    NomeBronze      sysname      NOT NULL CONSTRAINT PK_controle_ChangeTracking PRIMARY KEY
                                 CONSTRAINT FK_ChangeTracking_TabelaOrigem REFERENCES controle.TabelaOrigem (NomeBronze),
    UltimaVersao    bigint       NOT NULL,   -- CHANGE_TRACKING_CURRENT_VERSION() lido na última carga
    AtualizadoEm    datetime2(0) NOT NULL CONSTRAINT DF_ChangeTracking_Atualizado DEFAULT (SYSDATETIME())
);
GO

/* ---------------------------------------------------------------------
   5. controle.Execucao — log de cada etapa (substitui o histórico dos jobs)
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'controle.Execucao', N'U') IS NULL
CREATE TABLE controle.Execucao (
    ExecucaoID      bigint IDENTITY(1,1) NOT NULL CONSTRAINT PK_controle_Execucao PRIMARY KEY,
    Processo        varchar(100)   NOT NULL,   -- ex.: bronze, silver, gold, datajud, criar_tarefa_cef_levantamento
    Etapa           varchar(200)   NULL,       -- ex.: nome da tabela
    Inicio          datetime2(0)   NOT NULL CONSTRAINT DF_Execucao_Inicio DEFAULT (SYSDATETIME()),
    Fim             datetime2(0)   NULL,
    Status          varchar(15)    NOT NULL CONSTRAINT DF_Execucao_Status DEFAULT ('EXECUTANDO')
                                   CONSTRAINT CK_Execucao_Status CHECK (Status IN ('EXECUTANDO','OK','ERRO')),
    Linhas          bigint         NULL,
    Mensagem        nvarchar(max)  NULL,
    Maquina         nvarchar(128)  NOT NULL CONSTRAINT DF_Execucao_Maquina DEFAULT (HOST_NAME()),
    Usuario         nvarchar(128)  NOT NULL CONSTRAINT DF_Execucao_Usuario DEFAULT (SUSER_SNAME())
);
GO
IF NOT EXISTS (SELECT 1 FROM sys.indexes WHERE name = N'IX_Execucao_Processo_Inicio')
    CREATE INDEX IX_Execucao_Processo_Inicio ON controle.Execucao (Processo, Inicio DESC) INCLUDE (Status);
GO

/* ---------------------------------------------------------------------
   6. datajud.FilaProcessos — equivalente a datajud/carga/Processos
   (LOGICA_DW_E_TAREFAS.md, seção 7.1). Carga inicial a partir da fila do
   Databricks/Synapse fica para a etapa 4.
   --------------------------------------------------------------------- */
IF OBJECT_ID(N'datajud.FilaProcessos', N'U') IS NULL
CREATE TABLE datajud.FilaProcessos (
    numeroProcesso  varchar(25)  NOT NULL CONSTRAINT PK_datajud_FilaProcessos PRIMARY KEY,  -- CNJ formatado, 25 caracteres
    hasData         bit          NULL,      -- encontrado na API na última consulta
    lastUpdate      date         NULL,      -- data da última consulta (vira Data_Consulta_Datajud no DW)
    Origem          nvarchar(200) NULL,     -- 'DW' ou nome da lista avulsa
    IncluidoEm      datetime2(0) NOT NULL CONSTRAINT DF_FilaProcessos_Incluido DEFAULT (SYSDATETIME())
);
GO

/* ---------------------------------------------------------------------
   7. Acesso da conta que vai rodar as cargas pelo Agendador de Tarefas
   (Express não tem SQL Agent). Autenticação do Windows, sem senha.
   Descomente e troque <CONTA> pela conta do Windows da tarefa agendada.
   --------------------------------------------------------------------- */
/*
USE [master];
IF SUSER_ID(N'BLOPSSERVER\<CONTA>') IS NULL
    CREATE LOGIN [BLOPSSERVER\<CONTA>] FROM WINDOWS WITH DEFAULT_DATABASE = [blops_paralelo];
USE [blops_paralelo];
IF USER_ID(N'BLOPSSERVER\<CONTA>') IS NULL
    CREATE USER [BLOPSSERVER\<CONTA>] FOR LOGIN [BLOPSSERVER\<CONTA>];
ALTER ROLE db_owner ADD MEMBER [BLOPSSERVER\<CONTA>];   -- a carga cria/recria tabelas
*/
GO

/* ---------------------------------------------------------------------
   8. Conferência
   --------------------------------------------------------------------- */
USE [blops_paralelo];
SELECT DB_NAME() AS banco,
       DATABASEPROPERTYEX(DB_NAME(), 'Collation') AS collation,
       DATABASEPROPERTYEX(DB_NAME(), 'Recovery')  AS recovery,
       (SELECT is_read_committed_snapshot_on FROM sys.databases WHERE name = DB_NAME()) AS rcsi,
       (SELECT compatibility_level FROM sys.databases WHERE name = DB_NAME()) AS compat;
SELECT name AS schema_criado FROM sys.schemas
WHERE name IN (N'bronze',N'entrada',N'datajud',N'silver',N'gold',N'comparacao',N'controle') ORDER BY name;
SELECT Origem, ModoCarga, COUNT(*) AS tabelas FROM controle.TabelaOrigem GROUP BY Origem, ModoCarga ORDER BY 1, 2;
GO
SET NOEXEC OFF;
GO
