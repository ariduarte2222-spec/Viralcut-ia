# ViralCut AI

Editor de vídeos com IA para TikTok, Reels e Shorts. Você envia um vídeo bruto; o servidor transcreve, escolhe os melhores momentos, corta pausas, cria legendas animadas palavra por palavra, gráficos ligados ao que foi dito, zooms e áudio melhorado, e renderiza um MP4 de verdade com FFmpeg.

## Rodar

Requisitos: **Node 22.6+**, **FFmpeg** (com `libx264`, `libass`) e fontes Montserrat/Poppins/Inter instaladas.

```bash
cp .env.example .env     # opcional: preencha as chaves
npm start                # http://localhost:4000
```

Ou com Docker: `docker build -t viralcut . && docker run -p 4000:4000 -v viralcut-data:/data --env-file .env viralcut`

Não há dependências npm: o servidor usa só o Node e o FFmpeg.

## Hospedagem (importante)

O backend **não roda só no Netlify**: ele precisa de um servidor Node sempre ligado, com FFmpeg, disco e CPU para renderizar por minutos. Duas formas:

**A) Tudo em um servidor (mais simples).** Railway, Render, Fly.io ou VPS, usando o `Dockerfile`. O mesmo processo entrega interface e API. Monte um volume em `/data` e defina as variáveis do `.env.example`.

**B) Interface no Netlify + backend em outro lugar.**
1. Suba o backend como em (A) e anote a URL pública (ex.: `https://viralcut-api.up.railway.app`).
2. No backend, defina `CORS_ORIGIN=https://seu-site.netlify.app`.
3. Em `web/index.html`, troque `window.VIRALCUT_API = ''` pela URL do backend (sem barra no final).
4. No Netlify, publique a pasta `web/` (sem build). O arquivo `web/_redirects` já faz as rotas `/job/:id` voltarem ao `index.html`.

Testado localmente com interface e backend em portas diferentes (origens distintas); não foi testado num deploy real no Netlify.

## Banco de dados (opcional)

`schema.sql` é o modelo Postgres/Supabase equivalente ao que o servidor guarda hoje em arquivos JSON (`DATA_DIR/jobs/<id>/job.json`). O servidor **ainda não usa** esse banco: o schema serve para migrar quando houver contas de usuário, cobrança e vários servidores de renderização. Não foi executado contra um Postgres real.

## O que precisa de chave (e o que acontece sem ela)

| Recurso | Configurar | Sem isso |
|---|---|---|
| Transcrição (base de legendas, destaques, gráficos, cortes por conteúdo) | `OPENAI_API_KEY` **ou** instalar `faster-whisper` | **Modo demonstração** (faixa amarela na tela) |
| Planejamento por modelo de linguagem | `ANTHROPIC_API_KEY` | Regras heurísticas locais |
| B-roll | `PEXELS_API_KEY` | Sem B-roll |

**Modo demonstração:** não há IA de fala. O vídeo é de fato editado (silêncios removidos, zoom, cor, áudio normalizado), mas sem legendas, destaques, gráficos ou B-roll. A interface e cada etapa do processamento informam isso; nada é simulado.

## Como funciona

```
upload ─▶ ffprobe + silencedetect ─▶ transcrição (palavra a palavra)
       ─▶ planejador (LLM ou heurística): frases → pontuação → trechos
       ─▶ plano de edição (JSON): trechos, zooms, legendas, gráficos, B-roll, áudio
       ─▶ FFmpeg (filter_complex + ASS): prévia 540p ─▶ editor ─▶ exportação 720p/1080p/4K
```

O **plano de edição** (`server/types.ts › EditPlan`) é o contrato central. O editor altera o plano, o servidor valida (`lib/sanitize.ts`) e renderiza de novo. Todos os tempos do plano ficam no tempo do vídeo original, então mexer nos cortes não desalinha legendas e gráficos.

- **Gráficos só a partir do que foi dito.** Números citados viram destaque 3D; 2–4 valores na mesma unidade (ex.: 12% × 6%) viram barras; perguntas curtas viram callout. Cada gráfico guarda o motivo (`reason`).
- **Estilos** (`pipeline/styles.ts`): ritmo de cortes, zoom, legendas, cor, efeitos sonoros, B-roll. "Surpreenda-me" escolhe pelo tema detectado e pela velocidade de fala.
- **Fila** (`lib/queue.ts`): em processo, com concorrência configurável. Para escalar, troque por BullMQ/SQS mantendo a interface.
- **Provedores substituíveis:** `providers/transcription.ts` (`Transcriber`), `providers/planner-llm.ts` (`LlmPlanner`), `providers/broll.ts` (`BrollProvider`). Para trocar de serviço, implemente o tipo e registre na função `resolve…`.

## API

`GET /api/config` · `POST /api/uploads` (corpo = arquivo, header `x-filename`) · `POST /api/jobs` · `GET /api/jobs/:id` · `GET /api/jobs/:id/events` (SSE) · `PATCH /api/jobs/:id/clips/:clip/plan` · `POST …/restyle` · `POST …/export` · `POST /api/music`

## Testes

```bash
python3 tests/make-sample.py /tmp/vc            # vídeo sintético + transcrição de TESTE
TRANSCRIPTION_PROVIDER=fixture TRANSCRIPT_FIXTURE=/tmp/vc/transcript.fixture.json PORT=4010 npm start
node tests/smoke-test.mjs /tmp/vc/sample.mp4    # upload → job → prévia
node tests/edit-export-test.mjs                 # edição, restyle, exportação
NODE_PATH=<node_modules do playwright> node tests/browser-test.cjs /tmp/vc/sample.mp4   # interface no Chromium
```

## Limitações conhecidas

- A stack pedida originalmente (Next.js, React, Tailwind, Framer Motion, Remotion) **não foi usada**: o ambiente de desenvolvimento não tinha acesso ao npm. A interface é JavaScript puro (ES modules) e a composição é feita por FFmpeg + legendas ASS, não por Remotion.
- 4K só é liberado quando o vídeo de origem tem pelo menos 3000 px no lado maior (sem upscale falso).
- A transcrição com OpenAI/Whisper local, o planejador Claude e o Pexels estão implementados, mas **não puderam ser exercitados** sem chaves/rede; foram testados apenas o caminho de teste (fixture) e o modo demonstração.
- Os efeitos sonoros e as músicas incluídas são sintéticos (gerados por FFmpeg). Você pode enviar suas próprias músicas.
- A análise de vídeo é por áudio/transcrição; não há visão computacional sobre os quadros.
- Sem autenticação, cobrança ou multiusuário. Os jobs ficam em disco (`DATA_DIR`).
