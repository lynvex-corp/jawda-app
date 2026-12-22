-- Teste de regressão para o incidente "Nenhuma empresa associada" com
-- Rachid Maluf (internal_staff super_admin + admin de cliente real).
--
-- Cobre a correção em 20261222090000_inactivity_sweep_protects_admins_and_staff.sql:
--   1. admin/quality_manager nunca perde o vínculo pela varredura automática.
--   2. profile que também é internal_staff ativo é ignorado por inteiro.
--   3. colaborador comum continua sendo desativado após 30 dias (a regra da
--      seção 8 do Guia continua valendo para quem não é responsável/staff).
--   4. profiles.status só vira 'inactive' quando NENHUM vínculo sobrou ativo.
--
-- Roda com `supabase test db` (requer Docker/stack local do Supabase CLI).
-- Transação é revertida no fim — nada disto persiste no banco.

begin;
select plan(7);

-- -------------------------------------------------------------------------
-- fixtures
-- -------------------------------------------------------------------------
insert into organizations (id, legal_name, cnpj)
values ('00000000-0000-0000-0000-0000000000f1', 'Org Teste Regressão', '00000000000000');

-- auth.users mínimo exigido pela FK de profiles.id
insert into auth.users (instance_id, id, aud, role, email, encrypted_password, email_confirmed_at, created_at, updated_at)
values
  ('00000000-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000a1', 'authenticated', 'authenticated', 'admin.teste@jawda.invalid', 'x', now(), now(), now()),
  ('00000000-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000a2', 'authenticated', 'authenticated', 'staff.teste@jawda.invalid', 'x', now(), now(), now()),
  ('00000000-0000-0000-0000-000000000000', '00000000-0000-0000-0000-0000000000a3', 'authenticated', 'authenticated', 'colaborador.teste@jawda.invalid', 'x', now(), now(), now());

-- p_admin: role 'admin' na org, sem internal_staff, inativo há 40 dias
insert into profiles (id, full_name, email, status, last_activity_at)
values ('00000000-0000-0000-0000-0000000000a1', 'Admin Teste', 'admin.teste@jawda.invalid', 'active', now() - interval '40 days');
insert into user_organizations (user_id, org_id, role, is_active, activated_at)
values ('00000000-0000-0000-0000-0000000000a1', '00000000-0000-0000-0000-0000000000f1', 'admin', true, now() - interval '100 days');

-- p_staff_colaborador: role 'collaborator' na org, MAS também internal_staff ativo
-- (o caso real do Rachid: staff que mantém um vínculo não-admin numa org)
insert into profiles (id, full_name, email, status, last_activity_at)
values ('00000000-0000-0000-0000-0000000000a2', 'Staff Teste', 'staff.teste@jawda.invalid', 'active', now() - interval '40 days');
insert into user_organizations (user_id, org_id, role, is_active, activated_at)
values ('00000000-0000-0000-0000-0000000000a2', '00000000-0000-0000-0000-0000000000f1', 'collaborator', true, now() - interval '100 days');
insert into internal_staff (id, full_name, email, role, is_active)
values ('00000000-0000-0000-0000-0000000000a2', 'Staff Teste', 'staff.teste@jawda.invalid', 'support', true);

-- p_colaborador: role 'collaborator' comum, sem internal_staff, inativo há 40 dias
-- (continua devendo ser desativado pela varredura)
insert into profiles (id, full_name, email, status, last_activity_at)
values ('00000000-0000-0000-0000-0000000000a3', 'Colaborador Teste', 'colaborador.teste@jawda.invalid', 'active', now() - interval '40 days');
insert into user_organizations (user_id, org_id, role, is_active, activated_at)
values ('00000000-0000-0000-0000-0000000000a3', '00000000-0000-0000-0000-0000000000f1', 'collaborator', true, now() - interval '100 days');

-- -------------------------------------------------------------------------
-- exercita a rotina
-- -------------------------------------------------------------------------
select public.deactivate_inactive_users();

-- -------------------------------------------------------------------------
-- asserções
-- -------------------------------------------------------------------------
select ok(
  (select is_active from user_organizations where user_id = '00000000-0000-0000-0000-0000000000a1' and org_id = '00000000-0000-0000-0000-0000000000f1'),
  'vínculo de admin permanece ativo após 40 dias de inatividade'
);

select is(
  (select status from profiles where id = '00000000-0000-0000-0000-0000000000a1'),
  'active',
  'profile do admin continua active (o vínculo responsável sobreviveu)'
);

select ok(
  (select is_active from user_organizations where user_id = '00000000-0000-0000-0000-0000000000a2' and org_id = '00000000-0000-0000-0000-0000000000f1'),
  'vínculo de quem também é internal_staff ativo nunca é tocado pela varredura, mesmo com role collaborator'
);

select is(
  (select status from profiles where id = '00000000-0000-0000-0000-0000000000a2'),
  'active',
  'profile do staff continua active'
);

select ok(
  not (select is_active from user_organizations where user_id = '00000000-0000-0000-0000-0000000000a3' and org_id = '00000000-0000-0000-0000-0000000000f1'),
  'colaborador comum (sem internal_staff, sem role admin/quality_manager) continua sendo desativado após 30 dias'
);

select is(
  (select status from profiles where id = '00000000-0000-0000-0000-0000000000a3'),
  'inactive',
  'profile do colaborador comum vira inactive quando o único vínculo dele foi desativado'
);

select ok(
  exists (
    select 1 from activity_log
    where entity_id = '00000000-0000-0000-0000-0000000000a3'
      and action = 'desativou_usuario_por_inatividade'
  ),
  'a desativação automática do colaborador comum continua registrada em activity_log'
);

select * from finish();
rollback;
