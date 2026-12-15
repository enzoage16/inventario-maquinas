# Inventário de Máquinas Windows

Script em **PowerShell** que coleta as informações de um computador Windows, verifica a saúde da máquina e gera um **relatório HTML** pronto para consulta.

Foi pensado para o dia a dia de suporte e infraestrutura de TI: em vez de abrir várias telas do Windows para descobrir o hardware, o espaço em disco ou se o antivírus está ligado, basta rodar um comando.

![Relatório gerado](docs/relatorio.png)

## O que ele coleta

| Categoria | Informações |
|---|---|
| Sistema | Nome da máquina, usuário logado, versão do Windows, arquitetura, tempo ligado |
| Hardware | Fabricante, modelo, número de série, processador, memória RAM, placa de vídeo |
| Discos | Espaço total, livre e porcentagem de uso de cada unidade |
| Segurança | Antivírus instalado (ativo/atualizado) e data da última atualização do Windows |
| Software | Lista de todos os programas instalados, com busca no relatório |

## Alertas de saúde

O relatório mostra no topo um resumo com o estado da máquina:

| Verificação | Aviso | Crítico |
|---|---|---|
| Uso de disco | ≥ 80% | ≥ 90% |
| Uso de memória RAM | ≥ 85% | - |
| Dias sem atualização do Windows | - | > 45 dias |
| Antivírus | definições desatualizadas | ausente ou desativado |
| Dias sem reiniciar | > 14 dias | - |

Os limites podem ser alterados na variável `$Limites`, no início do script.

## Como usar

Abra o PowerShell na pasta do projeto e execute:

```powershell
# Gera o relatório e abre no navegador
powershell -ExecutionPolicy Bypass -File .\Inventario.ps1 -Abrir

# Salva o relatório em outra pasta
powershell -ExecutionPolicy Bypass -File .\Inventario.ps1 -OutputPath C:\Relatorios
```

O arquivo é salvo como `relatorios\inventario-<NOME-DA-MAQUINA>-<data>.html`.

Quer só ver como fica? Use `-Demo` para gerar um relatório com dados fictícios:

```powershell
powershell -ExecutionPolicy Bypass -File .\Inventario.ps1 -Demo -Abrir
```

**Requisitos:** Windows 10/11 com Windows PowerShell 5.1 (já vem instalado). Não precisa de nenhuma instalação extra.

## Como funciona

- **CIM/WMI** (`Get-CimInstance`): consulta hardware, sistema e discos (`Win32_ComputerSystem`, `Win32_OperatingSystem`, `Win32_Processor`, `Win32_LogicalDisk`...).
- **Registro do Windows**: os programas instalados são lidos das chaves `Uninstall` (64 bits, 32 bits e do usuário).
- **Security Center** (`root/SecurityCenter2`): informa o antivírus e decodifica o campo `productState` para saber se ele está ativo e atualizado.
- **Get-HotFix**: encontra a data da última atualização instalada.
- O HTML é gerado pelo próprio script, sem dependências, e todo texto vindo da máquina é escapado com `HtmlEncode` para não quebrar a página.

## O que aprendi

- Consultar informações do sistema com CIM/WMI e onde o Windows guarda os programas instalados.
- Organizar um script em funções pequenas (coleta → verificação → relatório).
- Particularidades do Windows PowerShell 5.1, como a codificação do arquivo (UTF-8 com BOM para os acentos funcionarem).

## Próximos passos

- [ ] Exportar também em CSV para juntar várias máquinas em uma planilha ou no Power BI
- [ ] Coletar máquinas remotas da rede (`-ComputerName`)
- [ ] Informações de rede (IP, MAC, gateway, DNS)
