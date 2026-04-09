# Publishing checklist

## Antes do PR

- fechar a versão final do `ECG_Diagnostics_Core.ps1`
- fechar a versão final do `ECG_Diagnostics_Hub.bat`
- fechar a versão final do `ECG_FieldKit.ini`
- revisar `README_RELEASE.txt`
- regenerar `SHA256SUMS.txt` a partir do pacote final
- validar em Windows real

## No PR

- subir todos os artefatos do pacote na mesma branch
- evitar commit parcial de arquivo avulso
- deixar explícita a versão alvo no título e no corpo do PR
- anexar observação honesta sobre tipo de validação feita

## Antes do merge

- confirmar que o pacote publicado e o manifesto de hash nasceram da mesma pasta
- confirmar que não há mistura de arquivos de versões diferentes
- confirmar que o branch principal continuará reproduzindo exatamente o pacote aprovado

## Depois do merge

- criar tag da versão
- publicar release asset fechado
- usar o asset como fonte de distribuição para homologação e rollout
