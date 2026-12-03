-- Post venta: cierre por cliente y repuesto, estado del mensaje directo, respuesta del cliente y oportunidad comercial.
-- Todo aditivo (columnas y tablas nuevas): nada se borra, retirar es marcar (anulado).

-- 1) En cada mensaje o video: en qué quedó (enviado, entregado, leído, no entregado) y la respuesta del cliente con su hora.
alter table public.crm_gestiones add column if not exists entrega text;
alter table public.crm_gestiones add column if not exists entrega_en timestamptz;
alter table public.crm_gestiones add column if not exists respuesta text;
alter table public.crm_gestiones add column if not exists respuesta_en timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'crm_gestiones_entrega_check') then
    alter table public.crm_gestiones add constraint crm_gestiones_entrega_check
      check (entrega is null or entrega in ('enviado', 'entregado', 'leido', 'no_entregado'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'crm_gestiones_respuesta_check') then
    alter table public.crm_gestiones add constraint crm_gestiones_respuesta_check
      check (respuesta is null or respuesta in ('ok_gracias', 'respondio', 'pidio_visita', 'no_desea'));
  end if;
end $$;

-- 2) Marcas por cliente y repuesto: cierre manual (con motivo), reapertura y oportunidad comercial (abierta / cerrada).
--    La última marca manda. El cierre automático no se guarda: lo calcula crm_acciones() con los pasos.
create table if not exists public.crm_post_marcas (
  id bigint generated always as identity primary key,
  cliente_id uuid not null,
  tipo text not null,
  clase text not null,
  valor text,
  fecha timestamptz not null default now(),
  nota text,
  origen text not null default 'portal',
  anulado boolean not null default false,
  created_by uuid default auth.uid(),
  created_at timestamptz not null default now(),
  constraint crm_post_marcas_valor_check check (
       (clase = 'cierre' and valor in ('ok_gracias', 'flujo_terminado'))
    or (clase = 'reapertura' and valor is null)
    or (clase = 'oportunidad' and valor in ('abierta', 'cerrada'))),
  constraint crm_post_marcas_nota_check check (char_length(nota) <= 500),
  constraint crm_post_marcas_origen_check check (origen in ('portal', 'bot', 'campana'))
);
create index if not exists crm_post_marcas_cli on public.crm_post_marcas (cliente_id, tipo);
alter table public.crm_post_marcas enable row level security;
do $$ begin
  if not exists (select 1 from pg_policies where tablename = 'crm_post_marcas' and policyname = 'crm_post_marcas_ver') then
    create policy crm_post_marcas_ver on public.crm_post_marcas for select to authenticated
      using ((auth.jwt() ->> 'email') = any (array['CORREO_OFICINA_1', 'CORREO_OFICINA_2']));
  end if;
end $$;
grant select on public.crm_post_marcas to authenticated;

-- 3) Normalizadores (mismo estilo que crm_g_canal / crm_g_resultado)
create or replace function public.crm_g_entrega(p text) returns text language sql immutable set search_path = public as $$
  select case when k in ('enviado', 'enviada', 'sent', '1', 'un_check', 'check') then 'enviado'
              when k in ('entregado', 'entregada', 'delivered', '2', 'doble_check') then 'entregado'
              when k in ('leido', 'leida', 'read', 'visto', 'azul', 'check_azul') then 'leido'
              when k in ('no_entregado', 'no_entregada', 'failed', 'fallido', 'fallo', 'undelivered', 'error', 'no_llego') then 'no_entregado'
              else null end
    from (select public.crm_g_clave(p) k) s
$$;
create or replace function public.crm_g_respuesta(p text) returns text language sql immutable set search_path = public as $$
  select case when k in ('ok_gracias', 'ok', 'gracias', 'ok_gracias_tras_video', 'agradecio', 'listo') then 'ok_gracias'
              when k in ('respondio', 'contesto', 'otra', 'otra_respuesta', 'pregunta') then 'respondio'
              when k in ('pidio_visita', 'pide_visita', 'visita', '1') then 'pidio_visita'
              when k in ('no_desea', 'no_quiere', 'no_usa', '2') then 'no_desea'
              else null end
    from (select public.crm_g_clave(p) k) s
$$;

-- 4) Nombre de quien hizo algo (perfil de la oficina o, si no tiene, la parte del correo antes de la @)
create or replace function public.crm_quien(p uuid) returns text language sql stable security definer set search_path = public as $$
  select case when p is null then null else
    coalesce((select nullif(btrim(x.nombre), '') from public.perfiles x where x.user_id = p limit 1),
             (select split_part(u.email, '@', 1) from auth.users u where u.id = p), 'oficina') end
$$;
revoke all on function public.crm_quien(uuid) from public, anon;
grant execute on function public.crm_quien(uuid) to authenticated;

-- 5) Lo ya anotado: el estado del mensaje sale de la nota (todas dicen «entregado» o «leído» cuando se supo);
--    la respuesta, del resultado. Solo una (un «muchas gracias» tras el video, gestión 47) es un «ok, gracias».
update public.crm_gestiones set
  entrega = case when nota ~* 'no (se )?entreg|no lleg' then 'no_entregado'
                 when nota ~* 'le[ií]d[oa]|lo ley[oó]|ley[oó]' then 'leido'
                 when nota ~* 'entregad' then 'entregado'
                 else 'enviado' end,
  entrega_en = fecha
 where canal = 'whatsapp' and entrega is null;
update public.crm_gestiones set
  respuesta = case resultado when 'pidio_visita' then 'pidio_visita' when 'no_desea' then 'no_desea' else 'respondio' end,
  respuesta_en = fecha
 where canal = 'whatsapp' and respuesta is null and resultado in ('contesto', 'pidio_visita', 'no_desea');
update public.crm_gestiones set respuesta = 'ok_gracias'
 where id = 47 and canal = 'whatsapp' and video and respuesta = 'respondio';
