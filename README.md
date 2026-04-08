# ECGv6 Diagnostics Core

Ferramenta unificada para diagnóstico, correção e monitoramento do ambiente **ECGv6 / BDE** (Borland Database Engine) em estações Windows.

Consolida em um único script PowerShell as funcionalidades anteriormente distribuídas em três utilitários distintos: *FieldKit* (correção automática), *ELCE Diagnostics* (monitoramento avançado com gráficos e análise de hipóteses) e *Get‑State* (coleta estática de informações).

---

## 🚀 Modos de Operação

| Modo | Descrição | Correções | Relatório |
|------|-----------|-----------|-----------|
| **Fix** | Corrige `NETDIR` (HKLM/HKCU), `IDAPI32.CFG` e variável `HW_CAMINHO_DB` | ✅ Sim | HTML + JSON |
| **Auto** | Diagnóstico completo sem alterações | ❌ Não | HTML + JSON |
| **Monitor** | Monitoramento prolongado (10 min) com gráfico e análise de hipóteses | ❌ Não | HTML + JSON |
| **Compare** | Compara dois laudos JSON e indica convergência | ❌ Não | HTML (tabela) |
| **Rollback** | Restaura backup `.reg` do BDE gerado pelo modo Fix | ✅ Sim | ❌ |
| **CollectStatic** | Coleta estática do sistema (registro, variáveis, compartilhamentos) | ❌ Não | JSON |

---

## 📦 O que a ferramenta faz

- ✅ **Corrige automaticamente** as três chaves do registro do BDE (`HKLM`, `HKLM\WOW6432Node`, `HKCU`) com o `NETDIR` correto.
- ✅ **Ajusta o arquivo `IDAPI32.CFG`** (substitui caminho local pelo UNC desejado e cria backup `.bak`).
- ✅ **Gera arquivo de rollback** (`BDE_Rollback.reg`) para restaurar o estado anterior.
- ✅ **Define a variável `HW_CAMINHO_DB`** nos escopos de processo, usuário e máquina (opcional).
- ✅ **Coleta timeline** com métricas de CPU, locks, disponibilidade de caminhos e estatísticas SMB.
- ✅ **Gera relatório HTML** com gráfico Canvas, análise de hipóteses, scores de severidade, evidências e recomendações práticas.
- ✅ **Exporta JSON estruturado** para integração com outras ferramentas.
- ✅ **Compara duas estações** para validar convergência de configuração.
- ✅ **Coleta informações estáticas** do sistema (registro, compartilhamentos, variáveis de ambiente).

---

## 🧠 Análise Inteligente

A ferramenta **interpreta os sinais** e produz um diagnóstico acionável:

- **Hipótese principal** (LOCAL, SHARE, LOCK, SOFTWARE ou OK)
- **Hipóteses secundárias** com pontuação
- **Score de severidade** (0–100) e **pressão da rodada** (Estável / Atenção / Pressionado)
- **Evidências, contrapontos, descartes e pontos inconclusivos**
- **Ação recomendada** e **leitura operacional** (como o usuário percebe o problema)
- **Confiança do diagnóstico** (Baixa / Média / Alta)

---

## ⚙️ Personalização via arquivo `.ini`

Crie um arquivo `ECG_FieldKit.ini` na mesma pasta do script:

```ini
ExpectedDbPath=\\192.168.1.57\Database
ExpectedNetDir=\\192.168.1.57\Database\NetDir
ExpectedExePath=C:\HW\ECG\ECGV6.exe
SetMachineHwPath=true
OutDir=C:\ECG\FieldKit\out
StationRole=AUTO
StationAlias=VIEWER
MonitorMinutes=3
SampleIntervalSeconds=15
```

- `ExpectedDbPath` / `ExpectedNetDir` – caminhos oficiais do ambiente (UNC)
- `SetMachineHwPath` – define `HW_CAMINHO_DB` em nível de máquina (requer admin)
- `OutDir` – diretório base para relatórios
- `MonitorMinutes` / `SampleIntervalSeconds` – duração e frequência da coleta

Se o arquivo não existir, a ferramenta utiliza valores padrão internos.

---

## 📁 Estrutura de saída

```text
C:\ECG\FieldKit\out\
  ├── <RunId>\
  │    ├── ECG_Report.html          # relatório principal
  �"    ├── ECG_Report.json          # dados estruturados
  │    └── ECG_Fatal_Error.log      # (apenas em falha)
  ├── static\
  │    └── ECG_State_<HOST>_<timestamp>.json
  └── Compare_<timestamp>.html
```

---

## 🖉️ Requisitos

- **Windows PowerShell 5.1+** (Windows 10/11, Windows Server 2016+)
- Para **Fix** e **Rollback**: execução como **Administrador**

---

## 🧪 Como usar

1. **Baixe os arquivos** do pacote para uma pasta (ex.: `C:\ECG\FieldKit`):
   - `ECG_Diagnostics_Core.ps1`
   - `ECG_Diagnostics_Hub.bat`
   - `ECG_FieldKit.ini`
2. **Ajuste o `.ini`** com os caminhos do seu ambiente.
3. **Execute o menu** (`ECG_Diagnostics_Hub.bat`):
   - Para correção (Fix) ou rollback → execute como **Administrador**.
   - Para diagnóstico, monitoramento, comparação ou coleta estática → code executar como usuário comum.
4. **Escolha a opção desejada** no menu interativo.
5. **Analise o relatório HTML** que será aberto automaticamente (exceto nos modos Rollback e CollectStatic).

---

## 📌 Exemplo de chamada direta (linha de comando)

```powershell
.\ECG_Diagnostics_Core.ps1 -Mode Fix -ProfilePath .\ECG_FieldKit.ini -OpenReport
```

```powershell
.\ECG_Diagnostics_Core.ps1 -Mode Compare -ProfilePath .\ECG_FieldKit.ini -OpenReport
```

---

## 🛠️ Principais correções consolidadas (v5.2.1)

- ✅ Removida trilha assíncrona com `Start-Job/Stop-Job/Remove-Job` que reintroduzia falhas.
- ✅ Checagem de administrador corrigida com `WindowsBuiltInRole.Administrator`.
- ✅ Estatísticas numéricas reescritas com helpers próprios, evitando erro "Objeto de entrada não é numérico".
- ✅ Logs fatais persistidos em `ECG_Fatal_Error.log` com informações de diagnóstico.
- ✅ JSON e HTML gerados em UTF‑8 com BOM (compatível com Windows).
- ✅ Core publicado no repositório com header � versão operacional alinhados em `v5.2.1`.

---

## 🤕 Contribuição

Sugestões, relatos de problemas e melhorias são bem‑vindos. Abra uma *issue*.
ou envia um *pull request*.

---

## 📄 \icença

Este projeto é fornecido "como está", sem garantias. Use por sua conta e risco.
