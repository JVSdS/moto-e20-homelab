# Homelab no Moto E20 — DevSecOps na prática

Projeto de laboratório pessoal para aplicar, na prática, conceitos de infraestrutura e segurança estudados no roadmap de DevSecOps.

A ideia central: transformar um celular Android sem uso (Moto E20) num nó Linux remoto, e usar esse ambiente para praticar hands-on os mesmos princípios vistos em teoria — privilégio mínimo, autenticação segura, camadas de segurança, observabilidade e outras coisas vistas durante meu aprendizado.

## Status atual

- [x] Ambiente Linux funcional no celular (Termux + proot-distro)
- [x] Usuário não-root dedicado, sem privilégios desnecessários
- [x] Acesso remoto via SSH com autenticação por chave (sem senha)
- [x] Hardening do SSH (sem login root, sem senha, MaxAuthTries)
- [x] fail2ban configurado (detecção funcional; bloqueio automático limitado pelo ambiente — ver seção abaixo)
- [x] Aplicação de exemplo (FastAPI) rodando como serviço persistente
- [x] Watchdog via cron (auto-recuperação se a aplicação cair)
- [x] Dashboard web com métricas do sistema (RAM, armazenamento e bateria; CPU indisponível — ver seção abaixo)
- [x] Autenticação HTTP Basic Auth protegendo API e dashboard
- [x] Bateria real integrada ao dashboard via ponte Termux:API
- [x] Inicialização centralizada e idempotente dos serviços
- [x] Save Manager (v1): sincronização de saves de PPSSPP e My OldBoy! via SFTP chrooted
- [x] Automação da sincronização de saves via cron, com chave dedicada e defesa em profundidade
- [x] Boot automático dos serviços via Termux:Boot (resolvido com sessão persistente do proot — ver [seção](#boot-automático-resolvido-sessão-persistente-do-proot))
- [x] Limpeza técnica: locale, lock órfão do fail2ban, e correção de bug real de duplicação de SSH

## Índice

- [Arquitetura](#arquitetura)
- [Por que Debian, e não Arch ou Ubuntu](#por-que-debian-e-não-arch-ou-ubuntu)
- [Decisões de segurança](#decisões-de-segurança-tomadas-até-aqui)
- [Problemas encontrados e soluções](#problemas-encontrados-e-soluções)
- [Fail2ban](#fail2ban-detecção-funciona-bloqueio-automático-não-nesse-ambiente)
- [Investigação: root real](#investigação-tentativa-de-obter-root-real-bootloader-unlock)
- [FastAPI](#aplicação-de-exemplo-fastapi-como-serviço-persistente)
- [Watchdog](#watchdog-auto-recuperação-via-cron)
- [Dashboard e limitação de CPU](#dashboard-web-e-a-limitação-de-leitura-de-cpu)
- [Autenticação](#autenticação-protegendo-a-api-e-o-dashboard)
- [Bateria](#bateria-real-via-ponte-termuxapi)
- [Inicialização](#script-de-inicialização-único-e-idempotente)
- [Save Manager e as limitações de isolamento de UID no proot](#save-manager-e-as-limitações-de-isolamento-de-uid-no-proot)
- [Automação do Save Manager](#automação-do-save-manager-chave-dedicada-e-agendamento)
- [Investigação: Termux:Boot e daemons](#investigação-sshd-não-permanece-ativo-após-o-boot-via-termuxboot)
- [Limpeza técnica e bug de duplicação SSH](#limpeza-técnica-e-um-bug-real-descoberto-no-processo)
- [Boot automático resolvido](#boot-automático-resolvido-sessão-persistente-do-proot)

## Arquitetura

```
[PC] --SSH (chave ed25519, porta 8022)--> [Moto E20]
                                              └── Termux
                                                    └── proot-distro
                                                          └── Debian (armhf)
                                                                └── usuário `devops` (não-root)
```

## Por que Debian, e não Arch ou Ubuntu

O hardware usa arquitetura ARMv8, mas o Android expõe apenas um userspace 32-bit compatível com ARMv7, sem suporte a `arm64-v8a` — confirmado via:

```bash
uname -m              # armv8l (userspace 32 bits)
getprop ro.product.cpu.abilist   # armeabi-v7a,armeabi (sem arm64-v8a)
```

O Arch Linux ARM descontinuou suporte a armv7 (32 bits), então não roda nesse aparelho. O Debian ainda mantém suporte oficial a `armhf`, e é uma escolha por ser uma das distros mais usadas em servidores e VPS de verdade.

## Decisões de segurança tomadas até aqui

| Decisão | Motivo |
|---|---|
| Usuário `devops` dedicado, sem rodar tudo como root | Least privilege — mesmo princípio de papéis personalizados do IAM |
| Autenticação SSH por chave (ed25519), não por senha | Elimina autenticação por senha e reduz a superfície para ataques de força bruta; a chave privada permanece protegida por passphrase |
| Chave privada protegida por passphrase | Mesmo se o arquivo da chave vazar, ainda é necessária a senha para usá-la |
| SSH na porta 8022, não 22 | O `sshd` dentro do proot não consegue fazer bind na porta privilegiada 22 nesse ambiente; 8022 é usada como alternativa |

## Problemas encontrados e soluções

Principais problemas encontrados durante a montagem inicial (os mais relevantes são detalhados nas seções específicas abaixo):

- **`proot-distro install archlinux` falhou** com erro de arquitetura → resolvido trocando para Debian (ver seção acima).
- **`sshd` não conseguia abrir a porta 22** (`Permission denied`) → nesse ambiente, o `sshd` dentro do proot não consegue fazer bind na porta privilegiada; resolvido mudando para a porta 8022 em `/etc/ssh/sshd_config`.
- **`ssh-copy-id` falhou com aviso de host key alterada** → esperado, pois o servidor SSH mudou (do nativo do Termux para o do Debian); resolvido com `ssh-keygen -R`.

## Fail2ban: detecção funciona, bloqueio automático não (nesse ambiente)

Depois do SSH hardening, tentei configurar `fail2ban` para banir automaticamente IPs com tentativas repetidas de login falho. O processo envolveu resolver várias camadas de limitação do ambiente proot:

- **UFW/iptables não funciona no proot**: falha com `Couldn't determine iptables version`, porque o proot não fornece acesso privilegiado ao subsistema de rede do kernel Android (esse kernel é o do Android, fora do alcance do container simulado).
- **rsyslog não escrevia `/var/log/auth.log`** por padrão nessa imagem mínima (faltava `/etc/rsyslog.d/50-default.conf`). Mesmo depois de criar a regra manualmente, o log continuou vazio — provável limitação do socket `/dev/log` dentro do proot.
- **Solução**: fazer o próprio `sshd` escrever logs direto em arquivo, contornando o syslog inteiro (`sshd -E /var/log/auth.log`).
- **Filtro padrão do fail2ban (incluindo modo `aggressive`) não reconhecia** o formato de mensagem `Connection closed by authenticating user ... [preauth]`, gerado nas versões mais recentes do OpenSSH. Resolvido escrevendo um filtro customizado (`/etc/fail2ban/filter.d/sshd-custom.conf`), validado com `fail2ban-regex` antes de aplicar.
- **Resultado parcial**: o fail2ban passou a **detectar** corretamente as tentativas de força bruta (`Currently banned: 1` aparece no status). Porém, a ação de ban padrão usa `nftables`, que — assim como o UFW — precisa de acesso real ao kernel de rede para criar regras. Nesse ambiente, o ban é registrado internamente, mas **não bloqueia a conexão de fato** (testado: consegui logar normalmente mesmo com o IP marcado como banido).

**Conclusão**: nesse ambiente proot, sem acesso privilegiado ao netfilter do kernel Android, é possível implementar a camada de **detecção** de ataques, mas não a de **prevenção automática por bloqueio de rede**. Em uma VPS Linux convencional com acesso ao netfilter/nftables, essa abordagem teria condições de realizar também o bloqueio automático, embora a configuração possa exigir ajustes conforme o ambiente.

Alternativa considerada e descartada: trocar a ação de ban para editar `sshd_config` (`DenyUsers`) e reiniciar o serviço. Funcionaria, mas derrubaria todas as conexões SSH ativas a cada ban (não só a do IP infrator), o que é inaceitável em qualquer cenário real.

## Investigação: tentativa de obter root real (bootloader unlock)

Depois de esbarrar nas limitações do proot (UFW, fail2ban sem bloqueio automático), investiguei se valia a pena desbloquear o bootloader do Moto E20 e rootear o aparelho de verdade, para ter acesso ao kernel real e resolver essas limitações na raiz.

**Diagnóstico técnico:**

- Confirmado via `getprop ro.product.cpu.abilist`: o aparelho roda em modo 32 bits (armv7), sem `arm64-v8a` — hardware Unisoc T606.
- Modelo confirmado: **XT2155-1**, codinome **aruba**, variante **RETBR** (Brasil/Manaus), build **RONS31.267-94-14**.
- Segui o processo padrão de desbloqueio Motorola: ativei "Desbloqueio OEM" nas opções de desenvolvedor, instalei drivers corretos (o driver padrão do Windows não reconhece o modo Fastboot — foi necessário instalar manualmente o Google USB Driver via Gerenciador de Dispositivos), confirmei comunicação via `fastboot devices`.
- `fastboot oem get_unlock_data`, `fastboot oem unlock`, `fastboot oem device-info`, `fastboot flashing unlock` e `fastboot flashing get_unlock_ability` retornam todos **`unknown cmd`** ou **`Not implement`** — nenhuma interface pública de desbloqueio está exposta nesse bootloader.
- `fastboot oem get_identifier_token` funciona e retorna um token, assim como `getvar all` expõe campos como `tokenp1`, `unlock_raw_data` e `lcs: 5` — indícios de um mecanismo de identificação existente, mas sem uma interface documentada publicamente para completá-lo.

**Evidências externas:**

- Outros usuários com o mesmo aparelho exato (Moto E20 "aruba", diferentes variantes XT2155-x) relataram publicamente o mesmo erro, em Windows e Linux, incluindo tentativas com a ferramenta comunitária de desbloqueio Unisoc baseada em `get_identifier_token` (que falhou com `Unlock bootloader fail` mesmo em outro Unisoc T606).
- O suporte oficial da Motorola, questionado sobre esse modelo especificamente, respondeu que a empresa não oferece suporte a esse tipo de modificação e que o aparelho não está no programa de desbloqueio de bootloader deles.
- Existe uma vulnerabilidade documentada e publicamente divulgada para o Moto E20 (**CVE-2022-3917**, encontrada pela Pen Test Partners): um subcomando `fastboot oem pull` não documentado permitia leitura de RAM/partições via cold boot. Duas ressalvas importantes: (1) foi corrigida em firmware com SPL de 2022-08-05 ou posterior, e a build deste aparelho (`267-94-14`) é posterior à versão que recebeu a correção (`267-38-8`), então provavelmente já não é explorável aqui; (2) mesmo funcionando, era uma vulnerabilidade de **leitura**, não de escrita — não teria dado root de qualquer forma.
- Não foi encontrado nenhum método documentado e reproduzível de desbloqueio de bootloader, boot temporário via RAM, ou root para o XT2155-1 nessa ou em builds próximas.

**Decisão:** não prosseguir. As alternativas restantes (ferramentas de nível SPD/FDL, test point físico, exploração de firmware sem documentação confiável) têm risco real de brick permanente (não recuperável), documentação escassa especificamente para esse hardware, e nenhum relato de sucesso da comunidade mesmo entre quem tentou. O retorno esperado não justifica o risco.

**Confirmação adicional (FDL/BootROM):** avaliei também a rota de comunicação direta com o chip via BootROM/FDL (camada abaixo do bootloader, usada por ferramentas de assistência técnica). Encontrei um relato público de alguém tentando exatamente esse caminho no mesmo aparelho (comando `unlock_bootloader` com arquivo `signature.bin`, método SPD/Unisoc documentado pela comunidade Hovatek) — resultado: `FAILED (remote: not implemented.)`. Ou seja, nem essa camada mais baixa consegue contornar o bloqueio nesse hardware específico. Esse foi o último caminho tecnicamente plausível considerado.

Também vale registrar: existe uma ferramenta legítima de recuperação para esse modelo (SPD Upgrade Tool + firmware oficial `.pac`), usada para restaurar o aparelho ao estado de fábrica em caso de problemas de software. Isso não abre nenhum caminho para desbloqueio — é só uma rede de segurança separada, útil de se conhecer, mas que não muda a conclusão acima.

O projeto segue sem root real nesse aparelho — as limitações relacionadas (UFW/nftables sem funcionar) permanecem documentadas como restrições conhecidas do ambiente proot, não como pendências a resolver.

## Aplicação de exemplo: FastAPI como serviço persistente

Depois de resolver o hardening de rede, subi uma aplicação real para validar a esteira completa: escrever código, isolar dependências, rodar como serviço e sobreviver a desconexões — sem depender de systemd (indisponível no proot).

**Decisões:**

- **Ambiente virtual Python (`venv`)**, em vez de instalar pacotes globalmente: evita conflito entre pacotes gerenciados pelo `apt` (Debian) e pelo `pip`. Na primeira tentativa, `pip install fastapi --break-system-packages` falhou tentando desinstalar uma dependência (`typing_extensions`) já instalada via `apt`, sem o arquivo de controle que o pip precisa para gerenciar upgrades com segurança. Isolar em `venv` resolveu de forma definitiva, e é boa prática de qualquer forma.
- **`nohup` + redirecionamento de log** (`nohup uvicorn ... > app.log 2>&1 &`), em vez de um gerenciador de processos completo: sem systemd real no proot, essa é a forma mais simples de manter um processo rodando além da sessão SSH atual. Testado explicitamente: encerrei a sessão SSH e reconectei — a aplicação continuou respondendo.

**Limitação conhecida:** diferente de um serviço gerenciado por systemd (ou supervisord), esse processo **não reinicia sozinho** se cair (erro na aplicação, reinício do celular, etc.). Isso é uma lacuna real, considerada aceitável nesta fase do projeto.

**Endpoint exposto:** `GET /` retorna um JSON simples de health-check (status, hostname, timestamp) — sem lógica de negócio relevante; o objetivo desta etapa foi a infraestrutura de deploy, não a aplicação em si.

## Watchdog: auto-recuperação via cron

A limitação do `nohup` (processo não reinicia sozinho se cair) foi resolvida com um script de verificação agendado via `cron`.

**Como funciona:**

```
A cada 1 minuto (cron):
  watchdog.sh verifica se http://localhost:8000 responde 200
    → se sim: registra OK no log
    → se não: reinicia a aplicação (nohup uvicorn ... &) e registra a falha
```

**Decisões:**

- Script (`watchdog.sh`) roda como usuário `devops`, não root — mantém o princípio de privilégio mínimo já aplicado no resto do projeto.
- `cron`, assim como SSH e fail2ban, não inicia sozinho nesse ambiente (sem systemd). Inicialmente isso exigia inicialização manual a cada reinício; posteriormente, o `start-homelab.sh` passou a automatizar essa etapa (ver seção "Script de inicialização único e idempotente").
- Log dedicado (`watchdog.log`) separado do log da aplicação (`app.log`), para diferenciar "a aplicação disse algo" de "o watchdog tomou uma ação".

**Testado com falha simulada:** matei o processo manualmente (`pkill -f uvicorn`) e confirmei, no ciclo seguinte do cron (até 1 minuto depois), que o watchdog detectou a falha, reiniciou a aplicação (PID novo, confirmando restart real) e voltou a reportar OK na checagem seguinte.


## Dashboard web e a limitação de leitura de CPU

Depois do watchdog, adicionei um endpoint (`/api/status`) e uma página web simples (`/dashboard`) mostrando métricas do sistema com atualização periódica — o dashboard consulta `/api/status` a cada 5s via JavaScript.

**Funcionou sem problemas:** uso de RAM e armazenamento, lidos via `psutil` e `shutil.disk_usage`.

**Não funcionou: percentual de uso de CPU.** `psutil.cpu_percent()` sempre retornava `0%`, mesmo gerando carga real no processador (testado com `yes > /dev/null &`). Investigação:

- Comparei duas leituras de `/proc/stat` (fonte que o `psutil` usa para calcular uso de CPU) com 2 segundos de intervalo, dentro do proot — os valores vieram **idênticos**, mesmo logo após gerar carga real. Indica que, nesse ambiente, o `/proc/stat` exposto pelo proot não reflete alterações em tempo real do kernel.
- Testei o mesmo `cat /proc/stat` **fora do proot**, direto no Termux nativo — resultado: `Permission denied`.

**Conclusão:** é uma restrição do próprio ambiente Android, que impede o Termux sem privilégios de acessar `/proc/stat` diretamente — mesmo fora do proot. O proot aparenta contornar o bloqueio (o arquivo "parece" legível), mas os valores observados não refletem alterações em tempo real.

**Nota de precisão:** o que foi provado é que essa abordagem específica (leitura direta de `/proc/stat`) não funciona sem privilégios — não que seja impossível obter a métrica por qualquer via. Testei essa hipótese instalando `htop` (ferramenta madura, escrita em C, usada amplamente em ambientes Termux) diretamente no Termux nativo, fora do proot. Resultado: todos os núcleos além do 0 aparecem como `offline`, todo processo (inclusive o próprio `htop` rodando) mostra `CPU% = N/A`, e o `Load average` retorna `nan nan nan`. Mesmo uma ferramenta consolidada, sem depender de `/proc/stat` da forma ingênua que o `psutil` usa, esbarra na mesma restrição.

**Conclusão:** as abordagens testadas até aqui — leitura de `/proc/stat`, `psutil`, `htop` e `Termux:API` — não forneceram uma métrica de uso de CPU confiável. A `Termux:API` foi testada posteriormente (ver seção "Bateria real via ponte Termux:API") e também não oferece um comando específico para essa métrica.

**Decisão por ora:** o dashboard exibe "N/D (métrica indisponível)" no lugar do percentual de CPU, em vez de mostrar um número enganoso (0% constante poderia ser lido como "celular sempre ocioso", quando na verdade é "não é possível medir com o método atual"). RAM e armazenamento continuam confiáveis e são exibidos normalmente.

## Autenticação: protegendo a API e o dashboard

`/api/status` e `/dashboard` estavam publicamente acessíveis a qualquer um na mesma rede, sem nenhuma barreira. Adicionei autenticação para fechar essa lacuna.

**Solução escolhida: HTTP Basic Auth**, via middleware do Starlette, em vez de uma tela de login customizada:

- Aplica-se a toda rota, exceto `/` (health-check simples, mantido público de propósito).
- Credencial única (usuário fixo + senha aleatória gerada com `secrets.token_hex(32)`), guardada em `.env` (nunca commitado — protegido pelo `.gitignore` da raiz do repositório).
- A aplicação falha ao iniciar se `API_KEY` estiver ausente, vazia ou contiver apenas espaços, evitando execução sem autenticação efetiva.
- Comparação de senha feita com `secrets.compare_digest`, em vez de `==`, seguindo uma abordagem resistente a ataques de timing.
- Como o `StaticFiles` do FastAPI não tem suporte nativo a autenticação por header, a proteção foi implementada como middleware — cobre tanto os endpoints da API quanto os arquivos estáticos do dashboard de forma unificada, sem precisar duplicar lógica.

**Limitação conhecida:** HTTP Basic Auth envia as credenciais codificadas em Base64 a cada requisição; Base64 não fornece criptografia, o que deixa as credenciais vulneráveis à interceptação por um atacante capaz de observar o tráfego da rede. Isso é aceitável neste projeto porque a API foi projetada para uso exclusivamente dentro de uma rede local controlada, sem requisito de segurança contra esse tipo de ameaça. Para exposição fora da rede local, o serviço deveria ser protegido por HTTPS. O problema fundamental é a ausência de criptografia no transporte, independentemente do mecanismo de autenticação utilizado (Basic Auth, sessão, JWT etc.).

**Validado com bateria de 7 testes** (rota pública sem credenciais, rota protegida sem credenciais, com credenciais corretas, com credenciais erradas, dashboard sem/com credenciais, teste visual no navegador, e confirmação de que `.env` nunca aparece no `git status`) — todos passaram como esperado.

**Lição aprendida:** durante a sincronização dos arquivos para o repositório, a função "Download Folder" da extensão SFTP do VS Code sobrescreveu vários arquivos locais (`main.py`, `requirements.txt`, `static/index.html`) com conteúdo vazio, sem aviso de erro visível. Recuperado copiando o conteúdo real diretamente do celular (fonte da verdade) via `cat` na sessão SSH. "Sincronizou sem erro aparente" não é garantia de que o conteúdo chegou íntegro — passei a sempre verificar conteúdo (`wc -l`, `cat`) depois de qualquer sincronização automática antes de commitar.

## Bateria real via ponte Termux:API

A investigação da limitação de CPU (seção acima) deixou uma pista para investigar: o pacote `Termux:API`, que acessa informações do sistema através das APIs do próprio Android, em vez de depender diretamente de `/proc`. Testei essa via — não resolveu CPU, mas resolveu bateria, que também estava pendente.

**CPU:** o `Termux:API` não oferece comando para uso de CPU. A investigação completa está na seção [Dashboard web e a limitação de leitura de CPU](#dashboard-web-e-a-limitação-de-leitura-de-cpu).

**Bateria funcionou.** `termux-battery-status` retorna dados reais (percentual, status de carga, temperatura, saúde) — mas só funciona no Termux nativo, fora do proot, e a aplicação FastAPI roda dentro do proot. Foi necessário construir uma ponte:

```
Termux nativo                    proot (Debian)
─────────────                    ───────────────
battery-bridge.sh (loop 30s)
  → termux-battery-status
  → escreve em battery.json  ──→  mesmo arquivo, lido via
     (caminho físico          caminho compartilhado
     compartilhado com o          (/home/devops/apps/
     proot)                        healthcheck/battery.json)
                                        ↓
                                  main.py lê o arquivo
                                  e expõe via /api/status
```

**Problema encontrado:** chamadas a `termux-battery-status` feitas pelo script em segundo plano (via `nohup`) ficavam bloqueadas indefinidamente, mesmo funcionando normalmente quando rodado de forma interativa.

**Causa:** otimização de bateria do Android no dispositivo Motorola, aparentemente fazendo com que o app companheiro Termux:API deixasse de responder a chamadas feitas em background.

**Solução:** desativação da otimização de bateria especificamente para o app Termux:API (`Ajustes > Apps > Termux:API > Bateria > Sem restrições`) e reinicialização completa do Termux.

**Decisão de arquitetura:** a ponte roda como um script simples em loop (`while true; do ...; sleep 30; done`) em vez de um agendamento mais sofisticado, porque `cron` só existe dentro do proot — o Termux nativo (onde o `termux-battery-status` precisa rodar) não tem acesso a ele.

**Resultado:** dashboard agora exibe percentual de bateria e status de carga (carregando/descarregando), atualizados a cada 30 segundos, junto com RAM e armazenamento.

## Script de inicialização único e idempotente

Toda vez que o processo do Termux era encerrado (reinício do celular, app fechado pelo sistema, etc.), era necessário religar manualmente cinco componentes espalhados em duas camadas diferentes (SSH, cron, fail2ban e a aplicação dentro do proot; a ponte de bateria no Termux nativo) — repetitivo e propenso a esquecimento. Consolidei tudo em dois scripts encadeados.

**Estrutura:**

```
~/start-homelab.sh (Termux nativo)
  ├─ verifica/inicia battery-bridge.sh
  └─ chama proot-distro login debian -- /root/start-all.sh
       ├─ verifica/inicia SSH
       ├─ verifica/inicia cron
       ├─ verifica/inicia fail2ban
       └─ verifica/inicia FastAPI
```

**Decisão de design: idempotência.** A primeira versão simplesmente iniciava tudo sem checar se já estava rodando — rodar o script duas vezes seguidas duplicou o processo da aplicação (dois `uvicorn` disputando a porta 8000). Corrigido adicionando uma verificação (`pgrep`) antes de cada ação: cada componente só é iniciado se ainda não estiver ativo, tornando seguro executar o script repetidamente sem duplicar os processos já ativos.

**Uso:** um único comando (`~/start-homelab.sh`, no Termux nativo) substitui a sequência manual de comandos que era necessária sempre que o processo do Termux era encerrado.

> Hoje esse script também é disparado automaticamente no boot do celular (ver [Boot automático resolvido](#boot-automático-resolvido-sessão-persistente-do-proot)).
## Save Manager e as limitações de isolamento de UID no proot

Primeiro serviço pessoal do projeto (fora do escopo estrito de DevSecOps, mas usado como pretexto para aprofundar infraestrutura): sincronização automática de saves de jogos emulados de um segundo celular (dedicado a jogar) para o E20.

**Cenário:** três emuladores em uso — PPSSPP, My Boy! e My OldBoy! — cada um com sua própria convenção de armazenamento.

**Descoberta de plataforma (Android 11+, scoped storage):**

| Emulador | Local do save | Acessível sem root? |
|---|---|---|
| PPSSPP | Pasta pública configurável (`.../PSP/PPSSPP_STATE/`) | Sim |
| My OldBoy! | Pasta pública fixa (`/MyOldBoy/save/`) | Sim |
| My Boy! | `Android/data/com.fastemulator.gba/` (pasta interna do app) | **Não** — Android 11+ bloqueia acesso de outros apps a `Android/data/` de terceiros, mesmo com a permissão "Acesso a todos os arquivos" concedida ao Termux. O app não oferece opção de pasta alternativa. |

**Decisão:** v1 cobre PPSSPP e My OldBoy!. My Boy! fica de fora, documentado como limitação de plataforma sem solução não-root conhecida — não uma lacuna do projeto.

**Arquitetura:**

```
Celular de jogos (Termux)              Moto E20 (proot)
──────────────────────────             ──────────────────
chave SSH própria (não a do PC)
  → autentica como usuário
    dedicado `saves-sync`      ──SFTP──→  usuário isolado, sem shell,
                                            preso via chroot a uma pasta
```

**Descoberta de segurança: propriedade de arquivo no proot não é confiável.** Ao configurar um usuário `saves-sync` dedicado (least privilege, seguindo o mesmo padrão do resto do projeto), um arquivo recebido via `scp` apareceu, ao ser inspecionado com `ls -la`/`stat`, pertencendo ora a `devops`, ora a `root`, ora a `saves-sync` — **dependendo de qual usuário estava consultando**, sem que o arquivo tivesse sido alterado entre as consultas. Reproduzido de forma controlada (mesmo arquivo, mesmo momento, três sessões de usuário diferentes consultando em sequência).

**Causa:** o proot simula identidades/UIDs dentro do ambiente usando mecanismos de tradução de identidade, enquanto o filesystem continua sujeito às restrições do UID real do processo no Android. Na prática, a propriedade Unix observada dentro do proot não se mostrou consistente entre processos/usuários simulados e, portanto, a separação por UID entre usuários simulados (`devops`, `saves-sync`, etc.) não deve ser considerada uma fronteira de segurança confiável para controle de acesso a arquivos.

**Mitigação:** em vez de depender da propriedade de arquivo (demonstrada como não-confiável nos testes), a restrição foi movida para uma camada que o OpenSSH aplica de forma real, independente do proot — configuração `Match User` no `sshd_config`:

```
Match User saves-sync
    ChrootDirectory /home/saves-sync
    ForceCommand internal-sftp
    AllowTcpForwarding no
    X11Forwarding no
    PasswordAuthentication no
```

- `ChrootDirectory` confina o processo da sessão ao diretório definido pelo chroot — a sessão SFTP não consegue acessar caminhos fora do ambiente definido, independente de qualquer inconsistência de UID.
- `ForceCommand internal-sftp` restringe a sessão a operações de transferência de arquivo — nunca abre um shell interativo, mesmo que a autenticação tenha sucesso.
- Testado: uma tentativa de login SSH normal como `saves-sync` agora retorna `"This service allows sftp connections only"` e encerra a conexão; SFTP continua funcionando normalmente (`put`/`ls` testados com sucesso, `pwd` confirma o chroot ativo — raiz reportada como `/`).

**Por que essa mitigação funciona onde a propriedade de arquivo falhou:** `ChrootDirectory` e `ForceCommand` são aplicados pelo próprio `sshd` no momento da autenticação — decisões de acesso a nível de processo/sessão, não de metadado de arquivo. Como a inconsistência observada é especificamente na camada de propriedade de arquivo simulada pelo proot, restringir por sessão SSH contorna o problema em vez de depender dele.

**Modelo de segurança resultante:** o projeto não depende mais de permissões Unix baseadas nos UIDs simulados pelo proot para isolar `saves-sync`. O controle de acesso da sessão de transferência é realizado pelo próprio OpenSSH, através da combinação de autenticação por chave, `Match User`, `ChrootDirectory` e `ForceCommand`.

**Exigência técnica do `ChrootDirectory`:** o OpenSSH exige que a pasta raiz do chroot (e todos os diretórios pai) pertençam a `root` e não tenham permissão de escrita para outros usuários — por isso a estrutura final ficou com `/home/saves-sync` pertencente a `root`, e uma subpasta `/home/saves-sync/upload/` (com `ppsspp/` e `myoldboy/` dentro) pertencente a `saves-sync`, que é onde a escrita de fato acontece.

## Automação do Save Manager: chave dedicada e agendamento

Com a base de segurança (usuário isolado, chroot, SFTP-only) validada, faltava automatizar a sincronização — rodar sozinha, sem exigir que eu conecte manualmente toda vez.

**Problema: a chave SSH original tem passphrase.** Boa prática para uso interativo, mas inviável para automação — não há ninguém para digitar a senha quando o `cron` dispara o script sozinho.

**Decisão: chave dedicada, sem passphrase, exclusiva para a automação**, em vez de manter a mesma chave interativa ou usar `ssh-agent` (que exigiria um processo em segundo plano sempre ativo — a mesma categoria de fragilidade já observada com o Termux:API sendo interrompido pelo Android). A chave interativa original permanece disponível separadamente, para conexões manuais.

**Defesa em profundidade na própria linha do `authorized_keys`**, além da restrição já aplicada no `sshd_config` (`Match User`):

```
restrict,command="internal-sftp" ssh-ed25519 AAAA... celular-jogos-sync-automatico
```

`restrict` restringe/desabilita as principais formas de forwarding e alocação de PTY associadas à chave; combinado com `command="internal-sftp"`, impede que essa credencial seja usada para abrir uma sessão de shell ou executar comandos arbitrários. Resultado: mesmo que as restrições correspondentes no `sshd_config` sejam removidas ou alteradas por engano no futuro, essa chave ainda mantém as restrições declaradas em `authorized_keys` — duas camadas de restrição complementares (chave → `authorized_keys` → `sshd_config` → chroot → `internal-sftp`), não uma única camada da qual tudo depende.

**Trade-off assumido conscientemente:** uma chave sem passphrase é mais arriscada se vazar (não exige senha adicional para uso). Mitigado pelo escopo já reduzido dessa credencial: mesmo comprometida, só permite SFTP, com a sessão confinada pelo chroot em `/home/saves-sync/` e escrita restrita a `/home/saves-sync/upload/` — não abre shell, não alcança o resto do sistema.

**Script (`saves-sync.sh`, no celular de jogos):**

```
A cada execução:
  1. Lê o arquivo-marcador contendo o timestamp da última sincronização concluída com sucesso
  2. find [pasta do save] -newer [marcador] → lista só arquivos modificados desde então
  3. Para cada arquivo modificado: envia via sftp (modo batch, sem interação)
  4. Registra sucesso/erro em log
  5. Se todas as transferências forem concluídas com sucesso, atualiza o marcador; se qualquer uma falhar, o marcador **não** é atualizado, para que os arquivos pendentes sejam tentados de novo na próxima execução (em vez de serem considerados "já sincronizados" por engano)
```

**Testado:** primeira execução enviou os 5 arquivos existentes (2 pastas, incluindo `.nomedia` oculto e nomes com espaços/parênteses do My OldBoy!, sem quebrar). Segunda execução, após gerar um save novo, enviou **apenas** os 2 arquivos alterados — confirmando que a detecção por timestamp funciona corretamente, sem reenviar o que já havia sido sincronizado.

**Correção de confiabilidade (revisão pós-implementação):** a primeira versão do script atualizava o marcador incondicionalmente ao final, mesmo se alguma transferência tivesse falhado no meio do caminho — o que faria um arquivo com falha ser silenciosamente ignorado nas execuções seguintes (já que `find -newer` não o consideraria mais "modificado" em relação ao novo marcador). Corrigido: o marcador só avança se todas as transferências da execução tiverem sucesso; qualquer falha mantém o marcador no ponto anterior, garantindo nova tentativa no próximo ciclo.

**Agendamento:** `cron` também não é nativo do Termux — o pacote correto é `cronie` (diferente do Debian, onde é `cron`), e o daemon é iniciado com `crond`, não `cron`. No ambiente atual, o `crond` não é iniciado automaticamente após o reinício do Termux — mesma limitação operacional já observada no E20 (não é uma propriedade absoluta do Termux, apenas o comportamento não configurado de auto-start neste setup). Agendado via `crontab -e` para rodar a cada 30 minutos.

**Escopo da v1:** cobre PPSSPP e My OldBoy!. My Boy! permanece fora, pela limitação de scoped storage já documentada acima.

## Investigação: `sshd` não permanece ativo após o boot via Termux:Boot

> **Atualização:** esta investigação foi concluída depois com sucesso e o boot automático funciona. Veja [Boot automático resolvido](#boot-automático-resolvido-sessão-persistente-do-proot). O texto abaixo é mantido como registro do processo.

Tentativa de eliminar a última rotina manual do projeto — religar os serviços à mão após cada reinício do celular — usando o app companheiro Termux:Boot para disparar `start-homelab.sh` automaticamente.

**Configuração inicial:** app instalado (F-Droid), otimização de bateria desativada tanto para o Termux quanto para o Termux:Boot, script criado em `~/.termux/boot/`.

**Primeira observação, não relacionada ao boot em si:** processos em segundo plano (incluindo os iniciados manualmente) mostraram-se instáveis ao trocar de app no primeiro teste — reproduzido de forma controlada (mesmo comando, mesma sequência, resultado consistente ao alternar para outro app). Investigado e descartado como causa principal do problema de boot: um teste posterior, sem trocar de app em nenhum momento, também apresentou o mesmo desaparecimento de processos.

**Hipóteses testadas e descartadas:**

- **Suspensão de CPU** — `termux-wake-lock`, adquirido dentro do próprio script de boot, não impediu o desaparecimento dos processos.
- **Bateria adaptável do Android** — desativada nas configurações; sem efeito.
- **"Início inteligente de apps" (gerenciamento de RAM específico Motorola)** — não existe nesse aparelho (Android 11; o recurso é exclusivo de versões mais recentes do software Motorola).
- **Pressão de memória durante o pico de boot** — testado adiando o início dos serviços em 3 minutos (tempo de sobra para o sistema estabilizar). Memória disponível (`free -h`) permaneceu estável em ~926-945MB de 1.8GB total durante todo o monitoramento. Os processos morreram no mesmo padrão, independente do atraso. Hipótese descartada.

**Teste em camadas, isolando onde a interrupção ocorre:**

| Camada testada | Resultado |
|---|---|
| Script simples em loop (`while true; date; sleep 5`), direto no Termux nativo, sem proot | Sobreviveu 30+ minutos sem interrupção |
| Mesmo loop simples, rodando **dentro** do proot (`proot-distro login debian -- bash -c '...'`) | Sobreviveu 6+ minutos sem interrupção |
| `sshd` sozinho, dentro do proot, disparado pelo Termux:Boot | Comando retorna código 0 (sucesso), mas nenhum processo `sshd` existe após 3 minutos |

**Observação:** o Termux:Boot consegue disparar `proot-distro login` e iniciar `sshd` dentro do proot, com código de saída 0. Um processo simples em loop contínuo, no mesmo ambiente (com ou sem proot), permanece ativo por dezenas de minutos sem problema. Já o `sshd` não é encontrado em execução poucos minutos depois de iniciado, mesmo com wake-lock ativo e memória disponível confortável.

**Inferência:** o problema não é uma incapacidade geral do proot ou do Termux:Boot de manter processos de longa duração — o teste do loop simples exclui essa explicação. Nos testes realizados, o comportamento observado está associado ao processo daemonizado `sshd`.

**Hipótese (não confirmada):** um log de erro, adicionado numa tentativa anterior, capturou a mensagem `proot info: vpid 1: terminated with signal 15` — SIGTERM, um sinal de encerramento solicitado, distinto de SIGKILL (que seria compatível com um encerramento forçado por pressão de memória). Isso é compatível com algum mecanismo do Android, do Termux ou do ciclo de vida associado ao Termux:Boot ativamente encerrando o processo em algum momento após a inicialização — em contraste com um processo continuamente ativo como o loop de teste. Essa hipótese é plausível, mas não identifica o componente exato responsável pelo envio do sinal, nem foi testada isoladamente.

**Limitação da investigação:** o mecanismo exato responsável pelo encerramento não foi identificado. `dmesg` está bloqueado neste Android (mesma restrição já documentada para leitura de CPU) e o buffer do `logcat` não retém eventos até o momento de um boot anterior, impedindo confirmação via log do sistema.

**Resultado da investigação:** não foi encontrada uma forma confiável de manter os serviços do homelab ativos usando o Termux:Boot. A automação foi abandonada não por impossibilidade de iniciar os serviços, mas por falta de persistência após a inicialização.

**Decisão:** abandonada a tentativa de automatizar o boot via Termux:Boot para os serviços do homelab. A rotina após qualquer reinício do celular permanece manual: abrir o Termux e executar `~/start-homelab.sh`. O script em si continua correto e idempotente (comprovado em dezenas de execuções) — a limitação está na camada de disparo automático via boot, não na lógica de inicialização dos serviços.

## Limpeza técnica e um bug real descoberto no processo

Revisão de pequenos itens acumulados ao longo do projeto, sem relação direta com nenhuma feature nova.

**Locale ausente:** avisos `LC_CTYPE: cannot change locale (en_US.UTF-8)` apareciam em toda sessão SSH desde o início do projeto. Resolvido instalando `locales`, habilitando `en_US.UTF-8` em `/etc/locale.gen`, e rodando `locale-gen` + `update-locale`.

**Lock órfão do fail2ban:** arquivo `/var/run/fail2ban/fail2ban.pid` referenciando um processo que não existia mais (sobra de uma execução anterior interrompida). Removido manualmente; `start-all.sh` agora remove esse arquivo preventivamente antes de tentar iniciar o fail2ban, evitando o erro "Server already running" em situações onde na verdade não há nada rodando.

**Bug real descoberto: duplicação de processos `sshd`.** Durante os testes de locale, o SSH parou de aceitar conexões (`Connection refused`) mesmo com `start-homelab.sh` reportando sucesso. Diagnóstico: múltiplas instâncias de `/usr/sbin/sshd` haviam se acumulado de testes manuais anteriores na mesma sessão, executados sem verificar se já havia uma instância ativa. A duplicação deixava o estado do serviço inconsistente e estava associada às falhas de conexão na porta 8022. Resolvido matando todas as instâncias e reiniciando uma única vez.

**Correção estrutural:** `start-all.sh` verificava apenas *se existia* alguma instância de `sshd` (`pgrep` sem contar quantas), o que não protegia contra duplicação acumulada por invocações manuais fora do fluxo do script. Corrigido para contar o número de instâncias e, se houver mais de uma, limpar todas e reiniciar uma única — script permanece idempotente mesmo diante de estado sujo por testes manuais anteriores.

**Nota de rigor, sobre a investigação anterior do Termux:Boot:** avaliei se esse bug de duplicação poderia ter contaminado os testes da investigação de SIGTERM (seção acima). Como cada teste daquela investigação partiu de um reinício completo do celular, não havia acúmulo de instâncias entre os testes, como ocorreu no cenário atual (múltiplas invocações manuais na mesma sessão, sem reboot entre elas). A evidência do SIGTERM permanece válida.

**Sanidade do `sshd_config`:** revisão completa após diversas edições ao longo do projeto (hardening inicial, porta 8022, bloco `Match User saves-sync`). `sshd -t` confirma sintaxe válida; leitura manual não encontrou contradição ou configuração órfã. Único ponto notado, não um problema: `PasswordAuthentication no` aparece tanto globalmente quanto dentro do bloco `Match User saves-sync` — redundante, mas inofensivo, e consistente com a prática de defesa em profundidade já adotada no projeto.

## Boot automático resolvido: sessão persistente do proot

Atualização da [investigação anterior](#investigação-sshd-não-permanece-ativo-após-o-boot-via-termuxboot). Depois de reiniciar o celular e desbloquear a tela, o Termux:Boot inicia uma sessão persistente do proot, e SSH, cron, fail2ban e a FastAPI ficam ativos sem intervenção manual.

### Problema 1: os serviços morriam depois do boot

- **Investigação:** o log da tentativa anterior mostrou `proot info: vpid 1: terminated with signal 15`. Um loop simples sobrevivia por dezenas de minutos, mas o `sshd` daemonizado desaparecia.
- **Hipótese:** o proot encerra o ambiente quando seu processo principal termina, e o `proot-distro login` retornava logo depois de o `sshd` virar daemon. É coerente com a evidência, mas não foi isolada em um teste dedicado: é uma hipótese, não uma causa confirmada.
- **Correção:** o `start-homelab.sh` passou a encerrar sessões antigas e a abrir `proot-distro login debian -- bash -c '/root/start-all.sh; sleep infinity'`. O `sleep infinity` mantém vivo o processo principal do proot.

### Problema 2: dois scripts de boot

- **Sintoma:** logs misturados e dois processos `uvicorn` depois do reboot.
- **Causa:** havia dois scripts em `~/.termux/boot/` (um antigo e o novo `10-homelab.sh`), e o Termux:Boot executa todos, então o `start-homelab.sh` rodava duas vezes.
- **Correção:** ficou só o `10-homelab.sh`, que também grava `~/boot.log`.

### Validação

Reinício real do celular, `boot.log` com uma única execução e os quatro serviços ativos, com um único `uvicorn`. Os testes foram feitos desbloqueando a tela depois do boot; o comportamento sem desbloquear não foi testado.

### Versionado no repositório

`scripts/start-homelab.sh` e `scripts/termux-boot/10-homelab.sh`.

> **Cuidado:** o `start-homelab.sh` reinicia o proot, então não deve ser executado por uma sessão SSH (a conexão cai). Rode no Termux, no próprio celular.

## Fluxo de desenvolvimento

Este repositório utiliza agentes de programação, como o OpenCode, como ferramentas auxiliares para exploração, análise, manutenção e documentação. As instruções operacionais e restrições de ambiente para esses agentes estão definidas em `AGENTS.md`.
