-- Reglas (pestaña Reglas de Pedidos), herramienta del chat y ficha del chat: cierre, estado del mensaje y oportunidad.

update public.crm_reglas set
  cuando = 'Cada paso se anota con fecha y hora: llamada automática o manual (intento y resultado, hasta 4 intentos), aviso al asesor, video, mensaje directo (con su estado: enviado, entregado, leído o no entregado), visita coordinada y la respuesta del cliente',
  accion = 'Cuentan como «avisado» (30 días): que el cliente conteste, pida visita, no desee o cuelgue; un mensaje o video enviado; una visita coordinada; y el aviso a su asesor. Buzón, no contesta y número errado no cuentan. '
        || 'Pasos de la etapa: llamada (contestó o 4 intentos), aviso al asesor (no hace falta si es compra propia), video y mensaje directo entregado o leído. Un mensaje o video «no entregado» levanta una alerta y se repite antes de cerrar. '
        || 'Cerrado por cliente y repuesto, con motivo, fecha y quién: «cambio hecho» (o compró por su cuenta), «ok, gracias» tras el video (se cierra solo al anotar esa respuesta), «flujo terminado» (se cierra solo al completar los cuatro pasos, aunque no haya respondido) o «ya no aplica». Cerrado ya no se le insiste: sale de la tanda y del bot. Se puede cerrar a mano o reabrir. '
        || 'La oportunidad comercial se marca abierta o cerrada por cliente y repuesto. '
        || 'El aviso al asesor se revisa a los 5 días. La etapa es el número de cambio (1.º, 2.º, 3.º = ya no tiene repuestos del kit: toca compra). «Tiene el repuesto en mano» dura hasta que se anote el cambio. Excluir deja al cliente fuera hasta la fecha indicada. Tanda del mes: vence hasta hoy + 30 días y sin gestión en la etapa.',
  actualizado = now()
 where clave = 'gestiones';

update public.chat_herramientas set
  sql = $q$
with s as (select coalesce(nullif($1->>'vista', ''), 'tanda') as v, unaccent_safe(trim(coalesce($1->>'q', ''))) as q)
select j->>'cliente' as cliente, j->>'celular_e164' as celular, j->>'vendedor' as asesor_seguimiento, j->>'tipo' as repuesto, (j->>'vence')::date as vence, (j->>'dias')::int as dias, j->>'estado' as estado,
       (j->>'etapa')::int as etapa, j->>'tanda' as tanda, (j->>'gestionado_etapa')::boolean as ya_gestionado, (j->>'en_mano')::boolean as repuesto_en_mano, (j->>'numero_errado')::boolean as numero_errado,
       j->'ultima_gestion'->>'fecha' as ultima_gestion_fecha, j->'ultima_gestion'->>'canal' as ultima_gestion_tipo, j->'ultima_gestion'->>'resultado' as ultima_gestion_resultado,
       j->'ultima_gestion'->>'entrega' as ultimo_mensaje_estado, j->'ultima_gestion'->>'respuesta' as ultima_respuesta,
       j->'ultima_gestion'->>'accion' as accion_siguiente, j->'ultima_gestion'->>'accion_fecha' as accion_fecha,
       j->'aviso_asesor'->>'asesor' as aviso_a, j->'aviso_asesor'->>'estado' as aviso_estado, j->'aviso_asesor'->>'revisar_el' as aviso_revisar_el,
       j->'cierre'->>'motivo' as cierre_motivo, j->'cierre'->>'fecha' as cierre_fecha, j->'cierre'->>'por' as cierre_por,
       (j->'pasos'->'llamada'->>'hecho') is not null as paso_llamada, (j->'pasos'->'llamada'->>'intentos')::int as intentos_llamada,
       (j->'pasos'->>'aviso') is not null as paso_aviso, (j->'pasos'->>'video') is not null as paso_video, (j->'pasos'->>'mensaje') is not null as paso_mensaje_entregado,
       j->'alerta_entrega' is not null and j->'alerta_entrega' <> 'null'::jsonb as mensaje_no_entregado,
       j->'oportunidad'->>'estado' as oportunidad, j->>'nota' as nota
