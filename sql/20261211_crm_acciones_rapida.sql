-- crm_acciones(): de ~2,8 s a ~0,5 s sin cambiar lo que devuelve (comprobado con md5 de todas las filas,
-- antes y después). Parche por anclas sobre la versión en vivo, aplicado el 11/12/2026 como migración
-- crm_acciones_rapida.
--
-- Por qué: la carga de clientes de Bienvenida (wa_cl_datos, que corre como anon con 3 s) se cortaba con
-- «canceling statement due to statement timeout». Dos puntos:
-- 1) compra_propia buscaba el nombre del cliente entre los asesores con un exists correlacionado: Postgres
--    metía el CTE «ases» dentro y recorría eq_personas (con crm_nz en cada fila) por cada pedido (~1,8 s).
--    Con «x in (select …)» la lista de asesores se arma una vez y se consulta como tabla hash.
-- 2) «uno» (se usa una sola vez) quedaba dentro de un nested loop y se recalculaba por cada pedido.
--    Con «as materialized» se calcula una sola vez.

do $$
declare d text; n text;
begin
  d := pg_get_functiondef('public.crm_acciones(date)'::regprocedure);
  n := replace(d, '(c.autocompra or exists (select 1 from ases where ases.n = public.crm_nz(c.cliente))) compra_propia',
                  '(c.autocompra or public.crm_nz(c.cliente) in (select ases.n from ases)) compra_propia');
  if n = d then raise exception 'crm_acciones: no se encontró el cálculo de compra_propia'; end if;
  d := n;
  n := replace(d, E'\nuno as (\n', E'\nuno as materialized (\n');
  if n = d then raise exception 'crm_acciones: no se encontró el bloque uno'; end if;
  execute n;
end $$;
