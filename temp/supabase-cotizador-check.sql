select is_nullable
from information_schema.columns
where table_schema = 'public'
  and table_name = 'shipping_quotes'
  and column_name = 'rate_id';

select
  to_regprocedure('public.create_pending_order_tariff(uuid,uuid,jsonb)') is not null as tariff_create_exists,
  to_regprocedure('public.confirm_pending_order_requote_tariff(uuid,uuid,uuid,text,jsonb,jsonb,numeric,timestamptz)') is not null as tariff_requote_exists;

select version
from supabase_migrations.schema_migrations
where version = '20261202120000';
