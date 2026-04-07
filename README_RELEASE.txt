ECG Diagnostics Core v5.2.1 - pacote completo estável

Conteúdo do pacote:
- ECG_Diagnostics_Core.ps1
- ECG_Diagnostics_Hub.bat
- ECG_FieldKit.ini
- README_RELEASE.txt
- SHA256SUMS.txt

Correções consolidadas nesta release:
- removida a trilha assíncrona com Start-Job/Stop-Job/Remove-Job que vinha reintroduzindo falhas com parâmetro -Force
- checagem de admin corrigida com WindowsBuiltInRole.Administrator
- benchmark e estatísticas numéricas reescritos com helpers próprios, evitando erro "Objeto de entrada não é numérico"
- classificação de estação ampliada para cenários VIEWER via StationRole/StationAlias e nomes com CST/CON/VIEW
- métricas SMB deixam de mascarar falha de consulta ao marcar SmbQueryTimedOut quando a consulta quebra
- menu Compare agora aceita dois caminhos de laudo JSON ou fallback explícito para os 2 mais recentes do OutDir
- Hub valida presença do ECG_FieldKit.ini antes de iniciar
- logs fatais persistidos em ECG_Fatal_Error.log com ToolVersion, CoreScriptPath, ProfilePath e RunId
- JSON e HTML continuam sendo gerados em UTF-8 com BOM
- Hub limpo, sem eco de comandos e chamando sempre o core pelo caminho local da pasta

Implantação recomendada:
1. Apague os arquivos antigos da pasta C:\ECG\FieldKit.
2. Copie apenas os arquivos deste pacote para C:\ECG\FieldKit.
3. Ajuste o ECG_FieldKit.ini conforme o ambiente.
4. Execute o ECG_Diagnostics_Hub.bat.
5. Para Fix e Rollback, abra o Hub elevado (Executar como administrador).

Saídas esperadas:
- Auto / Fix / Monitor:
  C:\ECG\FieldKit\out\<RunId>\ECG_Report.html
  C:\ECG\FieldKit\out\<RunId>\ECG_Report.json
  C:\ECG\FieldKit\out\<RunId>\ECG_Fatal_Error.log (somente em falha)

- CollectStatic:
  C:\ECG\FieldKit\out\static\ECG_State_<HOST>_<TIMESTAMP>.json
  C:\ECG\FieldKit\out\static\ECG_Fatal_Error.log (somente em falha)

Observação honesta:
- a lógica e a sintaxe foram revisadas e os erros recorrentes conhecidos foram removidos desta base
- esta validação foi feita por inspeção estática e empacotamento consistente; não houve execução runtime real em Windows dentro deste ambiente Linux
- o hotfix v5.2.1 corrige riscos funcionais de classificação, compare e telemetria SMB, mas ainda pede validação controlada em Windows real antes de rollout amplo
