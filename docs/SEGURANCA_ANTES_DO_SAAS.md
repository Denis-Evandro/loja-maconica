# Plano de Segurança Antes do SaaS

**Status:** 🚫 BLOQUEIA a implantação/início do SaaS multi-loja
**Criado em:** 2026-07-02
**Atualizado em:** 2026-07-03 — C2 verificado; exposições anônimas corrigidas
**Base:** auditoria de segurança read-only do Mestre Virtual (mestrevirtual.com.br)
**Projeto Supabase:** trwhvecssvbxklqsbzsc

## Progresso
- **C2 — VERIFICADO (2026-07-03).** RLS ativo em todas as 21 tabelas. A
  inspeção das policies achou 4 exposições **críticas** a usuário anônimo e 1
  **alta**, todas **CORRIGIDAS via SQL** no mesmo dia. Resta o item **médio**
  (acesso amplo de qualquer autenticado), que será resolvido junto da Fase 1/3
  do SaaS (scoping por `loja_id`). Detalhe abaixo em C2.

> **Regra de governança:** nenhuma fase do SaaS multi-loja (criar tabela `lojas`,
> `loja_id`, onboarding, cobrança, RLS por loja) deve ser iniciada enquanto os
> itens do checklist **"Bloqueia SaaS"** (fim deste documento) não estiverem
> todos marcados. O multi-tenant multiplica o raio de dano de cada bloqueador:
> uma falha que hoje expõe uma loja passaria a expor todas.

---

## Veredito sobre segredos (não há emergência)

- A auditoria **não encontrou** `service_role`, JWT, senha, chave privada,
  `.env`, dump ou qualquer secret sensível no código ou no histórico git.
- A única chave presente no cliente é a `sb_publishable_...` (`index.html`),
  que é **pública por design** — protegida por RLS, não precisa ser escondida
  nem rotacionada.
- **Não rotacionar nada agora.** Sem evidência de vazamento, rotacionar chaves
  só gera trabalho e risco de quebra. Ação contínua: manter `service_role` e
  variáveis de ambiente **fora do repositório** (já garantido pelo `.gitignore`
  e pela Edge Function que lê `Deno.env`).

---

## Bloqueadores (ordem de prioridade)

### C2 — RLS em todas as tabelas  ✅ VERIFICADO (2026-07-03)
Como a chave do cliente é pública, o RLS no Postgres é a única fronteira de
segurança real. Verificado via `pg_tables`/`pg_policies` no SQL Editor.

**Resultado:** RLS ativo (`relrowsecurity = true`) nas **21 tabelas** do schema
`public`, todas com ≥ 2 policies. A inspeção das definições das policies revelou:

**🔴 Corrigido — 4 tabelas abertas a anônimo (`ALL {public} USING true`):**
`configuracoes`, `trabalhos`, `comissoes`, `solicitacoes_edicao` tinham policy
`allow_all_*` que permitia leitura/escrita/exclusão **sem login**. As policies
granulares corretas (`rls_*` p/ `authenticated`) já existiam. **Correção
aplicada** — removidas as policies frouxas:
```sql
drop policy if exists "allow_all_comissoes"  on public.comissoes;
drop policy if exists "allow_all"            on public.configuracoes;
drop policy if exists "allow_all_sol"        on public.solicitacoes_edicao;
drop policy if exists "allow_all_trabalhos"  on public.trabalhos;
```
(Confirmado no código que a tela de login lê o nome da loja do `localStorage`,
não do banco — restringir `configuracoes` a autenticado não quebra o boot.)

**🟠 Corrigido — `acessos_log` legível/gravável por anônimo:**
`select_acessos`/`insert_acessos` incluíam o papel `anon` (vazava nomes/cargos/
horários dos irmãos). **Correção aplicada** — substituídas por versões
só-autenticado:
```sql
drop policy if exists "select_acessos" on public.acessos_log;
drop policy if exists "insert_acessos" on public.acessos_log;
create policy "acessos_select_auth" on public.acessos_log
  for select to authenticated using (true);
create policy "acessos_insert_auth" on public.acessos_log
  for insert to authenticated with check (true);
```

