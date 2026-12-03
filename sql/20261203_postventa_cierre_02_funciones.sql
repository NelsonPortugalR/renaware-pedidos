-- Post venta: funciones para el estado del mensaje, la respuesta, el cierre y la oportunidad.
-- Una sola implementación del estado del mensaje (crm_gestion_estado_int) que usan la página, la carga en lote y el bot.

-- Reemplaza un ancla que debe aparecer exactamente una vez (si no, se detiene sin cambiar nada).
create or replace function pg_temp.reemplazar_uno(p_def text, p_ancla text, p_nuevo text) returns text language plpgsql as $$
declare n int := (length(p_def) - length(replace(p_def, p_ancla, ''))) / greatest(length(p_ancla), 1);
begin
  if n <> 1 then raise exception 'El ancla aparece % veces: %', n, left(p_ancla, 80); end if;
  return replace(p_def, p_ancla, p_nuevo);
end $$;

-- 1) Estado del mensaje directo o del video, y respuesta del cliente (con su hora). Mantiene el resultado en línea:
--    con respuesta = contestó (o pidió visita / no desea); sin respuesta = no contesta (salvo número errado).
--    Una respuesta implica que el mensaje llegó: si estaba «enviado» o «no entregado», pasa a «leído».
create or replace function public.crm_gestion_estado_int(p_id bigint, p_datos jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare g crm_gestiones; v_ent text; v_ent_en timestamptz; v_res text; v_res_en timestamptz; t text;
begin
  select * into g from crm_gestiones where id = p_id and not anulado;
  if g.id is null then raise exception 'La gestión ya no existe'; end if;
  if g.canal <> 'whatsapp' then raise exception 'El estado del mensaje y la respuesta van solo en mensajes y videos'; end if;
  v_ent := g.entrega; v_ent_en := g.entrega_en; v_res := g.respuesta; v_res_en := g.respuesta_en;
  if p_datos ? 'entrega' then
    t := nullif(btrim(coalesce(p_datos->>'entrega', '')), '');
    v_ent := coalesce(crm_g_entrega(t), case when t is null then 'enviado' end);
    if v_ent is null then raise exception 'Estado del mensaje no válido: % (enviado, entregado, leído o no entregado)', t; end if;
    if v_ent is distinct from g.entrega then
      v_ent_en := coalesce(crm_ts(p_datos->>'entrega_en'), case when g.entrega is null then g.fecha else now() end);
    elsif p_datos ? 'entrega_en' then v_ent_en := coalesce(crm_ts(p_datos->>'entrega_en'), v_ent_en);
    end if;
  elsif p_datos ? 'entrega_en' then v_ent_en := coalesce(crm_ts(p_datos->>'entrega_en'), v_ent_en);
  end if;
  if p_datos ? 'respuesta' then
    t := nullif(btrim(coalesce(p_datos->>'respuesta', '')), '');
    v_res := crm_g_respuesta(t);
    if v_res is null and t is not null and crm_g_clave(t) not in ('sin_respuesta', 'sin_respuesta_aun', 'no_contesta', 'ninguna', 'no') then
      raise exception 'Respuesta no válida: % (ok gracias, respondió, pidió visita o no desea)', t;
    end if;
    if v_res is null then v_res_en := null;
    elsif v_res is distinct from g.respuesta then v_res_en := coalesce(crm_ts(p_datos->>'respuesta_en'), now());
    elsif p_datos ? 'respuesta_en' then v_res_en := coalesce(crm_ts(p_datos->>'respuesta_en'), v_res_en);
    end if;
  elsif p_datos ? 'respuesta_en' and v_res is not null then v_res_en := coalesce(crm_ts(p_datos->>'respuesta_en'), v_res_en);
  end if;
  if v_ent_en > now() + interval '1 day' or v_res_en > now() + interval '1 day' then raise exception 'La fecha no puede ser futura'; end if;
  if v_res is not null and coalesce(v_ent, 'enviado') in ('enviado', 'no_entregado') then v_ent := 'leido'; v_ent_en := coalesce(v_res_en, v_ent_en); end if;
  update crm_gestiones x set
    entrega = coalesce(v_ent, 'enviado'), entrega_en = coalesce(v_ent_en, x.fecha), respuesta = v_res, respuesta_en = v_res_en,
    resultado = case v_res when 'pidio_visita' then 'pidio_visita' when 'no_desea' then 'no_desea' when 'ok_gracias' then 'contesto' when 'respondio' then 'contesto'
                  else case when x.resultado in ('contesto', 'pidio_visita', 'no_desea') then 'no_contesta' else x.resultado end end,
    editado_en = case when x.created_at < now() - interval '5 seconds' then now() else x.editado_en end
   where x.id = p_id returning * into g;
  return jsonb_build_object('id', g.id, 'cliente_id', g.cliente_id, 'tipo', g.tipo, 'entrega', g.entrega, 'respuesta', g.respuesta, 'resultado', g.resultado);
end $$;
revoke all on function public.crm_gestion_estado_int(bigint, jsonb) from public, anon, authenticated;

-- 2) Al registrar (página, lote o bot): el mensaje o video nace «enviado» salvo que diga otra cosa; la respuesta, si viene.
do $$
declare d text;
begin
  d := pg_get_functiondef('public.crm_gestiones_registrar_int(jsonb,text,text,text,uuid)'::regprocedure);
  if position('crm_gestion_estado_int' in d) = 0 then
    d := pg_temp.reemplazar_uno(d,
$a$      ins := ins + 1;
      ids := ids || jsonb_build_object('fila', i, 'id', v_id, 'que', 'gestion');$a$,
$b$      if v_canal = 'whatsapp' then
        -- estado del mensaje (enviado, entregado, leído, no entregado) y respuesta del cliente, con su hora
        perform crm_gestion_estado_int(v_id, jsonb_strip_nulls(jsonb_build_object(
          'entrega', coalesce(nullif(btrim(coalesce(f->>'entrega', f->>'estado_mensaje', '')), ''), 'enviado'),
          'entrega_en', coalesce(f->>'entrega_en', v_fecha::text),
          'respuesta', coalesce(nullif(btrim(coalesce(f->>'respuesta', '')), ''),
                                case v_res when 'contesto' then 'respondio' when 'pidio_visita' then 'pidio_visita' when 'no_desea' then 'no_desea' end),
          'respuesta_en', coalesce(f->>'respuesta_en', v_fecha::text))));
      elsif nullif(btrim(coalesce(f->>'entrega', f->>'respuesta', '')), '') is not null then
        raise exception 'El estado del mensaje y la respuesta van solo en mensajes y videos';
      end if;
      ins := ins + 1;
      ids := ids || jsonb_build_object('fila', i, 'id', v_id, 'que', 'gestion');$b$);
    execute d;
  end if;
