# Release audit — 2026-04-08

## Objetivo

Registrar o estado de publicação do repositório e definir um critério operacional para próximas releases, evitando mistura de artefatos de versões diferentes no mesmo branch principal.

## Estado observado no repositório público

- `README.md` descreve o projeto e a release pública atual em linha **v5.2.1**.
- `ECG_Diagnostics_Core.ps1`, `ECG_Diagnostics_Hub.bat`, `ECG_FieldKit.ini` e `README_RELEASE.txt` também estão publicados na linha **v5.2.1**.
- Há evidência externa de uma revisão posterior **v5.2.4**, com foco em:
  - processo dominante em alta CPU
  - latência UNC por amostra
  - CPU do processo ECGV6
  - métricas opcionais de disco e rede
- Nesta sessão, o bundle completo e inequívoco da **v5.2.4** não ficou disponível de forma consistente para publicação atômica no repositório.

## Risco principal

Publicar arquivos soltos de versões diferentes no mesmo branch gera:

1. checksum sem credibilidade
2. troubleshooting inconsistente em campo
3. falso positivo de homologação
4. rollback confuso

## Regra de publicação recomendada

A próxima release só deve entrar em `main` quando os itens abaixo estiverem fechados em um único commit ou PR:

- `ECG_Diagnostics_Core.ps1`
- `ECG_Diagnostics_Hub.bat`
- `ECG_FieldKit.ini`
- `README_RELEASE.txt`
- `SHA256SUMS.txt`
- atualização documental correspondente

## Critério mínimo para release válida

- mesma versão declarada em todos os arquivos do pacote
- mesmo pacote usado para gerar `SHA256SUMS.txt`
- validação controlada em Windows real antes de rollout amplo
- publicação preferencial por tag/release com artefato fechado

## Próximo passo operacional recomendado

1. consolidar o pacote autoritativo da próxima versão
2. regenerar `SHA256SUMS.txt` a partir exatamente desse pacote
3. subir tudo em branch dedicada
4. abrir PR único
5. publicar tag e release asset do mesmo conteúdo aprovado

## Decisão desta auditoria

Até existir um bundle completo e consistente da próxima versão, o branch principal deve ser tratado como **baseline pública v5.2.1**.
