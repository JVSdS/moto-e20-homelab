# Regras do projeto

## Ambientes e separação de responsabilidades

- O Arch Linux deste PC é o ambiente de desenvolvimento, edição e Git local.
- O celular (Moto E20) é o ambiente de execução dos serviços e dos testes de integração do homelab.
- O acesso remoto ao celular é feito pelo alias SSH `moto-e20`, definido no `~/.ssh/config` do PC (endereço, porta e usuário ficam lá, não neste arquivo).
- A conexão SSH chega ao Debian via PRoot no Termux como usuário `devops` (arquitetura `armv7l`). Ela **não** dá acesso ao Termux nativo.
- Scripts e mecanismos nativos do Termux (`scripts/start-homelab.sh`, `scripts/termux-boot/10-homelab.sh`, `battery-bridge.sh` e o Termux:Boot) **não** devem ser executados por essa conexão. Em especial, nunca executar `scripts/start-homelab.sh` remotamente (derruba a sessão do proot e do SSH).
- A aplicação no celular fica em `~/apps/healthcheck` e é uma cópia implantada, **sem checkout Git**. Não usar `git pull` no celular nem presumir um repositório remoto lá.

## Regras gerais

- Nunca faça commit nem push sem solicitação explícita; proponha a mensagem do commit quando solicitado.
- Os scripts em `scripts/` e `services/` rodam no celular (Termux/proot), não neste PC: não execute neste PC.
- Nunca leia nem crie arquivos `.env`.
- Nunca leia, exiba ou copie chaves privadas, credenciais, tokens ou segredos.
- Mantenha os arquivos com fim de linha LF (ver `.gitattributes`).

## Implantação

- Quem implanta é o João, com `scripts/deploy-main.sh`. Nunca execute esse script nem faça implantações por conta própria.
- Você pode ler esse script e propor mudanças nele, sempre mostrando o diff antes.
- Atualização de código e reinício de serviços são operações separadas, cada uma com aprovação individual.
- Dependências só são instaladas quando necessário, como operação independente e com aprovação.

## Operações remotas (OpenCode no PC -> celular via SSH)

- Use SSH direto pelo alias `moto-e20`, com comandos explícitos e de escopo restrito, sob autorização `ask`.
- Toda operação remota deve declarar antes: alvo (`moto-e20`), camada (proot Debian via SSH ou Termux nativo/manual), intenção, risco e comando exato.
- Nunca recomendar aprovação permanente (`always`) para comandos SSH, nem `allow` genérico para `ssh *`, `scp *` ou `rsync *`.
- Não tratar scripts locais editáveis como fronteira de segurança confiável.
- Não executar comandos como root sem necessidade e autorização explícita.
- Não fazer transferências ou alterações remotas sem solicitação explícita.

### Categorias de operação (uma intenção por vez)

1. **Inspeção** (somente leitura): conectividade, estado de serviços e processos, saúde da API local, disco e memória.
2. **Atualização de código**: cópia de arquivos para `~/apps/healthcheck`, feita pelo `scripts/deploy-main.sh` (rodado pelo João).
3. **Dependências**: instalação ou atualização, somente quando necessário.
4. **Administração/reinicialização**: restart de serviços e ações de maior impacto, com aprovação individual.

### Preservação do `.env` remoto

- Preservar o `.env` remoto e nunca sobrescrevê-lo.
- Antes de qualquer atualização ou restart, confirmar que o `.env` não será apagado ou substituído por cópia ou edição.
- Se houver risco de conflito com arquivos sensíveis, parar e pedir confirmação.
