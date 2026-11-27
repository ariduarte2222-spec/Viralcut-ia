-- ViralCut AI — schema PostgreSQL (compatível com Supabase)
--
-- IMPORTANTE: a versão atual do servidor guarda jobs em arquivos JSON dentro de DATA_DIR
-- (ver server/jobs.ts). Este schema é o modelo de dados equivalente para migrar a um banco
-- quando o app virar multiusuário/SaaS. Ele espelha server/types.ts (Job, ClipRecord, EditPlan, RenderRecord).
-- Os arquivos de vídeo continuam em disco/S3; o banco guarda só metadados e o plano de edição.

create extension if not exists pgcrypto;

-- ---------- enums ----------
create type job_status    as enum ('queued', 'running', 'ready', 'failed');
create type step_id       as enum ('analyze', 'transcribe', 'highlights', 'visuals', 'effects', 'render');
create type step_status   as enum ('pending', 'running', 'done', 'skipped', 'failed');
create type edit_style    as enum ('viral-podcast', 'documentary', 'educational', 'commercial', 'cinematic', 'tiktok-viral');
create type aspect_ratio  as enum ('9:16', '16:9', '1:1');
create type render_kind   as enum ('preview', 'export');
create type render_status as enum ('queued', 'rendering', 'ready', 'failed');

-- ---------- utilitário ----------
create or replace function set_updated_at() returns trigger language plpgsql as $$
begin
  new.updated_at = now();
  return new;
end $$;

-- ---------- uploads (vídeo original) ----------
create table uploads (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid references auth.users (id) on delete cascade,   -- remova a FK se não usar Supabase Auth
  filename      text        not null,
  storage_path  text        not null,                                -- caminho no disco ou chave no S3
  size_bytes    bigint      not null check (size_bytes > 0),
  duration_s    numeric(10,3) not null check (duration_s > 0),
  width         integer     not null check (width > 0),
  height        integer     not null check (height > 0),
  fps           numeric(6,2) not null,
  has_audio     boolean     not null,
  created_at    timestamptz not null default now()
);
create index uploads_user_idx on uploads (user_id, created_at desc);

-- ---------- jobs (um pedido de edição) ----------
create table jobs (
  id             uuid primary key default gen_random_uuid(),
  user_id        uuid references auth.users (id) on delete cascade,
  upload_id      uuid not null references uploads (id) on delete cascade,
  status         job_status  not null default 'queued',
  progress       numeric(4,3) not null default 0 check (progress between 0 and 1),
  -- pedido do usuário
  req_style      text        not null default 'auto' check (req_style = 'auto' or req_style in
                   ('viral-podcast','documentary','educational','commercial','cinematic','tiktok-viral')),
  req_prompt     text        not null default '' check (char_length(req_prompt) <= 600),
  req_length_s   integer     check (req_length_s is null or req_length_s between 5 and 600),  -- null = vídeo completo
  req_clips      smallint    not null default 1 check (req_clips between 1 and 5),
  req_aspect     aspect_ratio not null default '9:16',
  -- resultado do pipeline
  style_chosen   edit_style,
  topic          text,
  -- modo em que rodou (nada é simulado: demo = sem transcrição)
  mode_demo      boolean     not null default false,
  mode_info      jsonb       not null default '{}'::jsonb,   -- {transcription, planner, broll, warnings[]}
  error          text,
  created_at     timestamptz not null default now(),
  updated_at     timestamptz not null default now()
);
create index jobs_user_idx   on jobs (user_id, created_at desc);
create index jobs_status_idx on jobs (status) where status in ('queued', 'running');
create trigger jobs_updated before update on jobs for each row execute function set_updated_at();

-- ---------- etapas exibidas na tela de processamento ----------
create table job_steps (
  job_id   uuid        not null references jobs (id) on delete cascade,
  step     step_id     not null,
  status   step_status not null default 'pending',
  detail   text,
  primary key (job_id, step)
);

-- ---------- transcrição (palavra a palavra) ----------
create table transcripts (
  job_id    uuid primary key references jobs (id) on delete cascade,
  language  text  not null,
  provider  text  not null,                 -- openai | local | fixture
  words     jsonb not null                  -- [{text, start, end}] em segundos do vídeo original
);

-- ---------- cortes (clips) e plano de edição ----------
create table clips (
  id          uuid primary key default gen_random_uuid(),
  job_id      uuid not null references jobs (id) on delete cascade,
  position    smallint not null default 0,
  title       text     not null,
  ranges      jsonb    not null,            -- trechos escolhidos pela IA [{start,end}], base do "refazer com outro estilo"
  plan        jsonb    not null,            -- EditPlan: segments, captions, graphics, broll, captionStyle, audio, sfx...
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index clips_job_idx on clips (job_id, position);
create trigger clips_updated before update on clips for each row execute function set_updated_at();

-- ---------- renderizações (prévias e exportações) ----------
create table renders (
  id            uuid primary key default gen_random_uuid(),
  clip_id       uuid not null references clips (id) on delete cascade,
  kind          render_kind   not null,
  aspect        aspect_ratio  not null,
  resolution    smallint      not null check (resolution in (540, 720, 1080, 2160)),   -- lado menor em px
  width         integer       not null,
  height        integer       not null,
  status        render_status not null default 'queued',
  progress      numeric(4,3)  not null default 0 check (progress between 0 and 1),
  storage_path  text,                        -- preenchido quando status = 'ready'
  error         text,
  plan_snapshot jsonb,                       -- plano exato usado (exportação = o que o usuário via ao clicar)
  created_at    timestamptz   not null default now(),
  finished_at   timestamptz
);
create index renders_clip_idx on renders (clip_id, created_at desc);
create index renders_active_idx on renders (status) where status in ('queued', 'rendering');

-- ---------- biblioteca de músicas enviadas pelo usuário ----------
create table music_tracks (
  id            uuid primary key default gen_random_uuid(),
  user_id       uuid references auth.users (id) on delete cascade,
  name          text   not null,
  storage_path  text   not null,
  created_at    timestamptz not null default now()
);

-- ---------- segurança por linha (Supabase) ----------
-- Cada usuário só enxerga o que é dele. O servidor de renderização deve usar a service_role key (ignora RLS).
alter table uploads      enable row level security;
alter table jobs         enable row level security;
alter table job_steps    enable row level security;
alter table transcripts  enable row level security;
alter table clips        enable row level security;
alter table renders      enable row level security;
alter table music_tracks enable row level security;

create policy uploads_owner on uploads for all using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy jobs_owner    on jobs    for all using (user_id = auth.uid()) with check (user_id = auth.uid());
create policy music_owner   on music_tracks for all using (user_id = auth.uid()) with check (user_id = auth.uid());

create policy steps_owner on job_steps   for select using (exists (select 1 from jobs j where j.id = job_id and j.user_id = auth.uid()));
create policy tr_owner    on transcripts for select using (exists (select 1 from jobs j where j.id = job_id and j.user_id = auth.uid()));
create policy clips_owner on clips       for all using (exists (select 1 from jobs j where j.id = job_id and j.user_id = auth.uid()))
                                         with check (exists (select 1 from jobs j where j.id = job_id and j.user_id = auth.uid()));
create policy renders_owner on renders   for select using (exists (select 1 from clips c join jobs j on j.id = c.job_id where c.id = clip_id and j.user_id = auth.uid()));
