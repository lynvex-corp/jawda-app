-- Causa raiz do incidente "Nenhuma empresa associada" recorrente com
-- Rachid Maluf (super_admin em internal_staff, admin de cliente real em
-- user_organizations): deactivate_inactive_users() (20260731140100,
-- reaplicada em 20260731140300) desativava TODO vínculo em
-- user_organizations de qualquer profile com last_activity_at > 30 dias,
-- sem exceção. last_activity_at só é tocado por ação no jawda-app
-- (touch_last_activity no login + trigger em activity_log para
-- actor_type='user'). Quem é time interno Lynvex e usa o jawda-admin no
-- dia a dia — mas mantém um vínculo de admin num cliente real para suporte/
-- teste, como o Rachid — não gera esse sinal de "uso" por semanas, e o
-- cron diário (deactivate_inactive_users_daily, 03:10) acaba derrubando
-- esse vínculo de admin sem ação humana nenhuma. Viola a regra de negócio:
-- um administrador responsável por uma empresa não perde o vínculo por
-- rotina automática — só por ação explícita e motivada (já é o caso de
-- deactivate_user_in_org, que exige staff autenticado + motivo).
--
-- O vínculo nunca é DELETADO (user_organizations_no_delete bloqueia DELETE
-- por RLS, e não existe nenhum GRANT de delete nem instrução de delete em
-- nenhuma migration) — só fica com is_active=false e deixa de ser
-- reconhecido por list_my_organizations(). Por isso Rachid aparecia com
-- "cadastro ativo em internal_staff" e mesmo assim via a mensagem: o
-- vínculo seguia no banco, só não contava mais para o login.
--
-- Correção: a varredura automática de inatividade passa a:
--   1. Pular por completo qualquer profile que também seja internal_staff
--      ativo — inatividade no jawda-app não é sinal de abandono para quem
--      trabalha primariamente no jawda-admin.
--   2. Dentro de cada profile restante, nunca desativar vínculos com role
--      'admin' ou 'quality_manager' (os dois perfis que a seção 6 do Guia
--      descreve como "enxerga tudo da empresa" — os responsáveis). Só
--      colaborador/auditor/gestor de área/leitura continuam sujeitos à
--      varredura de 30 dias, exatamente como a seção 8 do Guia já previa.
--   3. Só marcar profiles.status = 'inactive' quando TODOS os vínculos do
--      usuário ficaram inativos — antes marcava sempre, mesmo quando um
--      vínculo de admin sobrevivia à exceção acima, o que deixaria
--      profiles.status e user_organizations.is_active inconsistentes entre
--      si.
--
-- Remoção deliberada de vínculo de admin continua possível, mas só pelo
-- caminho já existente e auditado: deactivate_user_in_org (exige
-- is_internal_staff() + motivo obrigatório + activity_log). Esta migration
-- não mexe nela.

create or replace function public.deactivate_inactive_users()
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  r record;
  v_org record;
begin
  for r in
    select p.id, coalesce(p.last_activity_at, p.created_at) as last_used_at
    from profiles p
    where p.status = 'active'
      and coalesce(p.last_activity_at, p.created_at) < now() - interval '30 days'
      and not exists (
        select 1 from internal_staff s where s.id = p.id and s.is_active
      )
  loop
    for v_org in
      select org_id from user_organizations
      where user_id = r.id and is_active
        and role not in ('admin', 'quality_manager')
    loop
      insert into activity_log (org_id, actor_id, actor_type, action, entity_type, entity_id, detail)
      values (v_org.org_id, null, 'system', 'desativou_usuario_por_inatividade', 'profiles', r.id,
        jsonb_build_object('ultima_atividade', r.last_used_at));
    end loop;

    update user_organizations set is_active = false
      where user_id = r.id and is_active
        and role not in ('admin', 'quality_manager');

    if not exists (
      select 1 from user_organizations where user_id = r.id and is_active
    ) then
      update profiles set status = 'inactive' where id = r.id;
    end if;
  end loop;
end;
$$;

grant execute on function public.deactivate_inactive_users() to service_role;
