# SQL del módulo Pedidos

Copia de lo que se aplicó en la base (Supabase `kiexpdaaoegbtesqmaff`) para este módulo, en orden de fecha.
La base es la que manda: antes de cambiar una función grande, leer su definición viva (`pg_get_functiondef`).

- Hasta el 18/11/2026: migraciones copiadas del historial de Supabase.
- `20261120_postventa_*`: registro de gestiones, avisos al asesor, datos por cliente y carga en lote. Todo aditivo
  (sin `drop`), aplicado con `execute_sql`; `crm_acciones` se parchó en vivo (archivo 03).
- `20261203_postventa_cierre_*`: estado del mensaje (enviado, entregado, leído, no entregado), respuesta del cliente con su hora,
  cierre por cliente y repuesto (motivo, fecha y quién; automático al completar los pasos), alerta de mensaje no entregado y
  oportunidad comercial (`crm_post_marcas`). Aditivo; las funciones grandes se parcharon por anclas sobre la versión viva.
- `20261211_crm_acciones_rapida`: `crm_acciones` de ~2,8 s a ~0,5 s con el mismo resultado (`compra_propia` con
  `in (select …)` y el bloque `uno` materializado). Bienvenida la lee como `anon`, que tiene 3 s por llamada.
- El repo es público: los correos de la oficina van como `CORREO_OFICINA_1` y `CORREO_OFICINA_2`. Los reales están en la
  base (políticas `crm_*` y función `crm_puede`). Aquí no va ningún dato de clientes.
