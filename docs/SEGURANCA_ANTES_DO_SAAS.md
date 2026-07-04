# Plano de Segurança Antes do SaaS

**Status:** 🚫 BLOQUEIA a implantação/início do SaaS multi-loja
**Criado em:** 2026-07-02
**Atualizado em:** 2026-07-03 — C1 (XSS) e M1 (URLs) resolvidos e testados;
faltam C2 (RLS, verificação pendente de merge), A1/A2 (CSP) e LGPD.
**Base:** auditoria de segurança read-only do Mestre Virtual (mestrevirtual.com.br)
**Projeto Supabase:** trwhvecssvbxklqsbzsc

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

### C2 — Confirmar RLS em TODAS as tabelas centrais  🔴 CRÍTICO
Como a chave do cliente é pública, o RLS no Postgres é a única fronteira de
segurança real. As migrations do repo cobrem as tabelas **financeiras**, mas o
estado de RLS das tabelas centrais **não está no código** — só dá para
confirmar no painel do Supabase.

- **Tabelas a verificar uma a uma:** `membros`, `presencas`, `sessoes`,
  `eventos`, `atas`, `financas`, `trabalhos`, `comissoes`, `legislacao`,
  `usuarios`, `configuracoes`, `acessos_log`, `solicitacoes_edicao`
  (+ conferir se surgiram outras).
- **Como:** Supabase → Database → Tables → confirmar "RLS enabled" e que cada
  tabela tem policies de SELECT/INSERT/UPDATE/DELETE adequadas ao papel.
- **Impacto se falhar:** qualquer tabela sem RLS = leitura/escrita/exclusão
  arbitrária de dados pessoais (CPF, endereço, telefone, e-mail) e financeiros
  por qualquer pessoa na internet com a chave pública.
- **Dono:** Denis (acesso ao painel). Claude pode guiar tabela a tabela.

### C1 — Corrigir XSS armazenado (campos renderizados sem `_esc()`)  ✅ RESOLVIDO
~135 interpolações de campos vindos do banco dentro de `innerHTML` sem escape.
O helper `_esc()` existe e é correto (`index.html:2344`), mas não era aplicado em
muitos pontos. Já documentado como débito crítico #1 em `debitos-tecnicos-v2.md`.

- **Impacto (era):** membro grava `<img src=x onerror=...>` no próprio nome/
  observações; script roda no navegador de quem visualiza (ex.: Secretário/
  Venerável). Combinado com o token de sessão em `localStorage` (A2), resultaria
  em **tomada de conta** de usuário mais privilegiado.
- **✅ Correção aplicada (2026-07-03):** `_esc()` aplicado em toda interpolação de
  campo do banco em HTML, módulo a módulo — membros, frequência, financeiro,
  eventos/atas, trabalhos/comissões/legislação, impressão/relatórios e config da
  loja (PRs #25). Handlers `onclick` com dados do membro migrados para `data-*`
  + `dataset`. `src=`/`href=` de campos do banco escapados.
- **✅ Testado com payload real (2026-07-03):** re-verificação com Playwright
  dirigindo as funções de render reais com `<img src=x onerror=...>`. Encontrou e
  corrigiu lacunas que a varredura por padrão `${campo}` não pegou — concatenação
  de endereço na ficha, células de relatório (`getCelula`/`getCelP`) e card de
  visitante (PR #27). Resultado final: **`__XSS__=0`** em `abrirFichaMembro`,
  `mostrarRelMembros`, `atualizarColsRel`, `imprimirRelMembros` e no card de
  certificado de visitante; payload aparece como texto literal (`&lt;img…&gt;`),
  sem elemento vivo/handler executando; badges/foto/`<strong>` seguem como HTML.
- **Nota:** a base (`_esc()`, lista principal de membros, `_campoFichaRel`) já
  estava correta; faltava cobertura nos padrões de concatenação/funções de célula.

### M1 — Validar URLs controladas pelo usuário (bloquear `javascript:`)  ✅ RESOLVIDO
`href` recebia URLs vindas do banco sem validar o esquema — um valor
`javascript:...` gravado como `arquivo_url`/`url_externa`/`comprovante_url` viraria
XSS ao clicar.

- **✅ Correção aplicada (2026-07-03, PR #26):** novo helper `_safeUrl()` só
  renderiza como link URLs que começam com `http://` ou `https://` (senão retorna
  vazio e o link não é renderizado). Aplicado em Atas (`arquivo_url`), Visitas
  (`comprovante_url`), Trabalhos (`url_arquivo`) e Legislação (`url_arquivo`/
  `url_externa`, na tabela, card e modal). A gravação do link externo da
  Legislação também valida o esquema. `foto_url`/logo em `src=` escapados.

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

- [ ] **RLS confirmado tabela por tabela** no Supabase (C2) — todas as tabelas
      centrais com RLS ativo e policies adequadas. _(Verificação feita na branch
      `docs/c2-rls-verificado`, pendente de merge — confirmar e mesclar.)_
- [x] **XSS corrigido e testado** (C1) — `_esc()` aplicado nos campos livres;
      validado com payload real (`<img src=x onerror=...>`) sem execução.
      _(PRs #25 e #27; re-verificado com Playwright em 2026-07-03, `__XSS__=0`.)_
- [x] **URLs sanitizadas** (M1) — esquema validado; `javascript:` bloqueado.
      _(PR #26; helper `_safeUrl()`.)_
- [ ] **Headers/CSP avaliados sem quebrar o app** (A1/A2) — CSP via meta ativa
      e app 100% funcional; plano de Cloudflare definido para o SaaS. _(Próximo.)_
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
