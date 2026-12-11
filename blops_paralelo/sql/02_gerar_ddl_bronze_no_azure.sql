/* =====================================================================
   02_gerar_ddl_bronze_no_azure.sql
   SÓ LEITURA. Gera os CREATE TABLE do schema bronze do blops_paralelo
   a partir da estrutura real das tabelas no Azure. Não cria, altera ou
   grava nada no Azure: é um SELECT em sys.* (catálogo).

   Rodar duas vezes no SSMS:
     a) Azure SQL blops-raspagem-us.database.windows.net, banco blops-raspagem
        -> 22 tabelas BLOPS_*
     b) banco de Leads (onde estão dbo.ProcessoDatajud e dbo.MovimentoDatajud)
        -> 2 tabelas
   Em cada uma: copiar a coluna "ddl" do resultado (selecionar a coluna,
   Ctrl+C) e colar num arquivo 03_bronze_tabelas.sql, que depois roda em
   BLOPSSERVER\SQLLEGALFIN, banco blops_paralelo.

   Regras do espelho:
   - mesmas colunas, tipos, tamanhos, collation e nulidade;
   - sem IDENTITY, DEFAULT, FK ou colunas calculadas (a carga grava os
     valores que vieram do Azure); rowversion/timestamp vira binary(8);
   - mesma chave primária (é a chave do MERGE incremental, o TABLE_PK).
   A coluna "chave_pk" serve para preencher controle.TabelaOrigem.ChavePK.
   ===================================================================== */

SET NOCOUNT ON;

DECLARE @schema_destino sysname = N'bronze';

DECLARE @tabelas TABLE (nome_origem sysname PRIMARY KEY);
INSERT @tabelas (nome_origem) VALUES
 (N'BLOPS_DadosRetDepJudBB'), (N'BLOPS_DadosRetDepJudContinuacaoBB'), (N'BLOPS_DadosRetLevDepJudCEF'),
 (N'BLOPS_DataveniaAndamentos'), (N'BLOPS_DataveniaArquivoLote'), (N'BLOPS_DataveniaCapa'),
 (N'BLOPS_DataveniaLake'), (N'BLOPS_DataveniaPartes'), (N'BLOPS_Guia_CEF_AgenciaOperacao'),
 (N'BLOPS_Guia_CEF_Cod_Identificador'), (N'BLOPS_Guia_CEF_Dados'), (N'BLOPS_Guia_CEF_Motivo_Deposito'),
 (N'BLOPS_PautaDados'), (N'BLOPS_RoboCadastroConsultaDepJudBB'), (N'BLOPS_RoboCadastroConsultaDepJudCEF'),
 (N'BLOPS_RoboCadastroContaDepEmContinuacao'), (N'BLOPS_RoboTarefaConsultaDepJudBB'),
 (N'BLOPS_RoboTarefaConsultaDepJudBB_hist'), (N'BLOPS_RoboTarefaConsultaLevDepJudCEF'),
 (N'BLOPS_RoboTarefaConsultaResgateDepJudBB_TED'), (N'BLOPS_RoboTarefaContaDepEmContinuacao'),
 (N'BLOPS_RoboTarefaPautaDados'),
 (N'ProcessoDatajud'), (N'MovimentoDatajud');

