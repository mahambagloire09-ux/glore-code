-- Empreinte déterministe d'une base GLORE : données ET règles. Deux bases identiques donnent exactement les mêmes lignes.
\pset tuples_only on
\pset format unaligned
select 'rls|'||tablename||'|'||rowsecurity from pg_tables where schemaname='public' order by 1;
select 'func|'||p.oid::regprocedure::text||'|'||md5(pg_get_functiondef(p.oid))||'|'||coalesce((select string_agg(a::text, ',' order by a::text) from unnest(p.proacl) a),'')
  from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in ('public','app') order by 1;
select 'policy|'||tablename||'|'||policyname||'|'||cmd||'|'||roles::text||'|'||coalesce(qual,'')||'|'||coalesce(with_check,'') from pg_policies where schemaname='public' order by 1;
select 'trigger|'||c.relnamespace::regnamespace||'.'||c.relname||'|'||t.tgname||'|'||md5(pg_get_triggerdef(t.oid)) from pg_trigger t join pg_class c on c.oid=t.tgrelid
  where not t.tgisinternal and c.relnamespace::regnamespace::text in ('public','auth') order by 1;
select 'acl|'||relname||'|'||coalesce((select string_agg(a::text, ',' order by a::text) from unnest(relacl) a),'') from pg_class where relnamespace='public'::regnamespace and relkind in ('r','v') order by 1;
select 'colacl|'||c.relname||'.'||a.attname||'|'||(select string_agg(x::text, ',' order by x::text) from unnest(a.attacl) x) from pg_attribute a join pg_class c on c.oid=a.attrelid
  where a.attacl is not null and c.relnamespace='public'::regnamespace order by 1;
select 'schemaacl|'||nspname||'|'||coalesce((select string_agg(a::text, ',' order by a::text) from unnest(nspacl) a),'') from pg_namespace where nspname in ('public','app') order by 1;
select 'defacl|'||defaclrole::regrole||'|'||coalesce(defaclnamespace::regnamespace::text,'-')||'|'||defaclobjtype::text||'|'||(select string_agg(a::text, ',' order by a::text) from unnest(defaclacl) a) from pg_default_acl order by 1;
select 'con|'||conrelid::regclass||'|'||conname||'|'||pg_get_constraintdef(oid) from pg_constraint where connamespace='public'::regnamespace order by 1;
select 'idx|'||indexname||'|'||indexdef from pg_indexes where schemaname='public' order by 1;
select 'view|'||viewname||'|'||md5(definition) from pg_views where schemaname='public' order by 1;
select format('select %L||count(*)||%L||coalesce(md5(string_agg(x::text, %L order by x::text)),%L) from public.%I x', 'data|'||tablename||'|', '|', E'\n', '-', tablename)
  from pg_tables where schemaname='public' order by tablename \gexec
select 'data|auth.users|'||count(*)||'|'||coalesce(md5(string_agg(id::text||coalesce(email,'')||raw_user_meta_data::text||raw_app_meta_data::text, '|' order by id)),'-') from auth.users;
select 'chain|'||tbl||'|'||ok||'|'||row_count from verify_chains() order by 1;
select 'bal|'||party||'|'||coalesce(party_id::text,'-')||'|'||currency||'|'||b.available||'/'||b.pending||'/'||b.committed
  from (select distinct party, party_id, currency from public.commission_ledger) k, lateral app.balance(k.party,k.party_id,k.currency) b order by 1;