**🟡 Pendente (vai com a Fase 1/3 do SaaS) — acesso amplo de qualquer autenticado:**
tabelas centrais (`membros`, `financas`, `presencas`, `sessoes`, `eventos`,
`atas`, `legislacao`, `mensalidades`, `lojas_visitantes`, `visitas_externas`)
usam `authenticated + USING true`: qualquer irmão logado lê/edita/apaga tudo via
API, ignorando a hierarquia de cargos da UI. Tolerável na loja única atual; no
multi-loja é **bloqueador** — trocar `USING true` por
`USING (loja_id = <loja do usuário>)`. Também limpar policies redundantes
(`escrever_*`/`ler_*` antigas vs `rls_*_*` novas).

**✅ Já corretas:** tabelas financeiras (`contas_bancarias`,
`categorias_financeiras`, `extratos_bancarios`, `fechamentos_mensais`,
`importacoes_ofx`) com `is_financeiro_reader()`/`is_financeiro_editor()`;
`usuarios` restringe escrita à própria linha (`auth_user_id = auth.uid()`).

### C1 — Corrigir XSS armazenado (campos renderizados sem `_esc()`)  🔴 CRÍTICO
~135 interpolações de campos vindos do banco dentro de `innerHTML` sem escape.
O helper `_esc()` existe e é correto (`index.html:2344`), mas não é aplicado em
muitos pontos. Já documentado como débito crítico #1 em `debitos-tecnicos-v2.md`.

- **Exemplos:** `index.html:6846-6847` (nome_maconico/nome_civil), `7022`
  (descricao_local), `7677` (justificativa de visitante), `8116/8189` (nome em
  modais), `9883` (nome em relatório).
- **Impacto:** membro grava `<img src=x onerror=...>` no próprio nome/observações;
  script roda no navegador de quem visualiza (ex.: Secretário/Venerável).
  Combinado com o token de sessão em `localStorage` (A2), resulta em **tomada de
  conta** de usuário mais privilegiado.
- **Correção:** aplicar `_esc()` em toda interpolação de campo do banco em HTML.
  Priorizar campos editáveis por membros: nome, nome civil, observações,
  descrições, justificativa, títulos. **Testar** com payload real após corrigir.

### M1 — Validar URLs controladas pelo usuário (bloquear `javascript:`)  🟡 MÉDIO
`href` recebe URLs vindas do banco sem validar o esquema — um valor
`javascript:...` gravado como `arquivo_url`/`url_externa`/`comprovante_url` vira
XSS ao clicar.

- **Onde:** `index.html:11879, 12010, 12234, 12329, 13983` e `url_externa` da
  legislação.
- **Correção:** validar que a URL começa com `https://` ou `http://` antes de
  renderizar e escapar com `_esc()`. Fora do padrão → não renderizar como link.

### A1 / A2 — CSP, headers e token em localStorage (defesa em profundidade)  🟠 ALTO
> **Importante:** CSP **não substitui** a correção do XSS (C1). É camada
> adicional, não solução. Não tratar C1 como resolvido só porque há CSP.

- **A1 — Headers ausentes em produção:** GitHub Pages não envia `CSP`, `HSTS`,
  `X-Frame-Options`/`frame-ancestors`, `Referrer-Policy`, `Permissions-Policy`,
  e não permite headers customizados. `X-Content-Type-Options` via
  `<meta http-equiv>` (`index.html:5`) **não funciona** (precisa ser header real).
  - **Correção imediata:** CSP via `<meta http-equiv="Content-Security-Policy">`
    no `<head>`, restringindo `script-src` aos CDNs usados + `'self'`. Ajustar
    com cuidado para **não quebrar** supabase-js, Chart.js, Google Fonts e os
    handlers inline (`onclick`) — validar o app inteiro antes de publicar.
  - **Correção para o SaaS:** colocar Cloudflare (free) à frente do Pages e
    configurar HSTS/X-Frame-Options/CSP como headers HTTP reais.