from crm_acciones(hoy_lima()) j, s
where j->>'clase' = 'ciclo'
  and case s.v when 'tanda' then j->>'estado' not in ('cerrado', 'excluido') and (j->>'dias')::int <= 30 and not (j->>'gestionado_etapa')::boolean
               when 'gestionados' then (j->>'gestionado_etapa')::boolean
               when 'por_revisar' then (j->>'aviso_por_revisar')::boolean
               when 'accion' then coalesce(j->'ultima_gestion'->>'accion', 'ninguna') <> 'ninguna' and j->>'estado' <> 'cerrado'
               when 'no_entregados' then j->'alerta_entrega' is not null and j->'alerta_entrega' <> 'null'::jsonb and j->>'estado' <> 'cerrado'
               when 'cerrados' then j->>'estado' = 'cerrado' and coalesce(j->'cierre'->>'motivo', '') <> 'no_aplica'
               when 'oportunidades' then j->'oportunidad'->>'estado' = 'abierta'
               when 'cliente' then s.q <> '' and (unaccent_safe(j->>'cliente') like '%' || s.q || '%' or j->>'celular' = s.q)
               else false end
order by (j->>'vence')::date
limit 120
$q$,
  parametros = '{"type":"object","properties":{"q":{"type":"string","description":"nombre o celular del cliente, para vista = cliente"},"vista":{"type":"string","description":"tanda (por defecto), gestionados, por_revisar (avisos a asesores pasados los 5 días), accion (con acción siguiente pendiente), no_entregados (mensaje o video que no llegó: hay que repetirlo), cerrados (cambio hecho, ok gracias o flujo terminado), oportunidades (oportunidad comercial abierta) o cliente"}}}'::jsonb,
  descripcion = 'Post venta de filtros: quién entra en la tanda del mes, qué se gestionó con cada cliente (última gestión, estado del mensaje, respuesta, pasos de la etapa, acción siguiente), quién está cerrado (motivo, fecha y quién), los mensajes no entregados, las oportunidades comerciales abiertas y los avisos a asesores que ya toca revisar. Usar para «¿a quién toca llamar?», «¿qué pasó con el cliente X?», «¿a quién no le llegó el mensaje?» o «¿quiénes ya están cerrados?».',
  actualizado_en = now()
 where nombre = 'postventa_gestiones' and proyecto = 'renaware';

update public.chat_fichas set contenido = $c$
- Cada paso de post venta se anota en Pedidos (pestaña Filtros o ficha del cliente), por cliente y por repuesto, con fecha y hora: llamada automática o manual (intento y resultado, hasta 4 intentos), aviso al asesor, video, mensaje directo, visita coordinada y la respuesta del cliente (con su hora).
- El mensaje directo y el video tienen estado: enviado, entregado, leído o no entregado. Si no se entregó, sale una alerta («Mensajes no entregados» en Filtros) y hay que repetirlo antes de cerrar. Una respuesta del cliente lo deja como leído.
- Pasos de la etapa: llamada (contestó o 4 intentos), aviso al asesor (no hace falta en compra propia), video y mensaje directo entregado o leído.
- Cerrado, por cliente y repuesto, con motivo, fecha y quién: «cambio hecho» (o compró por su cuenta), «ok, gracias» tras el video (se cierra solo al anotar esa respuesta), «flujo terminado» (se cierra solo al completar los cuatro pasos, aunque no haya respondido) y «ya no aplica». Cerrado ya no se le insiste: sale de la tanda y del bot. Se puede cerrar a mano o reabrir.
- Oportunidad comercial por cliente y repuesto: abierta o cerrada, con fecha y quién.
- Resultados fijos de una llamada: pidió visita, no usa el filtro / no desea, contestó sin marcar, colgó, buzón de voz, no contesta, número errado.
- Cuenta como «avisado» por 30 días: que el cliente conteste, pida visita, no desee o cuelgue; un mensaje o video enviado; una visita coordinada; y el aviso a su asesor. Buzón, no contesta y número errado no cuentan.
- Etapa = número de cambio del repuesto (el 1.º y el 2.º salen de los repuestos del kit; en el 3.º ya toca comprar). Tanda = T1, T2…; la campaña del 16/11/2026 fue la T1.
- Tanda del mes = los que vencen en 30 días o ya vencieron y todavía no tienen gestión en su etapa (sin los cerrados ni excluidos).
- Aviso al asesor: se anota a quién y cuándo; a los 5 días toca revisar si ya contactó al cliente.
- Asesor de seguimiento: por defecto es el vendedor del pedido; se cambia por cliente sin tocar al vendedor.
- «Tiene el repuesto en mano» dura hasta que se anote el cambio; la exclusión temporal deja al cliente fuera hasta una fecha, con su motivo.
- Los datos salen de postventa_gestiones (vistas: tanda, gestionados, por_revisar, accion, no_entregados, cerrados, oportunidades, cliente). El bot avisa el estado de un mensaje con crm_bot_entrega.
$c$,
  titulo = 'Post venta de filtros: gestiones, cierre, mensajes no entregados y oportunidad',
  actualizado_en = now()
 where titulo = 'Post venta de filtros: gestiones, tandas y avisos al asesor' and proyecto = 'renaware';