WITH alvo AS (
    SELECT t.object_id,
           SCHEMA_NAME(t.schema_id) AS schema_origem,
           t.name                   AS nome_origem,
           CASE WHEN t.name LIKE N'BLOPS[_]%' THEN STUFF(t.name, 1, 6, N'') ELSE t.name END AS nome_bronze
    FROM sys.tables t
    JOIN @tabelas x ON x.nome_origem = t.name
    WHERE t.schema_id = SCHEMA_ID(N'dbo')
),
cols AS (
    SELECT c.object_id, c.column_id,
           QUOTENAME(c.name) + N' ' +
           CASE
             WHEN TYPE_NAME(c.system_type_id) = N'timestamp' THEN N'binary(8)'
             WHEN TYPE_NAME(c.system_type_id) IN (N'varchar', N'char', N'varbinary', N'binary')
               THEN TYPE_NAME(c.system_type_id) + N'(' + CASE WHEN c.max_length = -1 THEN N'max' ELSE CAST(c.max_length AS nvarchar(10)) END + N')'
             WHEN TYPE_NAME(c.system_type_id) IN (N'nvarchar', N'nchar')
               THEN TYPE_NAME(c.system_type_id) + N'(' + CASE WHEN c.max_length = -1 THEN N'max' ELSE CAST(c.max_length / 2 AS nvarchar(10)) END + N')'
             WHEN TYPE_NAME(c.system_type_id) IN (N'decimal', N'numeric')
               THEN TYPE_NAME(c.system_type_id) + N'(' + CAST(c.precision AS nvarchar(5)) + N',' + CAST(c.scale AS nvarchar(5)) + N')'
             WHEN TYPE_NAME(c.system_type_id) IN (N'datetime2', N'time', N'datetimeoffset')
               THEN TYPE_NAME(c.system_type_id) + N'(' + CAST(c.scale AS nvarchar(5)) + N')'
             ELSE TYPE_NAME(c.system_type_id)
           END +
           CASE WHEN c.collation_name IS NOT NULL THEN N' COLLATE ' + c.collation_name ELSE N'' END +
           CASE WHEN c.is_nullable = 1 THEN N' NULL' ELSE N' NOT NULL' END AS def
    FROM sys.columns c
    JOIN alvo a ON a.object_id = c.object_id
),
pk AS (
    SELECT i.object_id,
           STRING_AGG(CAST(COL_NAME(ic.object_id, ic.column_id) AS nvarchar(max)), N',')
               WITHIN GROUP (ORDER BY ic.key_ordinal) AS chave,
           STRING_AGG(CAST(QUOTENAME(COL_NAME(ic.object_id, ic.column_id)) AS nvarchar(max)), N', ')
               WITHIN GROUP (ORDER BY ic.key_ordinal) AS chave_q
    FROM sys.indexes i
    JOIN sys.index_columns ic ON ic.object_id = i.object_id AND ic.index_id = i.index_id AND ic.key_ordinal > 0
    WHERE i.is_primary_key = 1
    GROUP BY i.object_id
)
SELECT a.nome_origem,
       a.nome_bronze,
       CASE WHEN ct.object_id IS NOT NULL THEN 'SIM' ELSE 'NAO' END AS change_tracking_ligado,
       pk.chave AS chave_pk,
       (SELECT SUM(p.rows) FROM sys.partitions p WHERE p.object_id = a.object_id AND p.index_id IN (0, 1)) AS linhas_aprox,
       N'IF OBJECT_ID(N''' + @schema_destino + N'.' + a.nome_bronze + N''', N''U'') IS NULL' + CHAR(13) + CHAR(10) +
       N'CREATE TABLE ' + QUOTENAME(@schema_destino) + N'.' + QUOTENAME(a.nome_bronze) + N' (' + CHAR(13) + CHAR(10) + N'    ' +
       (SELECT STRING_AGG(CAST(c.def AS nvarchar(max)), N',' + CHAR(13) + CHAR(10) + N'    ') WITHIN GROUP (ORDER BY c.column_id)
          FROM cols c WHERE c.object_id = a.object_id) +
       CASE WHEN pk.chave_q IS NOT NULL
            THEN N',' + CHAR(13) + CHAR(10) + N'    CONSTRAINT ' + QUOTENAME(N'PK_' + @schema_destino + N'_' + a.nome_bronze)
                 + N' PRIMARY KEY (' + pk.chave_q + N')'
            ELSE N'' END +
       CHAR(13) + CHAR(10) + N');' + CHAR(13) + CHAR(10) + N'GO' AS ddl
FROM alvo a
LEFT JOIN pk ON pk.object_id = a.object_id
LEFT JOIN sys.change_tracking_tables ct ON ct.object_id = a.object_id
ORDER BY a.nome_bronze;

-- Tabelas da lista que NÃO existem neste banco (no blops-raspagem devem
-- aparecer só ProcessoDatajud e MovimentoDatajud, que são do Leads, e
-- talvez BLOPS_DataveniaAndamentos, que falha no Databricks).
SELECT x.nome_origem AS nao_encontrada_neste_banco
FROM @tabelas x
WHERE NOT EXISTS (SELECT 1 FROM sys.tables t WHERE t.name = x.nome_origem AND t.schema_id = SCHEMA_ID(N'dbo'))
ORDER BY 1;