- **A2 — Token de sessão em localStorage:** padrão do supabase-js
  (`persistSession: true`, `index.html:2036`); qualquer XSS lê o token. A
  mitigação efetiva é **eliminar o XSS (C1) + CSP (A1)**. Para o SaaS, avaliar
  padrão de sessão via cookie/backend.

### A3 — Pinar CDNs / SRI ou servir libs localmente  🟠 ALTO
`index.html:10-11`: `supabase-js@2` (versão flutuante) e `chart.js@4.4.1`, sem
`integrity`. CDN comprometido = script com acesso total à sessão e aos dados.

- **Correção:** pinar versão exata + `integrity="sha384-..."` +
  `crossorigin="anonymous"` nas duas tags. Alternativa/ideal p/ SaaS: servir as
  libs localmente no próprio domínio.

### M2 / M3 / M4 — CORS, captcha/rate limit, mensagens de erro  🟡 MÉDIO
- **M2 — CORS `*` na Edge Function** (`supabase/functions/invite-member/index.ts:10`):
  mitigado por exigir JWT, mas permite qualquer origem chamar com token roubado.
  Restringir `Access-Control-Allow-Origin` ao domínio do app.
- **M3 — Login sem captcha/rate limit próprio:** habilitar proteção de brute
  force/captcha no Supabase Auth; adicionar rate limit por solicitante na Edge
  Function (limitar convites/min).
- **M4 — Mensagens de erro cruas ao usuário** (`toast('❌ ' + error.message)`):
  vaza detalhes internos (colunas, constraints). Mensagens genéricas ao usuário;
  detalhe só no `console`. Relacionado: ~49 async sem try/catch e ~77 queries
  sem checagem de erro (débitos #2 e #3).

### LGPD — Política de privacidade e base legal  🟡 (obrigatório p/ SaaS)
O sistema trata dados pessoais sensíveis (CPF, endereço, telefone, e-mail,
cargos, frequência, financeiro por membro) sem política de privacidade nem base
legal declarada. No SaaS multi-loja isso passa a ser obrigatório: política de
privacidade, definição de controlador/operador, minimização e retenção de dados.
Positivo: hoje não há trackers/cookies de terceiros.

---

## Checklist — Bloqueia SaaS

Marcar todos antes de iniciar qualquer fase do SaaS multi-loja:

- [x] **RLS confirmado tabela por tabela** no Supabase (C2) — 2026-07-03: RLS
      ativo nas 21 tabelas; 4 exposições anônimas críticas + 1 alta corrigidas
      via SQL. Resta o scoping por `loja_id` (item médio), que é parte da
      construção do SaaS (Fase 1/3), não pré-requisito da loja única.
- [ ] **XSS corrigido e testado** (C1) — `_esc()` aplicado nos campos livres;
      validado com payload real (`<img src=x onerror=...>`) sem execução.
- [ ] **URLs sanitizadas** (M1) — esquema validado; `javascript:` bloqueado.
- [ ] **Headers/CSP avaliados sem quebrar o app** (A1/A2) — CSP via meta ativa
      e app 100% funcional; plano de Cloudflare definido para o SaaS.
- [ ] **Política LGPD mínima criada** — política de privacidade + base legal
      publicadas.

### Recomendado (não bloqueia, fazer antes do SaaS)
- [ ] A3 — SRI + pin de versões dos CDNs.
- [ ] M2 — CORS da Edge Function restrito ao domínio.
- [ ] M3 — captcha/rate limit no login e na Edge Function.
- [ ] M4 — mensagens de erro genéricas ao usuário.

---

## Fora de escopo agora
- Não rotacionar chaves (sem evidência de vazamento).
- Não iniciar refatoração ampla (arquivo monolítico, débitos técnicos de
  qualidade) — tratar separadamente dos bloqueadores de segurança.

*Referências: `docs/INCIDENT-2026-05-11-session-takeover.md`,
`debitos-tecnicos-v2.md`, auditoria de 2026-07-02.*