end $$;

-- 3) Al corregir una gestión: también el estado del mensaje y la respuesta.
do $$
declare d text;
begin
  d := pg_get_functiondef('public.crm_gestion_editar(bigint,jsonb)'::regprocedure);
  if position('crm_gestion_estado_int' in d) = 0 then
    d := pg_temp.reemplazar_uno(d,
$a$  return jsonb_build_object('id', g.id, 'cliente_id', g.cliente_id, 'tipo', g.tipo);$a$,
$b$  if (p_datos ?| array['entrega', 'entrega_en', 'respuesta', 'respuesta_en']) or (g.canal = 'whatsapp' and p_datos ? 'resultado') then
    -- una página vieja que solo manda el resultado: la respuesta se deduce sin perder un «ok, gracias» ya anotado
    perform crm_gestion_estado_int(p_id, case when p_datos ? 'respuesta' or not p_datos ? 'resultado' then p_datos
      else p_datos || jsonb_build_object('respuesta', case g.resultado when 'contesto' then coalesce(case when g.respuesta in ('ok_gracias', 'respondio') then g.respuesta end, 'respondio')
                                                                         when 'pidio_visita' then 'pidio_visita' when 'no_desea' then 'no_desea' else '' end) end);
  end if;
  return jsonb_build_object('id', g.id, 'cliente_id', g.cliente_id, 'tipo', g.tipo);$b$);
    execute d;
  end if;
end $$;

-- 4) El bot avisa en qué quedó un mensaje (o la respuesta) por el id de la gestión o por el id del mensaje (call_id).
create or replace function public.crm_bot_entrega(p_clave text, p_filas jsonb)
returns jsonb language plpgsql security definer set search_path = public as $$
declare f jsonb; i int := 0; v_id bigint; ok int := 0; sin jsonb := '[]'::jsonb; err jsonb := '[]'::jsonb;
begin
  if not crm_bot_valida(p_clave) then raise exception 'Clave no valida'; end if;
  if jsonb_typeof(p_filas) is distinct from 'array' then raise exception 'Se espera una lista'; end if;
  if jsonb_array_length(p_filas) > 2000 then raise exception 'Maximo 2000 filas por envio'; end if;
  for f in select * from jsonb_array_elements(p_filas) loop
    i := i + 1;
    begin
      v_id := nullif(regexp_replace(coalesce(f->>'id', f->>'gestion_id', ''), '\D', '', 'g'), '')::bigint;
      if v_id is null and nullif(btrim(coalesce(f->>'call_id', f->>'mensaje_id', '')), '') is not null then
        select g.id into v_id from crm_gestiones g where g.call_id = btrim(coalesce(f->>'call_id', f->>'mensaje_id')) and g.canal = 'whatsapp' and not g.anulado
         order by g.fecha desc, g.id desc limit 1;
      end if;
      if v_id is null then sin := sin || jsonb_build_object('fila', i, 'dato', f); continue; end if;
      perform crm_gestion_estado_int(v_id, f - 'id' - 'gestion_id' - 'call_id' - 'mensaje_id');
      ok := ok + 1;
    exception when others then err := err || jsonb_build_object('fila', i, 'error', sqlerrm);
    end;
  end loop;
  return jsonb_build_object('actualizadas', ok, 'sin_gestion', sin, 'errores', err);
