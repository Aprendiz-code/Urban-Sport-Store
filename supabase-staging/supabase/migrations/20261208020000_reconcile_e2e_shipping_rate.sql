UPDATE public.shipping_rates
SET destination_city = 'Bogotá, D.C.',
    destination_department = 'Bogotá, D.C.',
    base_rate_cop = 8474,
    handling_type = 'fixed',
    handling_value = 0,
    handling_basis = 'declared_value',
    handling_rounding = 'exact',
    is_active = true
WHERE id = 'e2e00000-0000-4000-8000-000000000003'
  AND carrier = 'coordinadora'
  AND origin_code = '11001000'
  AND destination_code = '11001000';
