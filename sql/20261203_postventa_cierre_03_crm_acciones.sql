-- crm_acciones(): pasos de la etapa, cierre (motivo, fecha y quién), alerta de mensaje no entregado y oportunidad comercial.
-- Parche por anclas sobre la versión en vivo (cada ancla debe aparecer una sola vez).
--
-- Pasos de la etapa (desde inicio_etapa):
--   llamada  = contestó (o pidió visita, no desea, colgó, número errado) o 4 intentos
--   aviso    = aviso al asesor (no hace falta si es compra propia)
--   video    = video enviado que no quedó «no entregado»
--   mensaje  = mensaje directo entregado o leído (si quedó «no entregado» se repite)
-- Cierre (estado 'cerrado'), en este orden:
--   no_aplica       «ya no aplica» (crm_seguimiento)
--   marca manual    crm_post_marcas clase 'cierre' (ok_gracias / flujo_terminado)
--   ok_gracias      automático: respuesta «ok, gracias» en la etapa
--   flujo_terminado automático: los cuatro pasos completos
--   cambio_hecho    cambio o compra por su cuenta anotados, hasta que falten 90 días para el próximo
-- Una reapertura (crm_post_marcas clase 'reapertura') anula los cierres automáticos anteriores a ella.

create or replace function pg_temp.reemplazar_uno(p_def text, p_ancla text, p_nuevo text) returns text language plpgsql as $$
declare n int := (length(p_def) - length(replace(p_def, p_ancla, ''))) / greatest(length(p_ancla), 1);
begin
  if n <> 1 then raise exception 'El ancla aparece % veces: %', n, left(p_ancla, 80); end if;
  return replace(p_def, p_ancla, p_nuevo);
end $$;

-- lo anotado antes: si el cliente respondió, el mensaje llegó
update public.crm_gestiones set entrega = 'leido', entrega_en = coalesce(respuesta_en, entrega_en)
 where canal = 'whatsapp' and respuesta is not null and entrega in ('enviado', 'no_entregado');

do $$
declare d text;
begin
  d := pg_get_functiondef('public.crm_acciones(date)'::regprocedure);
  if position('cic_pasos' in d) > 0 then return; end if;
  -- gestiones: estado del mensaje y respuesta
  d := pg_temp.reemplazar_uno(d,
$a$g.tanda, g.video, g.celular, g.visita_fecha
         from public.crm_gestiones g where not g.anulado)$a$,