end $$;
revoke all on function public.crm_bot_entrega(text, jsonb) from public;
grant execute on function public.crm_bot_entrega(text, jsonb) to anon, authenticated;

-- 5) Cierre manual, reapertura y oportunidad comercial, por cliente y repuesto. La última marca manda.
create or replace function public.crm_post_marcar(p_cliente uuid, p_tipo text, p_clase text, p_valor text default null, p_nota text default null, p_fecha text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_cli uuid; v_tipo text; v_clase text; v_valor text; v_fecha timestamptz; v_id bigint;
begin
  if auth.uid() is null or not crm_puede('gestionar') then raise exception 'Sin permiso'; end if;
  v_cli := cli_raiz(p_cliente);
  if v_cli is null or not exists (select 1 from crm_pedidos where cliente_id = v_cli) then raise exception 'No se encontró al cliente'; end if;
  v_tipo := crm_g_tipo(p_tipo);
  if not exists (select 1 from crm_reglas r where r.clave = v_tipo and r.tipo_regla = 'ciclo') then raise exception 'Repuesto no válido: %', p_tipo; end if;
  v_clase := lower(btrim(coalesce(p_clase, '')));
  v_valor := nullif(lower(btrim(coalesce(p_valor, ''))), '');
  if v_clase = 'cierre' then
    v_valor := case when crm_g_respuesta(v_valor) = 'ok_gracias' then 'ok_gracias' when crm_g_clave(v_valor) in ('flujo_terminado', 'flujo', 'terminado', 'sin_respuesta') then 'flujo_terminado' end;
    if v_valor is null then raise exception 'Motivo de cierre no válido: «ok, gracias» tras el video o flujo terminado (el cambio hecho se anota con «Cambio hecho»)'; end if;
  elsif v_clase = 'reapertura' then v_valor := null;
  elsif v_clase = 'oportunidad' then
    if v_valor not in ('abierta', 'cerrada') then raise exception 'La oportunidad es abierta o cerrada'; end if;
  else raise exception 'Marca no válida: %', p_clase;
  end if;
  v_fecha := coalesce(crm_ts(p_fecha), now());
  if v_fecha > now() + interval '1 day' then raise exception 'La fecha no puede ser futura'; end if;
  insert into crm_post_marcas (cliente_id, tipo, clase, valor, fecha, nota, origen, created_by)
  values (v_cli, v_tipo, v_clase, v_valor, v_fecha, left(nullif(btrim(coalesce(p_nota, '')), ''), 500), 'portal', auth.uid())
  returning id into v_id;
  return jsonb_build_object('id', v_id, 'cliente_id', v_cli, 'tipo', v_tipo, 'clase', v_clase, 'valor', v_valor);
end $$;
revoke all on function public.crm_post_marcar(uuid, text, text, text, text, text) from public, anon;
grant execute on function public.crm_post_marcar(uuid, text, text, text, text, text) to authenticated;

create or replace function public.crm_post_marca_anular(p_id bigint)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_cli uuid;
begin
  if auth.uid() is null or not crm_puede('gestionar') then raise exception 'Sin permiso'; end if;
  update crm_post_marcas set anulado = true where id = p_id and not anulado returning cliente_id into v_cli;
  if v_cli is null then raise exception 'La marca ya no existe'; end if;
  return jsonb_build_object('id', p_id, 'cliente_id', v_cli, 'anulado', true);
end $$;
revoke all on function public.crm_post_marca_anular(bigint) from public, anon;
grant execute on function public.crm_post_marca_anular(bigint) to authenticated;

-- 6) Duplicados: un video no es duplicado de un mensaje del mismo minuto, ni el mensaje repetido del que no se entregó.
do $$
declare d text;
begin
  d := pg_get_functiondef('public.crm_gestiones_registrar_int(jsonb,text,text,text,uuid)'::regprocedure);
  if position('g.video = v_video' in d) = 0 then
    d := pg_temp.reemplazar_uno(d, $a$and g.intento is not distinct from v_int::smallint$a$,
$b$and g.intento is not distinct from v_int::smallint
                      -- un video no es duplicado de un mensaje, ni un mensaje repetido del que no se entregó
                      and g.video = v_video and (v_canal <> 'whatsapp' or coalesce(g.entrega, 'enviado') = coalesce(crm_g_entrega(f->>'entrega'), 'enviado'))$b$);
    execute d;
  end if;
end $$;
