# Deploy contínuo no OKE com GitHub Actions Runner Controller (ARC)

O endpoint da API do OKE (`6443`) permanece fechado para a internet (restrito a `api_allowed_cidrs` e ao túnel privado WARP). Para que o GitHub Actions faça deploy automático das aplicações sem expor a porta 6443 nem armazenar kubeconfig/chaves OCI no GitHub, o cluster executa o **Actions Runner Controller (ARC)**.

- **Build e push de imagem** continuam nos runners hospedados pelo GitHub (`ubuntu-latest` / `ubuntu-24.04-arm`).
- **Deploy no cluster** roda em um pod efêmero ARM64 dentro do namespace `arc-runners`, autenticado com uma `ServiceAccount` de privilégio mínimo restrita ao namespace da respectiva aplicação.
- **`minRunners: 0` e `maxRunners: 1`** garantem zero pods de runner ociosos fora dos deploys e mantêm o uso dentro da franquia Always Free (2 nós `VM.Standard.A1.Flex`, 2 OCPU / 12 GB no total).

## Aplicações e runners

| Repositório | `runs-on` | ServiceAccount (`arc-runners`) | Namespace alvo |
| --- | --- | --- | --- |
| `mateus-alves-dev/auto-vitrine` | `autovitrine-deploy` | `autovitrine-deployer` | `autocommerce` |
| `mateus-alves-dev/pontto` | `pontto-deploy` | `pontto-deployer` | `pontto` |
| `mateus-alves-dev/prompt-expert` | `prompt-expert-deploy` | `prompt-expert-deployer` | `prompt-expert` |

## 1. Criar e instalar o GitHub App

Como os repositórios pertencem a uma conta pessoal (`mateus-alves-dev`), cada repositório recebe seu próprio scale set apontando para o mesmo Secret de autenticação (`oke-arc-github`).

1. Acesse **GitHub → Settings → Developer settings → GitHub Apps → New GitHub App**.
2. Preencha:
   - **GitHub App name**: ex. `oke-always-free-arc`
   - **Homepage URL**: `https://github.com/mateus-alves-dev`
   - **Webhook**: desmarque **Active** (o ARC usa long-polling; não expõe webhook público).
3. Em **Repository permissions**, conceda apenas:
   - **Administration**: `Read and write` (necessário para registrar runners self-hosted)
   - **Metadata**: `Read-only` (habilitado automaticamente)
4. Em **Where can this GitHub App be installed?**, selecione **Only on this account**.
5. Clique em **Create GitHub App**.
6. Na página do app criado:
   - Anote o **App ID**.
   - Em **Private keys**, clique em **Generate a private key** (salve o arquivo `.pem` fora dos repositórios, com permissão `chmod 600`).
7. Em **Install App** (menu lateral esquerdo), clique em **Install** na sua conta e selecione **Only select repositories**:
   - `auto-vitrine`
   - `pontto`
   - `prompt-expert`
8. Após instalar, anote o **Installation ID** no final da URL (`https://github.com/settings/installations/<INSTALLATION_ID>`).

## 2. Criar o Secret no cluster

```bash
kubectl apply -f k8s/actions-runners/namespace.yaml

kubectl -n arc-runners create secret generic oke-arc-github \
  --from-literal=github_app_id="<APP_ID>" \
  --from-literal=github_app_installation_id="<INSTALLATION_ID>" \
  --from-file=github_app_private_key="/caminho/seguro/oke-always-free-arc.private-key.pem"
```

Se precisar rotacionar a chave no futuro, substitua o Secret com `--dry-run=client -o yaml | kubectl apply -f -` e reinicie os listeners em `arc-systems`.

## 3. Instalar controller, RBAC e scale sets

```bash
./scripts/install-arc-runners.sh
```

O script:
1. Garante o release Helm `arc-controller` (`0.15.1`) em `arc-systems` observando apenas `arc-runners`.
2. Aplica o namespace `arc-runners` e o RBAC mínimo de cada aplicação.
3. Confirma a existência do Secret `oke-arc-github` em `arc-runners`.
4. Instala ou atualiza os três releases `gha-runner-scale-set` (`autovitrine-deploy`, `pontto-deploy`, `prompt-expert-deploy`).

## 4. Verificar funcionamento

```bash
kubectl get pods -n arc-systems
kubectl get autoscalingrunnersets -n arc-runners
```

No GitHub, cada repositório em **Settings → Actions → Runners** exibirá o scale set ativo quando o listener conectar (os pods efêmeros aparecem em `arc-runners` apenas enquanto há um job de deploy em execução).

## Proteção dos GitHub Environments

Em cada repositório (`Settings → Environments → production`), restrinja **Deployment branches and tags** para aceitar apenas a branch `main`. Assim nenhum PR ou branch secundária consegue acionar o job de deploy no cluster.
