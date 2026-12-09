BEGIN TRANSACTION READ ONLY;

WITH
relation_targets(name) AS (
    VALUES
        ('orders'::text),
        ('order_items'),
        ('products'),
        ('product_variants'),
        ('payments'),
        ('payment_attempts'),
        ('payment_events'),
        ('inventory_reservations'),
        ('profiles'),
        ('shipping_rates'),
        ('shipping_rate_audit'),
        ('shipping_quotes'),
        ('inventory_reconciliation_audit')
),
relations AS (
    SELECT
        t.name,
        c.oid,
        c.relkind,
        c.relpersistence,
        c.relowner,
        c.relacl,
        c.relrowsecurity,
        c.relforcerowsecurity
    FROM relation_targets AS t
    LEFT JOIN pg_catalog.pg_namespace AS n
        ON n.nspname = 'public'
    LEFT JOIN pg_catalog.pg_class AS c
        ON c.relnamespace = n.oid
       AND c.relname = t.name
),
roles AS (
    SELECT
        t.name,
        r.oid
    FROM (
        VALUES
            ('anon'::text),
            ('authenticated'),
            ('service_role')
    ) AS t(name)
    LEFT JOIN pg_catalog.pg_roles AS r
        ON r.rolname = t.name
),
schema_targets(name) AS (
    VALUES
        ('public'::text),
        ('auth'),
        ('extensions')
),
routine_targets(schema_name, name) AS (
    VALUES
        ('public'::text, 'create_pending_order'::text),
        ('public', 'cancel_pending_order'),
        ('public', 'claim_payment_session'),
        ('public', 'complete_payment_session'),
        ('public', 'complete_payment_session_with_provider_session'),
        ('public', 'create_pending_order_without_shipping'),
        ('public', 'admin_upsert_coordinadora_shipping_rate'),
        ('public', 'lookup_payment_link_session'),
        ('public', 'process_verified_wompi_event'),
        ('public', 'set_updated_at'),
        ('public', 'prevent_order_idempotency_mutation'),
        ('public', 'reconcile_paid_order_inventory'),
        ('auth', 'jwt'),
        ('auth', 'uid'),
        ('extensions', 'digest')
),
routines AS (
    SELECT
        t.schema_name,
        t.name,
        p.oid,
        p.prokind,
        p.proowner,
        p.prosecdef,
        p.proconfig,
        p.proacl,
        CASE
            WHEN p.oid IS NULL THEN NULL
            ELSE pg_catalog.pg_get_function_identity_arguments(p.oid)
        END AS identity_arguments,
        CASE
            WHEN p.oid IS NULL THEN NULL
            ELSE pg_catalog.pg_get_function_arguments(p.oid)
        END AS full_arguments,
        CASE
            WHEN p.oid IS NULL THEN NULL
            ELSE pg_catalog.pg_get_function_result(p.oid)
        END AS return_type
    FROM routine_targets AS t
    LEFT JOIN pg_catalog.pg_namespace AS n
        ON n.nspname = t.schema_name
    LEFT JOIN pg_catalog.pg_proc AS p
        ON p.pronamespace = n.oid
       AND p.proname = t.name
),
acl_objects AS (
    SELECT
        'schema'::text AS scope,
        target.name AS object_name,
        n.oid IS NOT NULL AS object_exists,
        n.nspowner AS owner_oid,
        n.nspacl AS catalog_acl,
        CASE
            WHEN n.oid IS NULL THEN NULL::pg_catalog.aclitem[]
            ELSE COALESCE(
                n.nspacl,
                pg_catalog.acldefault('n', n.nspowner)
            )
        END AS resolved_acl,
        CASE
            WHEN n.oid IS NULL THEN 'object_missing'
            WHEN n.nspacl IS NOT NULL THEN 'catalog'
            ELSE 'default'
        END AS acl_source
    FROM schema_targets AS target
    LEFT JOIN pg_catalog.pg_namespace AS n
        ON n.nspname = target.name

    UNION ALL

    SELECT
        'relation',
        pg_catalog.format('%I.%I', 'public', r.name),
        r.oid IS NOT NULL,
        r.relowner,
        r.relacl,
        CASE
            WHEN r.oid IS NULL THEN NULL::pg_catalog.aclitem[]
            WHEN r.relacl IS NOT NULL THEN r.relacl
            WHEN r.relkind = 'S' THEN
                pg_catalog.acldefault('s', r.relowner)
            WHEN r.relkind IN ('r', 'p', 'v', 'm', 'f') THEN
                pg_catalog.acldefault('r', r.relowner)
            ELSE NULL::pg_catalog.aclitem[]
        END,
        CASE
            WHEN r.oid IS NULL THEN 'object_missing'
            WHEN r.relacl IS NOT NULL THEN 'catalog'
            WHEN r.relkind IN ('r', 'p', 'v', 'm', 'f', 'S')
                THEN 'default'
            ELSE 'not_applicable'
        END
    FROM relations AS r

    UNION ALL

    SELECT
        'routine',
        pg_catalog.format(
            '%I.%I(%s)',
            r.schema_name,
            r.name,
            COALESCE(r.identity_arguments, '')
        ),
        r.oid IS NOT NULL,
        r.proowner,
        r.proacl,
        CASE
            WHEN r.oid IS NULL THEN NULL::pg_catalog.aclitem[]
            ELSE COALESCE(
                r.proacl,
                pg_catalog.acldefault('f', r.proowner)
            )
        END,
        CASE
            WHEN r.oid IS NULL THEN 'object_missing'
            WHEN r.proacl IS NOT NULL THEN 'catalog'
            ELSE 'default'
        END
    FROM routines AS r
),
report(section, object_name, details) AS (
    SELECT
        'session'::text,
        'current_transaction'::text,
        pg_catalog.jsonb_build_object(
            'database_user', current_user,
            'database_name', pg_catalog.current_database(),
            'transaction_read_only',
                pg_catalog.current_setting('transaction_read_only')
        )

    UNION ALL

    SELECT
        'relation',
        pg_catalog.format('%I.%I', 'public', r.name),
        pg_catalog.jsonb_build_object(
            'exists', r.oid IS NOT NULL,
            'relkind', r.relkind,
            'persistence', r.relpersistence,
            'owner', pg_catalog.pg_get_userbyid(r.relowner),
            'rls_enabled', r.relrowsecurity,
            'force_rls', r.relforcerowsecurity
        )
    FROM relations AS r

    UNION ALL

    SELECT
        'column',
        pg_catalog.format('%I.%I.%I', 'public', r.name, a.attname),
        pg_catalog.jsonb_build_object(
            'ordinal_position', a.attnum,
            'type_schema', tn.nspname,
            'type_name', typ.typname,
            'formatted_type',
                pg_catalog.format_type(a.atttypid, a.atttypmod),
            'nullable', NOT a.attnotnull,
            'default',
                pg_catalog.pg_get_expr(d.adbin, d.adrelid),
            'identity_kind', a.attidentity,
            'generated_kind', a.attgenerated,
            'column_acl_is_null', a.attacl IS NULL,
            'explicit_column_acl', COALESCE(
                (
                    SELECT pg_catalog.jsonb_agg(
                        pg_catalog.jsonb_build_object(
                            'grantor',
                                pg_catalog.pg_get_userbyid(x.grantor),
                            'grantee', CASE
                                WHEN x.grantee = 0 THEN 'PUBLIC'
                                ELSE pg_catalog.pg_get_userbyid(x.grantee)
                            END,
                            'privilege', x.privilege_type,
                            'grantable', x.is_grantable
                        )
                        ORDER BY
                            x.grantee,
                            x.grantor,
                            x.privilege_type
                    )
                    FROM pg_catalog.aclexplode(a.attacl) AS x
                ),
                '[]'::jsonb
            )
        )
    FROM relations AS r
    JOIN pg_catalog.pg_attribute AS a
        ON a.attrelid = r.oid
       AND a.attnum > 0
       AND NOT a.attisdropped
    JOIN pg_catalog.pg_type AS typ
        ON typ.oid = a.atttypid
    JOIN pg_catalog.pg_namespace AS tn
        ON tn.oid = typ.typnamespace
    LEFT JOIN pg_catalog.pg_attrdef AS d
        ON d.adrelid = a.attrelid
       AND d.adnum = a.attnum

    UNION ALL

    SELECT
        'constraint',
        pg_catalog.format(
            '%I.%I.%I', 'public', r.name, c.conname
        ),
        pg_catalog.jsonb_build_object(
            'type', c.contype,
            'definition',
                pg_catalog.pg_get_constraintdef(c.oid, true),
            'validated', c.convalidated,
            'deferrable', c.condeferrable,
            'initially_deferred', c.condeferred,
            'no_inherit', c.connoinherit
        )
    FROM relations AS r
    JOIN pg_catalog.pg_constraint AS c
        ON c.conrelid = r.oid
    WHERE c.contype IN ('p', 'u', 'c', 'f', 'x')

    UNION ALL

    SELECT
        'index',
        pg_catalog.format('%I.%I', n.nspname, idx.relname),
        pg_catalog.jsonb_build_object(
            'relation', pg_catalog.format('%I.%I', 'public', r.name),
            'definition',
                pg_catalog.pg_get_indexdef(ix.indexrelid),
            'unique', ix.indisunique,
            'primary', ix.indisprimary,
            'exclusion', ix.indisexclusion,
            'valid', ix.indisvalid,
            'ready', ix.indisready,
            'live', ix.indislive,
            'attribute_count', ix.indnatts,
            'key_attribute_count', ix.indnkeyatts
        )
    FROM relations AS r
    JOIN pg_catalog.pg_index AS ix
        ON ix.indrelid = r.oid
    JOIN pg_catalog.pg_class AS idx
        ON idx.oid = ix.indexrelid
    JOIN pg_catalog.pg_namespace AS n
        ON n.oid = idx.relnamespace

    UNION ALL

    SELECT
        'policy',
        pg_catalog.format('%I.%I.%I', 'public', r.name, p.polname),
        pg_catalog.jsonb_build_object(
            'command', p.polcmd,
            'permissive', p.polpermissive,
            'roles', (
                SELECT pg_catalog.jsonb_agg(
                    CASE
                        WHEN x.role_oid = 0 THEN 'PUBLIC'
                        ELSE pg_catalog.pg_get_userbyid(x.role_oid)
                    END
                    ORDER BY x.role_oid
                )
                FROM pg_catalog.unnest(p.polroles) AS x(role_oid)
            ),
            'using',
                pg_catalog.pg_get_expr(p.polqual, p.polrelid),
            'with_check',
                pg_catalog.pg_get_expr(p.polwithcheck, p.polrelid)
        )
    FROM relations AS r
    JOIN pg_catalog.pg_policy AS p
        ON p.polrelid = r.oid

    UNION ALL

    SELECT
        'trigger',
        pg_catalog.format('%I.%I.%I', 'public', r.name, t.tgname),
        pg_catalog.jsonb_build_object(
            'enabled_state', t.tgenabled,
            'definition',
                pg_catalog.pg_get_triggerdef(t.oid, true)
        )
    FROM relations AS r
    JOIN pg_catalog.pg_trigger AS t
        ON t.tgrelid = r.oid
    WHERE NOT t.tgisinternal

    UNION ALL

    SELECT
        'acl',
        obj.scope || ' / ' || obj.object_name,
        pg_catalog.jsonb_build_object(
            'exists', obj.object_exists,
            'owner', pg_catalog.pg_get_userbyid(obj.owner_oid),
            'catalog_acl_is_null', obj.catalog_acl IS NULL,
            'resolved_source', obj.acl_source,
            'explicit_entries', COALESCE(
                (
                    SELECT pg_catalog.jsonb_agg(
                        pg_catalog.jsonb_build_object(
                            'grantor',
                                pg_catalog.pg_get_userbyid(a.grantor),
                            'grantee', CASE
                                WHEN a.grantee = 0 THEN 'PUBLIC'
                                ELSE pg_catalog.pg_get_userbyid(a.grantee)
                            END,
                            'privilege', a.privilege_type,
                            'grantable', a.is_grantable
                        )
                        ORDER BY a.grantee, a.grantor, a.privilege_type
                    )
                    FROM pg_catalog.aclexplode(obj.catalog_acl) AS a
                ),
                '[]'::jsonb
            ),
            'resolved_entries', COALESCE(
                (
                    SELECT pg_catalog.jsonb_agg(
                        pg_catalog.jsonb_build_object(
                            'grantor',
                                pg_catalog.pg_get_userbyid(a.grantor),
                            'grantee', CASE
                                WHEN a.grantee = 0 THEN 'PUBLIC'
                                ELSE pg_catalog.pg_get_userbyid(a.grantee)
                            END,
                            'privilege', a.privilege_type,
                            'grantable', a.is_grantable
                        )
                        ORDER BY a.grantee, a.grantor, a.privilege_type
                    )
                    FROM pg_catalog.aclexplode(obj.resolved_acl) AS a
                ),
                '[]'::jsonb
            )
        )
    FROM acl_objects AS obj

    UNION ALL

    SELECT
        'effective_relation_privilege',
        pg_catalog.format(
            '%I.%I / %s', 'public', r.name, role.name
        ),
        pg_catalog.jsonb_build_object(
            'relation_exists', r.oid IS NOT NULL,
            'role_exists', role.oid IS NOT NULL,
            'relkind', r.relkind,
            'check_type', CASE
                WHEN r.oid IS NULL THEN 'object_missing'
                WHEN r.relkind IN ('r', 'p', 'v', 'm', 'f')
                    THEN 'table'
                WHEN r.relkind = 'S' THEN 'sequence'
                ELSE 'not_applicable'
            END,
            'privileges', CASE
                WHEN r.oid IS NULL OR role.oid IS NULL
                    THEN NULL::jsonb
                WHEN r.relkind IN ('r', 'p', 'v', 'm', 'f') THEN (
                    SELECT pg_catalog.jsonb_object_agg(
                        p.name,
                        pg_catalog.has_table_privilege(
                            role.oid, r.oid, p.name
                        )
                    )
                    FROM (
                        VALUES
                            ('SELECT'::text),
                            ('INSERT'),
                            ('UPDATE'),
                            ('DELETE'),
                            ('TRUNCATE'),
                            ('REFERENCES'),
                            ('TRIGGER')
                    ) AS p(name)
                )
                WHEN r.relkind = 'S' THEN (
                    SELECT pg_catalog.jsonb_object_agg(
                        p.name,
                        pg_catalog.has_sequence_privilege(
                            role.oid, r.oid, p.name
                        )
                    )
                    FROM (
                        VALUES
                            ('USAGE'::text),
                            ('SELECT'),
                            ('UPDATE')
                    ) AS p(name)
                )
                ELSE NULL::jsonb
            END
        )
    FROM relations AS r
    CROSS JOIN roles AS role

    UNION ALL

    SELECT
        'effective_column_privilege',
        pg_catalog.format(
            '%I.%I.%I / %s',
            'public', r.name, a.attname, role.name
        ),
        pg_catalog.jsonb_build_object(
            'role_exists', role.oid IS NOT NULL,
            'privileges', CASE
                WHEN role.oid IS NULL THEN NULL::jsonb
                ELSE (
                    SELECT pg_catalog.jsonb_object_agg(
                        p.name,
                        pg_catalog.has_column_privilege(
                            role.oid, r.oid, a.attnum, p.name
                        )
                    )
                    FROM (
                        VALUES
                            ('SELECT'::text),
                            ('INSERT'),
                            ('UPDATE'),
                            ('REFERENCES')
                    ) AS p(name)
                )
            END
        )
    FROM relations AS r
    JOIN pg_catalog.pg_attribute AS a
        ON a.attrelid = r.oid
       AND a.attnum > 0
       AND NOT a.attisdropped
    CROSS JOIN roles AS role
    WHERE r.relkind IN ('r', 'p', 'v', 'm', 'f')

    UNION ALL

    SELECT
        'effective_schema_privilege',
        target.name || ' / ' || role.name,
        pg_catalog.jsonb_build_object(
            'schema_name', target.name,
            'schema_exists', n.oid IS NOT NULL,
            'role_exists', role.oid IS NOT NULL,
            'usage', CASE
                WHEN n.oid IS NULL OR role.oid IS NULL THEN NULL
                ELSE pg_catalog.has_schema_privilege(
                    role.oid, n.oid, 'USAGE'
                )
            END,
            'create', CASE
                WHEN n.oid IS NULL OR role.oid IS NULL THEN NULL
                ELSE pg_catalog.has_schema_privilege(
                    role.oid, n.oid, 'CREATE'
                )
            END
        )
    FROM schema_targets AS target
    LEFT JOIN pg_catalog.pg_namespace AS n
        ON n.nspname = target.name
    CROSS JOIN roles AS role

    UNION ALL

    SELECT
        'extension',
        target.name,
        pg_catalog.jsonb_build_object(
            'exists', e.oid IS NOT NULL,
            'installation_schema', n.nspname,
            'version', e.extversion,
            'owner', pg_catalog.pg_get_userbyid(e.extowner)
        )
    FROM (VALUES ('pgcrypto'::text)) AS target(name)
    LEFT JOIN pg_catalog.pg_extension AS e
        ON e.extname = target.name
    LEFT JOIN pg_catalog.pg_namespace AS n
        ON n.oid = e.extnamespace

    UNION ALL

    SELECT
        'routine',
        pg_catalog.format(
            '%I.%I(%s)',
            r.schema_name,
            r.name,
            COALESCE(r.identity_arguments, '')
        ),
        pg_catalog.jsonb_build_object(
            'exists', r.oid IS NOT NULL,
            'kind', r.prokind,
            'identity_arguments', r.identity_arguments,
            'arguments', r.full_arguments,
            'return_type', r.return_type,
            'owner', pg_catalog.pg_get_userbyid(r.proowner),
            'security_definer', r.prosecdef,
            'configuration', r.proconfig,
            'search_path_configuration', COALESCE(
                (
                    SELECT pg_catalog.jsonb_agg(x.value ORDER BY x.value)
                    FROM pg_catalog.unnest(r.proconfig) AS x(value)
                    WHERE x.value LIKE 'search_path=%'
                ),
                '[]'::jsonb
            )
        )
    FROM routines AS r

    UNION ALL

    SELECT
        'effective_routine_execute',
        pg_catalog.format(
            '%I.%I(%s) / %s',
            r.schema_name,
            r.name,
            COALESCE(r.identity_arguments, ''),
            role.name
        ),
        pg_catalog.jsonb_build_object(
            'routine_exists', r.oid IS NOT NULL,
            'role_exists', role.oid IS NOT NULL,
            'execute', CASE
                WHEN r.oid IS NULL OR role.oid IS NULL THEN NULL
                ELSE pg_catalog.has_function_privilege(
                    role.oid, r.oid, 'EXECUTE'
                )
            END
        )
    FROM routines AS r
    CROSS JOIN roles AS role
)
SELECT section, object_name, details
FROM report
ORDER BY section, object_name;

COMMIT;