$b$g.tanda, g.video, g.celular, g.visita_fecha,
              g.entrega, g.entrega_en, g.respuesta, g.respuesta_en
         from public.crm_gestiones g where not g.anulado)$b$);
  d := pg_temp.reemplazar_uno(d,
$a$'tanda', g.tanda, 'video', g.video, 'celular', g.celular, 'visita_fecha', g.visita_fecha, 'lote', g.lote)$a$,
$b$'tanda', g.tanda, 'video', g.video, 'celular', g.celular, 'visita_fecha', g.visita_fecha, 'lote', g.lote,
                 'entrega', g.entrega, 'entrega_en', g.entrega_en, 'respuesta', g.respuesta, 'respuesta_en', g.respuesta_en)$b$);
  -- pasos y cierre
  d := pg_temp.reemplazar_uno(d,
$a$
cic_json as ($a$,
$b$
cic_pasos as (
  select c.*,
    (select jsonb_build_object('intentos', greatest(count(*), coalesce(max(g.intento), 0)),
             'contesto', max(g.fecha) filter (where g.resultado in ('pidio_visita', 'no_desea', 'contesto', 'colgo', 'numero_errado')),
             'ultima', max(g.fecha))
       from gp g where g.cliente_id = c.cliente_id and g.tipo = c.tipo and g.canal in ('llamada', 'llamada_auto')
        and (g.fecha at time zone 'America/Lima')::date >= c.inicio) ll,
    (select max(a.fecha) from av a where a.cliente_id = c.cliente_id and a.tipo = c.tipo and (a.fecha at time zone 'America/Lima')::date >= c.inicio) p_aviso,
    (select max(g.fecha) from gp g where g.cliente_id = c.cliente_id and g.tipo = c.tipo and g.canal = 'whatsapp' and g.video
        and coalesce(g.entrega, 'enviado') <> 'no_entregado' and (g.fecha at time zone 'America/Lima')::date >= c.inicio) p_video,
    (select max(coalesce(g.entrega_en, g.fecha)) from gp g where g.cliente_id = c.cliente_id and g.tipo = c.tipo and g.canal = 'whatsapp' and not g.video
        and g.entrega in ('entregado', 'leido') and (g.fecha at time zone 'America/Lima')::date >= c.inicio) p_mensaje,
    (select max(g.fecha) from gp g where g.cliente_id = c.cliente_id and g.tipo = c.tipo and g.canal = 'whatsapp' and not g.video
        and (g.fecha at time zone 'America/Lima')::date >= c.inicio) p_mensaje_env,
    (select jsonb_build_object('id', g.id, 'respuesta', g.respuesta, 'fecha', coalesce(g.respuesta_en, g.fecha))
       from gp g where g.cliente_id = c.cliente_id and g.tipo = c.tipo and g.respuesta is not null and (g.fecha at time zone 'America/Lima')::date >= c.inicio
      order by coalesce(g.respuesta_en, g.fecha) desc, g.id desc limit 1) resp,
    (select max(coalesce(g.respuesta_en, g.fecha)) from gp g where g.cliente_id = c.cliente_id and g.tipo = c.tipo and g.respuesta = 'ok_gracias'
        and (g.fecha at time zone 'America/Lima')::date >= c.inicio) p_ok,
    -- mensaje o video «no entregado» que todavía no se repitió (no hay otro del mismo tipo después)
    (select jsonb_build_object('id', g.id, 'fecha', g.fecha, 'video', g.video, 'entrega_en', g.entrega_en)
       from gp g where g.cliente_id = c.cliente_id and g.tipo = c.tipo and g.canal = 'whatsapp' and g.entrega = 'no_entregado'
        and (g.fecha at time zone 'America/Lima')::date >= c.inicio
        and not exists (select 1 from gp h where h.cliente_id = g.cliente_id and h.tipo = g.tipo and h.canal = 'whatsapp' and h.video = g.video
                           and (h.fecha > g.fecha or (h.fecha = g.fecha and h.id > g.id)) and coalesce(h.entrega, 'enviado') <> 'no_entregado')
      order by g.fecha desc, g.id desc limit 1) alerta_entrega,
    (select jsonb_build_object('id', m.id, 'clase', m.clase, 'valor', m.valor, 'fecha', m.fecha, 'nota', m.nota, 'por', public.crm_quien(m.created_by), 'origen', m.origen)
       from public.crm_post_marcas m where not m.anulado and public.cli_raiz(m.cliente_id) = c.cliente_id and m.tipo = c.tipo and m.clase in ('cierre', 'reapertura')
        and (m.fecha at time zone 'America/Lima')::date >= c.inicio
      order by m.fecha desc, m.id desc limit 1) marca,
    (select jsonb_build_object('id', m.id, 'estado', m.valor, 'fecha', m.fecha, 'nota', m.nota, 'por', public.crm_quien(m.created_by))
       from public.crm_post_marcas m where not m.anulado and public.cli_raiz(m.cliente_id) = c.cliente_id and m.tipo = c.tipo and m.clase = 'oportunidad'
      order by m.fecha desc, m.id desc limit 1) oportunidad
  from cic_calc c
),
cic_cierre as (
  select p.*,
    case
      when p.cerrado then jsonb_build_object('motivo', 'no_aplica', 'fecha', p.noaplica_el, 'origen', 'manual',
             'por', (select public.crm_quien(s.created_by) from public.crm_seguimiento s
                      where not s.anulado and s.tipo = p.tipo and s.modo = 'noaplica' and (s.cliente_id = p.cliente_id or s.n_orden = any (p.ordenes))
                      order by s.created_at desc limit 1))
      when p.marca->>'clase' = 'cierre' then jsonb_build_object('motivo', p.marca->>'valor', 'fecha', p.marca->'fecha', 'origen', 'manual',
             'por', p.marca->'por', 'nota', p.marca->'nota', 'id', p.marca->'id')
      when p.p_ok is not null and p.p_ok > x.reap then jsonb_build_object('motivo', 'ok_gracias', 'fecha', p.p_ok, 'origen', 'auto', 'por', 'automático')
      when x.fin is not null and x.fin > x.reap then jsonb_build_object('motivo', 'flujo_terminado', 'fecha', x.fin, 'origen', 'auto', 'por', 'automático')
      when p.ultimo_cambio is not null and p.ultimo_cambio >= p.base and p.vence - h.h > 90 then
        (select jsonb_build_object('motivo', 'cambio_hecho', 'fecha', p.ultimo_cambio, 'origen', 'manual', 'por', public.crm_quien(s.created_by),
                                   'por_su_cuenta', s.modo = 'por_su_cuenta')
           from public.crm_seguimiento s
          where not s.anulado and s.tipo = p.tipo and s.modo in ('cambio', 'por_su_cuenta') and (s.cliente_id = p.cliente_id or s.n_orden = any (p.ordenes))
          order by public.crm_fecha(s.fecha_gestion) desc, s.created_at desc limit 1)
    end cierre,
    jsonb_build_object(
      'llamada', jsonb_build_object('hecho', x.ll_hecho, 'intentos', coalesce((p.ll->>'intentos')::int, 0), 'contesto', p.ll->'contesto', 'ultima', p.ll->'ultima'),
      'aviso', p.p_aviso, 'aviso_necesario', not coalesce(p.compra_propia, false),
      'video', p.p_video, 'mensaje', p.p_mensaje, 'mensaje_enviado', p.p_mensaje_env,
      'respuesta', p.resp, 'completo', x.fin, 'reabierto', case when x.reap > '-infinity'::timestamptz then x.reap end) pasos
  from cic_pasos p cross join hoy h
  cross join lateral (
    select q.ll_hecho,
           case when q.ll_hecho is not null and (p.p_aviso is not null or coalesce(p.compra_propia, false)) and p.p_video is not null and p.p_mensaje is not null
                then greatest(q.ll_hecho, p.p_aviso, p.p_video, p.p_mensaje) end fin,
           coalesce(case when p.marca->>'clase' = 'reapertura' then (p.marca->>'fecha')::timestamptz end, '-infinity'::timestamptz) reap
      from (select coalesce((p.ll->>'contesto')::timestamptz,
                            case when coalesce((p.ll->>'intentos')::int, 0) >= 4 then (p.ll->>'ultima')::timestamptz end) ll_hecho) q) x
),
cic_json as ($b$);
  d := pg_temp.reemplazar_uno(d, $a$'estado', case when c.cerrado then 'cerrado'$a$, $b$'estado', case when c.cerrado or c.cierre is not null then 'cerrado'$b$);
  d := pg_temp.reemplazar_uno(d, $a$'celular_e164', public.crm_cel_e164(c.celular)) j$a$,
$b$'celular_e164', public.crm_cel_e164(c.celular),
    'cierre', c.cierre, 'pasos', c.pasos, 'alerta_entrega', c.alerta_entrega, 'oportunidad', c.oportunidad) j$b$);
  d := pg_temp.reemplazar_uno(d, $a$  from cic_calc c, hoy h
)
select j from uno_json$a$, $b$  from cic_cierre c, hoy h
)
select j from uno_json$b$);
  execute d;
end $$;
