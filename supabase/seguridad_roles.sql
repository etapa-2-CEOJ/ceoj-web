-- ============================================================
-- CEOJ - Seguridad de roles y códigos de registro
-- Pegar completo en el SQL Editor de Supabase y ejecutar (Run).
-- Se puede ejecutar más de una vez sin problema.
-- ============================================================

begin;

-- ── 1. CONFIG: los códigos de registro solo los ve y cambia un admin ──
do $$
declare p record;
begin
  for p in select policyname from pg_policies where schemaname = 'public' and tablename = 'config' loop
    execute format('drop policy %I on public.config', p.policyname);
  end loop;
end $$;

create policy "Config lectura publica" on public.config for select
  using (key not in ('code_admin', 'code_mkt'));
create policy "Config admin lee codigos" on public.config for select
  using (public.get_my_role() = 'admin');
create policy "Config escritura" on public.config for all
  using (public.get_my_role() = 'admin'
         or (public.get_my_role() = 'marketing' and key not in ('code_admin', 'code_mkt')))
  with check (public.get_my_role() = 'admin'
         or (public.get_my_role() = 'marketing' and key not in ('code_admin', 'code_mkt')));

-- ── 2. PROFILES: nadie puede asignarse un rol ni reactivarse solo ──
do $$
declare p record;
begin
  for p in select policyname from pg_policies where schemaname = 'public' and tablename = 'profiles' loop
    execute format('drop policy %I on public.profiles', p.policyname);
  end loop;
end $$;

create policy "Leer propio perfil"           on public.profiles for select using (id = auth.uid());
create policy "Admin lee todos los perfiles" on public.profiles for select using (public.get_my_role() in ('admin','marketing'));
create policy "Usuario actualiza su perfil"  on public.profiles for update using (id = auth.uid()) with check (id = auth.uid());
create policy "Admin actualiza perfiles"     on public.profiles for update using (public.get_my_role() = 'admin');
create policy "Registro crea perfil"         on public.profiles for insert with check (id = auth.uid());
create policy "Admin elimina perfiles"       on public.profiles for delete using (public.get_my_role() = 'admin');

-- Si quien escribe no es admin, el rol y el estado activo no se pueden elegir:
-- al registrarse queda 'viewer', y al editar su perfil se conservan los valores anteriores.
create or replace function public.proteger_rol()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is null then return new; end if;                        -- SQL Editor / service_role
  if current_setting('ceoj.claim_role', true) = 'on' then return new; end if; -- vía claim_role()
  if coalesce(public.get_my_role(), '') = 'admin' then return new; end if;
  if tg_op = 'INSERT' then
    new.role := 'viewer';
    new.active := true;
  else
    new.role := old.role;
    new.active := old.active;
  end if;
  return new;
end $$;

drop trigger if exists proteger_rol on public.profiles;
create trigger proteger_rol before insert or update on public.profiles
  for each row execute function public.proteger_rol();

-- ── 3. Canje del código de registro, validado en la base ──
-- Solo sirve para una cuenta 'viewer' creada hace menos de 1 hora.
create or replace function public.claim_role(code text)
returns text language plpgsql security definer set search_path = public as $$
declare v_role text; v_admin text; v_mkt text;
begin
  if auth.uid() is null then raise exception 'Sin sesión'; end if;
  select value into v_admin from config where key = 'code_admin';
  select value into v_mkt   from config where key = 'code_mkt';
  if coalesce(code, '') <> '' then
    if coalesce(v_admin, '') <> '' and code = v_admin then v_role := 'admin';
    elsif coalesce(v_mkt, '') <> '' and code = v_mkt then v_role := 'marketing';
    end if;
  end if;
  if v_role is not null then
    perform set_config('ceoj.claim_role', 'on', true);
    update profiles set role = v_role
      where id = auth.uid() and role = 'viewer' and created_at > now() - interval '1 hour';
    perform set_config('ceoj.claim_role', 'off', true);
  end if;
  return (select role from profiles where id = auth.uid());
end $$;

revoke all on function public.claim_role(text) from public, anon;
grant execute on function public.claim_role(text) to authenticated;
revoke all on function public.proteger_rol() from public, anon, authenticated;

commit;

-- ── Verificación: debería listar a todos los admin y marketing actuales ──
select email, name, role, active, created_at from public.profiles
where role in ('admin','marketing') order by created_at;
