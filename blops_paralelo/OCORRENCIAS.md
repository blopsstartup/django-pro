# Ocorrências que afetam o paralelo

## 14/12/2026 — BB comprovante semanal não criou tarefas

- Job `criar_tarefa_bb_comprovante_semanal` (segunda 06h19, `TP_REGISTRO = S`) falhou.
- Causa (verificada pela sessão "Painel Legal Finance - V02" no Databricks, só leitura):
  em 11/12/2026, 17h00–17h06, Marlon Westphol recriou a partir do Git todas as pastas
  de `Repos/develop` e `Repos/Prod`. A tabela `Repos/develop/blops_gold_Raspagem/Carga/BB_COMPROVANTE_PJ`
  ficava dentro da pasta do código e não estava no Git; sumiu. Não foi achada no workspace,
  em `Repos/Prod`, nas pastas do Kenzo nem na Lixeira do Everaldo.
- Não verificado: Lixeira do Marlon e eventual cópia no Data Lake.
- Às 17h06 de 11/12 o Marlon criou `(Clone) criar_tarefa_bb_comprovante`.
- Só o semanal usa essa lista extra; o mensal não é afetado.
- Detalhes no servidor: `docs/08_dw_databricks.md` (sessão V02).

### Consequência para o blops_paralelo
- A lista extra do BB semanal vira **entrada própria** do paralelo
  (`entrada.BB_COMPROVANTE_PJ`), guardada no banco, fora de pasta de código.
- Estrutura a definir quando a lista for recuperada (ou refeita pelo Everaldo).
- Enquanto não existir, o paralelo do BB semanal fica pendente: rodar sem a lista
  muda a regra e depende de decisão do Everaldo.
- Lição geral: nenhum dado de carga (base da Auditoria, CPJ, listas avulsas) fica junto do código.
