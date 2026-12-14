# blops_paralelo — scripts SQL

Banco do sistema paralelo (DW local) em `BLOPSSERVER\SQLLEGALFIN`.
Regras de negócio: `historico_databricks\LOGICA_DW_E_TAREFAS.md`. Contexto: `HANDOFF_CLAUDE_CODE.md`.

| Ordem | Script | Onde roda | O que faz |
|---|---|---|---|
| 1 | `01_criar_blops_paralelo.sql` | BLOPSSERVER\SQLLEGALFIN (master) | Cria o banco, os schemas e as tabelas de controle. Pode rodar de novo. |
| 2 | `02_gerar_ddl_bronze_no_azure.sql` | Azure SQL `blops-raspagem` e depois o banco de Leads (**só leitura**) | Gera os CREATE TABLE do bronze com a estrutura real |
| 3 | `03_bronze_tabelas.sql` (gerado no passo 2) | BLOPSSERVER\SQLLEGALFIN, banco `blops_paralelo` | Cria as 24 tabelas bronze |

Schemas: `bronze`, `entrada` (base da Auditoria + CPJ), `datajud`, `silver`, `gold`,
`comparacao` (tarefas do paralelo, não vão para os robôs), `controle`.

Nenhum script guarda senha. Acesso por autenticação do Windows.

Ocorrências que mudam o paralelo: `OCORRENCIAS.md` (na pasta acima).
